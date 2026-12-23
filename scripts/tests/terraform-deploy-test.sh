#!/usr/bin/env bash
# Exercise the trusted workflow output boundary without cloud credentials.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/private" "$fixture/runner"

cat >"$fixture/bin/terraform" <<'MOCK'
#!/usr/bin/env bash
set -eu
shift
case "$1" in
  init)
    printf 'synthetic-secret-credential\n' >&2
    printf 'synthetic-private-address-10.0.0.42\n'
    ;;
  plan)
    printf 'synthetic-private-state-value\n' >&2
    found_enrollment=false
    for argument in "$@"; do
      if [[ "$argument" == -out=* ]]; then
        printf 'synthetic-private-saved-plan\n' >"${argument#-out=}"
      fi
      if [[ "$argument" == -var-file=* ]]; then
        cmp "${argument#-var-file=}" "$PRIVATE_INPUT"
        found_enrollment=true
      fi
    done
    [[ "$found_enrollment" == true ]]
    if [[ "$MODE" == plan-failure ]]; then exit 7; fi
    ;;
  show)
    if [[ "$2" == -json ]]; then
      jq -n --slurpfile enrollment "$PRIVATE_INPUT" '{variables: {private_dns: {value: $enrollment[0].private_dns}}, resource_changes: [{change:{actions:["create"]},name:"synthetic-resource-name"},{change:{actions:["update"]}},{change:{actions:["delete","create"]}}]}'
    else
      printf 'synthetic-private-review\n'
    fi
    ;;
  apply)
    printf 'synthetic-private-apply-output\n'
    if [[ "$MODE" == apply-failure ]]; then exit 9; fi
    ;;
  *) exit 88 ;;
esac
exit 0
MOCK
cat >"$fixture/bin/gcloud" <<'MOCK'
#!/usr/bin/env bash
set -eu
if [[ "$1" == auth ]]; then
  printf 'synthetic-access-token\n'
  if [[ "$MODE" == auth-failure ]]; then
    printf 'synthetic-auth-error\n' >&2
    exit 9
  fi
  exit 0
fi
if [[ "$1 $2" == 'storage cat' ]]; then
  if [[ "$MODE" == unexpected-privileged-access ]]; then
    printf 'synthetic-private-bootstrap-state\n'
    exit 0
  fi
  printf '403 synthetic-private-address: permission denied\n' >&2
  exit 1
fi
[[ "$1 $2" == 'storage cp' ]]
printf 'synthetic-storage-operation\n' >&2
source=$3
destination=$4
if [[ "$source" == "gs://$TF_STATE_BUCKET/platform/private-dns.tfvars.json" ]]; then
  if [[ "$MODE" == missing-private-dns ]]; then exit 9; fi
  if [[ "$MODE" == mismatched-private-dns ]]; then
    jq '.private_dns.records["record-1"].address = "192.0.2.43"' "$PRIVATE_INPUT" >"$destination"
  else
    cp "$PRIVATE_INPUT" "$destination"
  fi
elif [[ "$source" == gs://* ]]; then
  cp "$PRIVATE_STORE/${source##*/}" "$destination"
else
  # gcloud storage cp to a named destination requires object-list permission,
  # which the create-only plan identity intentionally lacks.
  printf '403 synthetic-private-address: storage.objects.list denied\n' >&2
  exit 13
fi
MOCK
cat >"$fixture/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -eu
destination=''
body=''
header_file=''
url=''
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    -o) destination=$2; shift ;;
    --data-binary) body=${2#@}; shift ;;
    --header|-H)
      if [[ "$2" == @* ]]; then header_file=${2#@}; fi
      shift
      ;;
    https://*) url=$1 ;;
  esac
  shift
done
if [[ "$url" == https://storage.googleapis.com/upload/storage/v1/b/* ]]; then
  # Simulate the precise object-insert API with create-only permissions and
  # a generation precondition that forbids replacing existing review material.
  [[ "$url" == "https://storage.googleapis.com/upload/storage/v1/b/$TF_DIAGNOSTICS_BUCKET/o?uploadType=media&name=runs%2F123456%2F1%2F"*'&ifGenerationMatch=0' ]]
  [[ "$(cat "$header_file")" == 'Authorization: Bearer synthetic-access-token' ]]
  object=${url%&ifGenerationMatch=0}
  object=${object##*%2F}
  if [[ "$MODE" == upload-failure || -e "$PRIVATE_STORE/$object" ]]; then
    printf 'synthetic-private-upload-error\n' >&2
    exit 22
  fi
  cp "$body" "$PRIVATE_STORE/$object"
  printf '{"name":"synthetic-private-upload"}\n'
  exit 0
fi
if [[ -z "$destination" ]]; then
  printf '{"value":"synthetic-private-oidc-token"}\n'
elif [[ "$MODE" == denied ]]; then
  printf '{"error":"unauthorized_client","error_description":"The given credential is rejected by the attribute condition. synthetic-private-error"}' >"$destination"
  printf '400'
elif [[ "$MODE" == unexpected-exchange ]]; then
  printf '{"access_token":"synthetic-private-token"}' >"$destination"
  printf '200'
else
  printf '{"error_description":"synthetic-private-network-error"}' >"$destination"
  printf '500'
fi
MOCK
chmod +x "$fixture/bin/"*

export PATH="$fixture/bin:$PATH" PRIVATE_STORE="$fixture/private"
export GCP_PROJECT_ID=synthetic-private-project TF_STATE_BUCKET=synthetic-private-state-bucket
export TF_DIAGNOSTICS_BUCKET=synthetic-private-diagnostics-bucket
export GCP_WORKLOAD_IDENTITY_PROVIDER=synthetic-private-provider GCP_SERVICE_ACCOUNT=synthetic-private-account
export PRIVATE_INPUT="$fixture/private-dns.tfvars.json"
printf '%s\n' '{"private_dns":{"zone":"private.example.invalid.","records":{"record-1":{"name":"service.private.example.invalid.","address":"192.0.2.42"}}}}' >"$PRIVATE_INPUT"
export ACTIONS_ID_TOKEN_REQUEST_URL='https://example.invalid/oidc?api-version=2.0' ACTIONS_ID_TOKEN_REQUEST_TOKEN=synthetic-request-token
export GITHUB_RUN_ID=123456 GITHUB_RUN_ATTEMPT=1 GITHUB_SHA=0123456789012345678901234567890123456789
export RUNNER_TEMP="$fixture/runner"
cd "$root"

check_run() {
  local mode=$1 stage=$2 expected=$3
  local actual=0
  export MODE="$mode" GITHUB_STEP_SUMMARY="$fixture/$mode-summary" PRIVATE_STORE="$fixture/private/$mode"
  mkdir -p "$PRIVATE_STORE"
  if [[ "$stage" == apply ]]; then
    for file in platform.tfplan revision.sha planned-at; do
      cp "$fixture/private/success/$file" "$PRIVATE_STORE/$file"
    done
  fi
  bash scripts/terraform-deploy.sh "$stage" >"$fixture/$mode-public" 2>&1 || actual=$?
  if [[ "$expected" == success ]]; then
    [[ "$actual" == 0 ]]
    grep -Fx 'Status: succeeded' "$fixture/$mode-public" >/dev/null
  else
    [[ "$actual" != 0 ]]
    grep -Fx 'Status: failed' "$fixture/$mode-public" >/dev/null
  fi
  grep -Fx 'Run: 123456/1' "$fixture/$mode-public" >/dev/null
  if grep -E 'synthetic-|https://|gs://|terraform\.tfplan|private\.example\.invalid|192\.0\.2\.' "$fixture/$mode-public" "$GITHUB_STEP_SUMMARY"; then
    echo 'Private data escaped the public output boundary' >&2
    exit 1
  fi
  if grep -Ev '^(Status: (succeeded|failed)|Run: [0-9]+/[0-9]+|(Create|Update|Delete): [0-9]+)?$' "$fixture/$mode-public" "$GITHUB_STEP_SUMMARY"; then
    echo 'Unexpected public output' >&2
    exit 1
  fi
  [[ -z "$(ls -A "$RUNNER_TEMP")" ]]
}

check_run success plan success
grep -Fx 'Create: 2' "$fixture/success-public" >/dev/null
grep -Fx 'Update: 1' "$fixture/success-public" >/dev/null
grep -Fx 'Delete: 1' "$fixture/success-public" >/dev/null
grep -F 'synthetic-private-state-value' "$PRIVATE_STORE/plan-diagnostics.log" >/dev/null
grep -F 'synthetic-private-review' "$PRIVATE_STORE/review.txt" >/dev/null
[[ ! -e "$PRIVATE_STORE/credentials.json" ]]
check_run apply-success apply success
grep -F 'synthetic-private-apply-output' "$PRIVATE_STORE/apply-diagnostics.log" >/dev/null
check_run apply-failure apply failure
check_run mismatched-private-dns apply failure
if grep -F 'synthetic-private-apply-output' "$PRIVATE_STORE/apply-diagnostics.log"; then
  echo 'Applied a plan with mismatched private DNS enrollment' >&2
  exit 1
fi
check_run plan-failure plan failure
grep -F 'synthetic-private-state-value' "$PRIVATE_STORE/plan-diagnostics.log" >/dev/null
check_run upload-failure plan failure
check_run auth-failure plan failure
check_run unexpected-privileged-access plan failure
check_run missing-private-dns plan failure
for mode in denied unexpected-exchange exchange-error; do
  export MODE="$mode"
  actual=0
  bash scripts/check-federation-denial.sh >"$fixture/$mode-public" 2>&1 || actual=$?
  if [[ "$mode" == denied ]]; then
    [[ "$actual" == 0 ]]
    grep -Fx 'Status: succeeded' "$fixture/$mode-public" >/dev/null
  else
    [[ "$actual" != 0 ]]
    grep -Fx 'Status: failed' "$fixture/$mode-public" >/dev/null
  fi
  grep -Fx 'Run: 123456/1' "$fixture/$mode-public" >/dev/null
  if grep -Ev '^(Status: (succeeded|failed)|Run: [0-9]+/[0-9]+)?$' "$fixture/$mode-public"; then
    echo 'Unexpected federation check output' >&2
    exit 1
  fi
done
printf 'Deployment output-boundary tests passed.\n'
