#!/usr/bin/env bash
# Trusted dispatch on main. Emit only status, source SHA and immutable digest.
set +x
set -euo pipefail
umask 077
exec 3>&1 4>&2
exec >/dev/null 2>&1
work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/gitops-publish.XXXXXXXX") || { printf 'Publication failed.\n' >&3; exit 1; }
exec >"$work/publish.log" 2>&1
container=''
status=failed
digest=''
finish() {
  result=$?
  trap - EXIT
  set +e
  if [[ -n "$container" ]]; then docker rm -f "$container" >/dev/null 2>&1; fi
  rm -rf -- "$work"
  if [[ "$result" != 0 || "$status" != succeeded ]]; then
    printf 'Publication failed.\n' >&3
    exit 1
  fi
  printf 'Publication succeeded.\nCross-project publishing denied.\nSource: %s\nDigest: %s\n' "$GITHUB_SHA" "$digest" >&3
}
trap finish EXIT
: "${GCP_PROJECT_ID:?}" "${GCP_WORKLOAD_IDENTITY_PROVIDER:?}" "${GCP_SERVICE_ACCOUNT:?}"
: "${ACTIONS_ID_TOKEN_REQUEST_URL:?}" "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:?}"
[[ "$GITHUB_REF" == refs/heads/main && "$GITHUB_SHA" =~ ^[0-9a-f]{40}$ ]]
case "${UNHEALTHY:-false}" in
  true) fail_ready=1; expected=503 ;;
  false) fail_ready=0; expected=200 ;;
  *) exit 1 ;;
esac
export DOCKER_CONFIG="$work/docker" CLOUDSDK_CONFIG="$work/gcloud"
export CLOUDSDK_CORE_DISABLE_PROMPTS=1 CLOUDSDK_CORE_LOG_HTTP=false
mkdir -p "$DOCKER_CONFIG" "$CLOUDSDK_CONFIG"
local_image="gitops-validation:${GITHUB_SHA}-${fail_ready}"
docker build --platform linux/amd64 --build-arg "FAIL_READY=$fail_ready" \
  --label "org.opencontainers.image.revision=$GITHUB_SHA" -t "$local_image" scripts/gitops/smoke-image
container=$(docker run --rm -d -p 127.0.0.1::8080 "$local_image")
port=$(docker port "$container" 8080/tcp | cut -d: -f2)
for attempt in {1..20}; do
  code=$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/healthz" || true)
  if [[ "$code" == "$expected" ]]; then break; fi
  sleep 1
done
[[ "$code" == "$expected" ]]
python3 - "$port" <<'PYTHON'
import sys, time, urllib.request
with urllib.request.urlopen(f"http://127.0.0.1:{sys.argv[1]}/events", timeout=10) as response:
    timestamps = [time.monotonic() for line in response if line.startswith(b"data: event-")]
assert len(timestamps) == 3 and timestamps[-1] - timestamps[0] >= 1.5
PYTHON

# Refreshable GitHub OIDC credential source, following the platform workflow.
audience="//iam.googleapis.com/$GCP_WORKLOAD_IDENTITY_PROVIDER"
encoded_audience=$(jq -rn --arg value "https://iam.googleapis.com/$GCP_WORKLOAD_IDENTITY_PROVIDER" '$value|@uri')
export GOOGLE_APPLICATION_CREDENTIALS="$work/credentials.json"
export CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE="$GOOGLE_APPLICATION_CREDENTIALS"
jq -n --arg audience "$audience" --arg url "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$encoded_audience" \
  --arg token "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" --arg account "$GCP_SERVICE_ACCOUNT" '{
  type: "external_account", audience: $audience,
  subject_token_type: "urn:ietf:params:oauth:token-type:jwt", token_url: "https://sts.googleapis.com/v1/token",
  service_account_impersonation_url: ("https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/" + $account + ":generateAccessToken"),
  credential_source: {url: $url, headers: {Authorization: ("Bearer " + $token)}, format: {type: "json", subject_token_field_name: "value"}}
}' > "$GOOGLE_APPLICATION_CREDENTIALS"
gcloud auth print-access-token --quiet | docker login -u oauth2accesstoken --password-stdin https://europe-central2-docker.pkg.dev
repository="europe-central2-docker.pkg.dev/$GCP_PROJECT_ID/gitops-smoke/validation"
image="$repository:candidate-$GITHUB_SHA-$fail_ready"
docker tag "$local_image" "$image"
docker push "$image"
digest=$(docker image inspect "$image" --format '{{json .RepoDigests}}' | jq -er --arg repo "$repository" '.[] | select(startswith($repo + "@")) | split("@")[1]')
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]
# Exercise a separate repository using a uniquely named synthetic image. An
# unexpected successful push is a failed exercise requiring private cleanup.
forbidden="europe-central2-docker.pkg.dev/$GCP_PROJECT_ID/uchiva/gitops-smoke-denial:candidate-$GITHUB_SHA-$fail_ready"
docker tag "$local_image" "$forbidden"
if docker push "$forbidden" > "$work/denial.log" 2>&1; then
  exit 1
fi
grep -Eiq 'denied|permission|403|unauthorized' "$work/denial.log"
status=succeeded
