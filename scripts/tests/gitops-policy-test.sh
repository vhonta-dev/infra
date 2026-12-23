#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R "$root/gitops" "$work/gitops"
ruby "$root/scripts/gitops/validate.rb" "$work"
# Private registry prefix injection retains a reviewed, immutable source digest.
app_dir="$work/gitops/apps/gitops-smoke"
cat > "$work/delivery.json" <<'JSON'
{"registries":{"gitops-smoke":"europe-central2-docker.pkg.dev/dummy-project/gitops-smoke"}}
JSON
python3 "$root/scripts/gitops/render-application.py" "$work/delivery.json" gitops-smoke validation > "$work/application.json"
python3 - "$app_dir" "$work/application.json" <<'PYTHON'
import json, re, sys
from pathlib import Path
app = Path(sys.argv[1])
source = json.loads(Path(sys.argv[2]).read_text())["spec"]["source"]
old, new = source["kustomize"]["images"][0].split("=", 1)
deployment = app / "deployment.yaml"
fixture = deployment.read_text().replace("replicas: 0", "replicas: 1")
fixture = re.sub(r"(?<=@sha256:)[0-9a-f]{64}", "a" * 64, fixture, count=1)
fixture = re.sub(r'(?<=source-revision: ")[0-9a-f]{40}', "b" * 40, fixture, count=1)
deployment.write_text(fixture)
kustomization = app / "kustomization.yaml"
kustomization.write_text(kustomization.read_text() + "images:\n  - name: " + old + "\n    newName: " + new + "\n")
PYTHON
kubectl kustomize "$app_dir" > "$work/manifest.yaml"
grep -q 'image: europe-central2-docker.pkg.dev/dummy-project/gitops-smoke/validation@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$work/manifest.yaml"
# Restore the public fixture before checking duplicate routes.
cp "$root/gitops/apps/gitops-smoke/"*.yaml "$app_dir/"
# An additional ingress claiming the approved hostname must fail PR validation.
source="$work/gitops/apps/gitops-smoke/ingress.yaml"
sed -e 's/^  name: validation$/  name: duplicate/' -e 's/gitops-smoke-validation-limits/gitops-smoke-duplicate-limits/' "$source" > "$work/gitops/apps/gitops-smoke/duplicate.yaml"
printf '  - duplicate.yaml\n' >> "$work/gitops/apps/gitops-smoke/kustomization.yaml"
if ruby "$root/scripts/gitops/validate.rb" "$work" > "$work/duplicate.log" 2>&1; then
  echo 'Duplicate hostname unexpectedly accepted' >&2
  exit 1
fi
grep -Eq 'Duplicate hostname route|Unassigned hostname' "$work/duplicate.log"
echo 'Conflicting hostname rejected.'

# The private stores must request a projected token with the same audience
# accepted by the federation provider and used in the STS exchange.
cat > "$work/workload.json" <<'JSON'
{"project_id":"dummy-project","project_number":"123","audience":"//iam.googleapis.com/projects/123/locations/global/workloadIdentityPools/k3s-workloads/providers/k3s-issuer","buckets":{"uchiva-assets":"dummy-project-uchiva-assets","uchiva-exports":"dummy-project-uchiva-exports"}}
JSON
cat > "$work/database.json" <<'JSON'
{"host":"10.61.0.5","ca":"-----BEGIN CERTIFICATE-----\nfixture\n-----END CERTIFICATE-----","databases":{"uchiva":{"database":"uchiva"}}}
JSON
python3 "$root/scripts/data-services/render-application.py" "$work/workload.json" "$work/database.json" > "$work/data-application.json"
python3 - "$work/workload.json" "$work/data-application.json" <<'PYTHON'
import json, sys
from pathlib import Path
audience = json.loads(Path(sys.argv[1]).read_text())["audience"]
patches = json.loads(Path(sys.argv[2]).read_text())["spec"]["source"]["kustomize"]["patches"]
stores = [json.loads(patch["patch"]) for patch in patches if patch["target"]["kind"] == "SecretStore"]
assert len(stores) == 3
for store in stores:
    values = {operation["path"]: operation["value"] for operation in store}
    prefix = "/spec/provider/gcpsm/auth/workloadIdentityFederation/"
    assert values[prefix + "audience"] == audience
    assert values[prefix + "serviceAccountRef/audiences"] == [audience]
PYTHON
echo 'All private SecretStores request the approved workload token audience.'

# Bounded, restricted, digest-pinned CronJobs are accepted, while unsafe or
# diverging CronJob manifests are rejected before merge.
cp -R "$root/gitops" "$work/cron-valid-gitops"
mkdir -p "$work/cron-valid"
mv "$work/cron-valid-gitops" "$work/cron-valid/gitops"
uchiva_rev=$(ruby -ryaml -e 'puts YAML.safe_load(File.read(ARGV[0]))["spec"]["template"]["metadata"]["annotations"]["platform.vhonta.dev/source-revision"]' "$root/gitops/apps/uchiva/deployment.yaml")
uchiva_img=$(ruby -ryaml -e 'puts YAML.safe_load(File.read(ARGV[0]))["spec"]["template"]["spec"]["containers"][0]["image"]' "$root/gitops/apps/uchiva/deployment.yaml")
cat > "$work/cron-valid/gitops/apps/uchiva/housekeeping-cronjob.yaml" <<YAML
apiVersion: batch/v1
kind: CronJob
metadata:
  name: uchiva-housekeeping
  namespace: uchiva
spec:
  schedule: "30 4 * * *"
  timeZone: Etc/UTC
  concurrencyPolicy: Forbid
  jobTemplate:
    spec:
      backoffLimit: 1
      activeDeadlineSeconds: 600
      ttlSecondsAfterFinished: 3600
      template:
        metadata:
          annotations:
            platform.vhonta.dev/source-revision: "$uchiva_rev"
        spec:
          serviceAccountName: runtime
          automountServiceAccountToken: false
          restartPolicy: Never
          securityContext:
            runAsNonRoot: true
            runAsUser: 1000
            runAsGroup: 1000
            seccompProfile:
              type: RuntimeDefault
          containers:
            - name: housekeeping
              image: $uchiva_img
              securityContext:
                allowPrivilegeEscalation: false
                readOnlyRootFilesystem: true
                capabilities:
                  drop: [ALL]
              resources:
                requests: {cpu: 100m, memory: 128Mi, ephemeral-storage: 64Mi}
                limits: {cpu: 250m, memory: 256Mi, ephemeral-storage: 128Mi}
YAML
python3 - "$work/cron-valid/gitops/apps/uchiva/kustomization.yaml" <<'PY'
import sys
from pathlib import Path
k = Path(sys.argv[1])
t = k.read_text()
if 'housekeeping-cronjob.yaml' not in t:
    assert '  - ingress.yaml\n' in t
    k.write_text(t.replace('  - ingress.yaml\n', '  - ingress.yaml\n  - housekeeping-cronjob.yaml\n', 1))
PY
cp "$work/cron-valid/gitops/apps/uchiva/housekeeping-cronjob.yaml" "$work/cron-base.yaml"
ruby "$root/scripts/gitops/validate.rb" "$work/cron-valid" >/dev/null
for mode in concurrency ttl digest revision resources security; do
  cp "$work/cron-base.yaml" "$work/cron-valid/gitops/apps/uchiva/housekeeping-cronjob.yaml"
  python3 - "$work/cron-valid/gitops/apps/uchiva/housekeeping-cronjob.yaml" "$mode" <<'PYTHON'
import re, sys
from pathlib import Path
p = Path(sys.argv[1])
mode = sys.argv[2]
text = p.read_text()
if mode == 'concurrency':
    text = text.replace('concurrencyPolicy: Forbid', 'concurrencyPolicy: Allow')
elif mode == 'ttl':
    text = text.replace('ttlSecondsAfterFinished: 3600', 'ttlSecondsAfterFinished: 0')
elif mode == 'digest':
    text = re.sub(r'@sha256:[0-9a-f]{64}', ':latest', text)
elif mode == 'revision':
    text = re.sub(r'source-revision: "[0-9a-f]{40}"', 'source-revision: "' + 'f'*40 + '"', text)
elif mode == 'resources':
    text = text.replace('ephemeral-storage: 128Mi', 'foo: 1')
elif mode == 'security':
    text = text.replace('runAsNonRoot: true', 'runAsNonRoot: false')
p.write_text(text)
PYTHON
  if ruby "$root/scripts/gitops/validate.rb" "$work/cron-valid" >/dev/null 2>&1; then
    echo "Invalid CronJob ($mode) unexpectedly accepted" >&2
    exit 1
  fi
done
echo 'CronJob validation policy passed.'
