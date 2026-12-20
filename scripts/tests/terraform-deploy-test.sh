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
    for argument in "$@"; do
      if [[ "$argument" == -out=* ]]; then
        printf 'synthetic-private-saved-plan\n' >"${argument#-out=}"
      fi
    done
    if [[ "$MODE" == plan-failure ]]; then exit 7; fi
    ;;
  show)
    if [[ "$2" == -json ]]; then
      printf '{"resource_changes":[{"change":{"actions":["create"]},"name":"synthetic-resource-name"},{"change":{"actions":["update"]}},{"change":{"actions":["delete","create"]}}]}\n'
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
if [[ "$MODE" == upload-failure && "$destination" == gs://* ]]; then
  printf 'synthetic-private-upload-error\n' >&2
  exit 13
fi
if [[ "$source" == gs://* ]]; then
  cp "$PRIVATE_STORE/${source##*/}" "$destination"
else
  cp "$source" "$PRIVATE_STORE/${destination##*/}"
fi
MOCK
cat >"$fixture/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -eu
destination=''
while [[ "$#" -gt 0 ]]; do
  if [[ "$1" == -o ]]; then
    destination=$2
    shift
  fi
  shift
done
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
export ACTIONS_ID_TOKEN_REQUEST_URL='https://example.invalid/oidc?api-version=2.0' ACTIONS_ID_TOKEN_REQUEST_TOKEN=synthetic-request-token
export GITHUB_RUN_ID=123456 GITHUB_RUN_ATTEMPT=1 GITHUB_SHA=0123456789012345678901234567890123456789
export RUNNER_TEMP="$fixture/runner"
cd "$root"

check_run() {
  local mode=$1 stage=$2 expected=$3
  local actual=0
  export MODE="$mode" GITHUB_STEP_SUMMARY="$fixture/$mode-summary"
  bash scripts/terraform-deploy.sh "$stage" >"$fixture/$mode-public" 2>&1 || actual=$?
  if [[ "$expected" == success ]]; then
    [[ "$actual" == 0 ]]
    grep -Fx 'Status: succeeded' "$fixture/$mode-public" >/dev/null
  else
    [[ "$actual" != 0 ]]
    grep -Fx 'Status: failed' "$fixture/$mode-public" >/dev/null
  fi
  grep -Fx 'Run: 123456/1' "$fixture/$mode-public" >/dev/null
  if grep -E 'synthetic-|https://|gs://|terraform\.tfplan' "$fixture/$mode-public" "$GITHUB_STEP_SUMMARY"; then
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
check_run plan-failure plan failure
grep -F 'synthetic-private-state-value' "$PRIVATE_STORE/plan-diagnostics.log" >/dev/null
check_run upload-failure plan failure
check_run auth-failure plan failure
check_run unexpected-privileged-access plan failure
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
