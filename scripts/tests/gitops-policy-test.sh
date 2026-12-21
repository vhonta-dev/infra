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
