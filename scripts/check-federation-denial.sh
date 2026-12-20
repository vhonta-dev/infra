#!/usr/bin/env bash
# This deliberately runs from a different workflow than the approved one.
# A successful credential exchange indicates a failure of the trust boundary.
set +x
set -euo pipefail
umask 077
exec 3>&1
exec >/dev/null 2>&1
work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/federation-denial.XXXXXXXX") || exit 1
result=failed
finish() {
  trap - EXIT
  rm -rf -- "$work"
  printf 'Status: %s\nRun: %s/%s\n' "$result" "${GITHUB_RUN_ID:-unknown}" "${GITHUB_RUN_ATTEMPT:-unknown}" >&3
  [[ "$result" == succeeded ]]
  exit $?
}
trap finish EXIT
: "${GCP_WORKLOAD_IDENTITY_PROVIDER:?}" "${ACTIONS_ID_TOKEN_REQUEST_URL:?}" "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:?}"
audience=$(jq -rn --arg value "https://iam.googleapis.com/$GCP_WORKLOAD_IDENTITY_PROVIDER" '$value|@uri')
curl --silent --show-error --fail \
  -H "Authorization: Bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
  "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$audience" >"$work/github-token.json"
jq -e '.value | type == "string" and length > 0' "$work/github-token.json" >/dev/null
jq -n --arg audience "//iam.googleapis.com/$GCP_WORKLOAD_IDENTITY_PROVIDER" \
  --slurpfile token "$work/github-token.json" '{
  audience: $audience,
  grantType: "urn:ietf:params:oauth:grant-type:token-exchange",
  requestedTokenType: "urn:ietf:params:oauth:token-type:access_token",
  scope: "https://www.googleapis.com/auth/cloud-platform",
  subjectTokenType: "urn:ietf:params:oauth:token-type:jwt",
  subjectToken: $token[0].value
}' >"$work/request.json"
# Check the actual STS attribute-condition rejection, rather than treating
# an outage or malformed exchange as evidence of a denied workflow.
response=$(curl --silent --show-error -w '%{http_code}' -o "$work/response.json" \
  -H 'Content-Type: application/json' --data-binary "@$work/request.json" \
  https://sts.googleapis.com/v1/token)
[[ "$response" == 400 || "$response" == 403 ]]
jq -e '.error_description | ascii_downcase | contains("attribute condition")' "$work/response.json" >/dev/null
result=succeeded
