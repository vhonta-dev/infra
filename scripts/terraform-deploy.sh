#!/usr/bin/env bash
# This script is invoked only by the trusted deployment workflow. All cloud
# command output stays in the private work directory, including errors.
set +x
set -euo pipefail
umask 077
unset TF_LOG TF_LOG_CORE TF_LOG_PROVIDER TF_LOG_PATH TF_LOG_SDK TF_LOG_SDK_PROTO
unset TF_CLI_ARGS TF_CLI_ARGS_init TF_CLI_ARGS_plan TF_CLI_ARGS_apply TF_CLI_ARGS_show
export TF_IN_AUTOMATION=1 TF_INPUT=0 CLOUDSDK_CORE_DISABLE_PROMPTS=1 CLOUDSDK_CORE_LOG_HTTP=false

stage=${1:-}
if [[ "$stage" != plan && "$stage" != apply ]]; then
  exit 1
fi

# Redirect even unexpected shell errors before accessing deployment inputs.
# The saved descriptors are used solely for fixed-format status output.
exec 3>&1 4>&2
exec >/dev/null 2>&1
work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/terraform-review.XXXXXXXX") || {
  printf 'Status: failed\n' >&3
  exit 1
}
log="$work/diagnostics.log"
exec >"$log" 2>&1
status=failed
can_upload=false
counts=''
run_id=${GITHUB_RUN_ID:-}
run_attempt=${GITHUB_RUN_ATTEMPT:-}
run_ref=unknown
remote=''

upload_private() {
  local source=$1
  local filename=$2
  local object_name token
  object_name=$(jq -rn --arg name "runs/$run_ref/$filename" '$name|@uri') || return
  token=$(gcloud auth print-access-token --quiet) || return
  printf 'Authorization: Bearer %s\n' "$token" >"$work/upload-authorization" || return

  # Upload the exact object using only storage.objects.create. The CLI's
  # destination-path discovery also requires storage.objects.list, which the
  # plan identity deliberately lacks. The precondition prevents overwrites.
  curl --silent --show-error --fail-with-body \
    --header "@$work/upload-authorization" \
    --header 'Content-Type: application/octet-stream' \
    --data-binary "@$source" \
    "https://storage.googleapis.com/upload/storage/v1/b/$TF_DIAGNOSTICS_BUCKET/o?uploadType=media&name=$object_name&ifGenerationMatch=0"
}

finish() {
  local result=$?
  trap - EXIT
  set +e
  if [[ "$result" != 0 ]]; then
    status=failed
    counts=''
  fi
  # Upload only diagnostics and review material, never credential files.
  if [[ "$can_upload" == true ]]; then
    if ! upload_private "$log" "$stage-diagnostics.log" >>"$work/upload.log" 2>&1; then
      status=failed
      counts=''
    fi
  fi
  rm -rf -- "$work"
  printf 'Status: %s\nRun: %s\n' "$status" "$run_ref" >&3
  if [[ -n "$counts" ]]; then
    printf '%s\n' "$counts" >&3
  fi
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
      printf 'Status: %s\n\nRun: %s\n' "$status" "$run_ref"
      if [[ -n "$counts" ]]; then printf '\n%s\n' "$counts"; fi
    } >>"$GITHUB_STEP_SUMMARY"
  fi
  [[ "$status" == succeeded ]]
  exit $?
}
trap finish EXIT

[[ "$run_id" =~ ^[0-9]+$ && "$run_attempt" =~ ^[0-9]+$ ]]
[[ "${GITHUB_SHA:-}" =~ ^[0-9a-f]{40,64}$ ]]
run_ref="$run_id/$run_attempt"
: "${GCP_PROJECT_ID:?}" "${TF_STATE_BUCKET:?}" "${TF_DIAGNOSTICS_BUCKET:?}"
: "${GCP_WORKLOAD_IDENTITY_PROVIDER:?}" "${GCP_SERVICE_ACCOUNT:?}"
: "${ACTIONS_ID_TOKEN_REQUEST_URL:?}" "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:?}"
remote="gs://$TF_DIAGNOSTICS_BUCKET/runs/$run_ref"

# Obtain a fresh GitHub OIDC token when Google auth refreshes. The credential
# source URL and bearer header are restricted to this temporary ADC file.
# This also avoids a static five-minute subject token for a long apply.
audience="//iam.googleapis.com/$GCP_WORKLOAD_IDENTITY_PROVIDER"
encoded_audience=$(jq -rn --arg value "https://iam.googleapis.com/$GCP_WORKLOAD_IDENTITY_PROVIDER" '$value|@uri')
credential_url="$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$encoded_audience"
export GOOGLE_APPLICATION_CREDENTIALS="$work/credentials.json"
export CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE="$GOOGLE_APPLICATION_CREDENTIALS"
export CLOUDSDK_CONFIG="$work/gcloud"
export TF_VAR_project_id="$GCP_PROJECT_ID"
jq -n --arg audience "$audience" \
  --arg url "$credential_url" \
  --arg token "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
  --arg account "$GCP_SERVICE_ACCOUNT" ' {
    type: "external_account",
    audience: $audience,
    subject_token_type: "urn:ietf:params:oauth:token-type:jwt",
    token_url: "https://sts.googleapis.com/v1/token",
    service_account_impersonation_url: ("https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/" + $account + ":generateAccessToken"),
    credential_source: {url: $url, headers: {Authorization: ("Bearer " + $token)}, format: {type: "json", subject_token_field_name: "value"}}
  }' >"$GOOGLE_APPLICATION_CREDENTIALS"
# Confirm authentication before attempting private uploads. Suppress the token
# itself entirely; it is never part of the diagnostic log.
gcloud auth print-access-token --quiet >/dev/null
can_upload=true

# Confirm the runtime identity cannot read the exact privileged state object.
# A missing object or unrelated error is insufficient to establish isolation.
if gcloud storage cat "gs://$TF_STATE_BUCKET/bootstrap/default.tfstate" >/dev/null 2>"$work/bootstrap-access.log"; then
  printf 'Privileged state access unexpectedly succeeded\n'
  exit 1
fi
cat "$work/bootstrap-access.log"
grep -Eiq '403|permission.denied|does not have storage.objects.get' "$work/bootstrap-access.log"

# Both deployment identities already have access to the private platform
# managed folder. Keep enrollment values in GCS rather than GitHub.
gcloud storage cp "gs://$TF_STATE_BUCKET/platform/private-dns.tfvars.json" "$work/private-dns.tfvars.json" --quiet
jq -e '.private_dns | type == "object"' "$work/private-dns.tfvars.json" >/dev/null
terraform -chdir=terraform init -input=false -no-color -lockfile=readonly \
  -backend-config="bucket=$TF_STATE_BUCKET"
if [[ "$stage" == plan ]]; then
  terraform -chdir=terraform plan -input=false -no-color -lock-timeout=5m -var-file="$work/private-dns.tfvars.json" -out="$work/platform.tfplan"
  terraform -chdir=terraform show -no-color "$work/platform.tfplan" >"$work/review.txt"
  terraform -chdir=terraform show -json "$work/platform.tfplan" >"$work/plan.json"
  # Count only known resource actions. Unknown actions fail closed.
  counts=$(jq -er '
    [.resource_changes[]?.change.actions[]] as $actions |
    if any($actions[]; . != "create" and . != "update" and . != "delete" and . != "read" and . != "no-op") then error("unknown action")
    else "Create: \([$actions[] | select(. == "create")] | length)\nUpdate: \([$actions[] | select(. == "update")] | length)\nDelete: \([$actions[] | select(. == "delete")] | length)" end
  ' "$work/plan.json")
  # The committed PR includes the approved proposal and estimate. Capture its
  # precise revision and tree for private review alongside the plan.
  git log -1 --format=fuller >"$work/revision.txt"
  printf '%s\n' "$GITHUB_SHA" >"$work/revision.sha"
  date -u +%s >"$work/planned-at"
  cp docs/governance-cost-estimate.md "$work/cost-estimate.md"
  for file in platform.tfplan review.txt revision.txt revision.sha planned-at cost-estimate.md; do
    upload_private "$work/$file" "$file"
  done
else
  for file in platform.tfplan revision.sha planned-at; do
    gcloud storage cp "$remote/$file" "$work/$file" --quiet
  done
  [[ "$(cat "$work/revision.sha")" == "$GITHUB_SHA" ]]
  planned_at=$(cat "$work/planned-at")
  [[ "$planned_at" =~ ^[0-9]+$ ]]
  now=$(date -u +%s)
  (( now >= planned_at && now - planned_at < 604800 ))
  # Ensure the protected enrollment used for the post-apply check is identical
  # to the reviewed saved plan before making any changes to the platform.
  terraform -chdir=terraform show -json "$work/platform.tfplan" >"$work/plan.json"
  jq -e --slurpfile enrollment "$work/private-dns.tfvars.json" '.variables.private_dns.value == $enrollment[0].private_dns' "$work/plan.json" >/dev/null
  terraform -chdir=terraform apply -input=false -no-color -lock-timeout=5m "$work/platform.tfplan"
  # Verify the result against the same source revision while still serialized.
  terraform -chdir=terraform plan -input=false -no-color -lock-timeout=5m -var-file="$work/private-dns.tfvars.json" -detailed-exitcode
fi
status=succeeded
