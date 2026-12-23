#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R "$root/gitops" "$work/gitops"
app="$work/gitops/apps/uchiva"
cat > "$work/delivery.json" <<'JSON'
{"registries":{"uchiva":"europe-central2-docker.pkg.dev/dummy-project/uchiva"}}
JSON
cat > "$work/workload.json" <<'JSON'
{"project_id":"dummy-project","project_number":"123","audience":"//iam.googleapis.com/projects/123/locations/global/workloadIdentityPools/k3s-workloads/providers/k3s-issuer"}
JSON
cat > "$work/identity.json" <<'JSON'
{"project_id":"vhonta-uchiva-auth","audience":"vhonta-uchiva-auth","issuer":"https://securetoken.google.com/vhonta-uchiva-auth","auth_domain":"auth.uchiva.vhonta.dev","workload_audience":"//iam.googleapis.com/projects/123/locations/global/workloadIdentityPools/k3s-workloads/providers/k3s-issuer","impersonation_url":"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/uchiva-identity-runtime@vhonta-uchiva-auth.iam.gserviceaccount.com:generateAccessToken"}
JSON
printf '%s\n' synthetic-owner-uid > "$work/owner.local"
chmod 600 "$work/owner.local"
render() {
  python3 "$root/scripts/gitops/render-application.py" "$work/delivery.json" uchiva uchiva --workload-contract "$work/workload.json" --identity-contract "$work/identity.json" --owner-uid-file "$work/owner.local"
}
render > "$work/application.json"
# Render the private overrides with the actual Kustomize implementation.
python3 - "$app" "$work/application.json" <<'PYTHON'
import json, sys
from pathlib import Path
app = Path(sys.argv[1])
source = json.loads(Path(sys.argv[2]).read_text())["spec"]["source"]["kustomize"]
old, new = source["images"][0].split("=", 1)
with (app / "kustomization.yaml").open("a") as f:
    f.write("images:\n- name: " + old + "\n  newName: " + new + "\npatches:\n")
    for patch in source["patches"]:
        f.write("- " + json.dumps(patch) + "\n")
PYTHON
kubectl kustomize "$root/gitops/apps/uchiva" > "$work/public-app.yaml"
kubectl kustomize "$app" > "$work/app.yaml"
kubectl kustomize "$work/gitops/platform" > "$work/platform.yaml"
kubectl kustomize "$work/gitops/platform/data-services" > "$work/data.yaml"
ruby -ryaml -rjson - "$work/app.yaml" "$work/platform.yaml" "$work/data.yaml" "$work/public-app.yaml" <<'RUBY'
read = ->(path) { File.read(path).split(/^---\s*$/).map { |doc| YAML.safe_load(doc, aliases: false) }.compact }
public_app = read.call(ARGV.pop)
resources = ARGV.flat_map { |path| read.call(path) }
get = ->(kind, name, namespace = 'uchiva') { resources.find { |r| r['kind'] == kind && r['metadata']['name'] == name && r['metadata']['namespace'] == namespace } || abort("Missing #{kind}/#{name}") }
app = get.call('Deployment', 'uchiva')['spec']
proxy = get.call('Deployment', 'push-proxy')['spec']
{'uchiva' => app, 'push-proxy' => proxy}.each do |name, deployment|
  source = public_app.find { |r| r['kind'] == 'Deployment' && r['metadata']['name'] == name }.fetch('spec')
  abort 'Replica or strategy changed' unless deployment['replicas'] == source['replicas'] && [0, 1].include?(deployment['replicas']) && deployment['strategy']['type'] == 'Recreate'
  source_template = source.fetch('template')
  rendered_template = deployment.fetch('template')
  expected_image = source_template['spec']['containers'][0]['image'].sub('registry.invalid/uchiva/', 'europe-central2-docker.pkg.dev/dummy-project/uchiva/')
  abort 'Runtime image pin changed' unless rendered_template['spec']['containers'][0]['image'] == expected_image
  abort 'Source revision changed' unless rendered_template['metadata']['annotations']['platform.vhonta.dev/source-revision'] == source_template['metadata']['annotations']['platform.vhonta.dev/source-revision']
end
pod = app['template']['spec']
asserted = pod['volumes'].find { |v| v['name'] == 'workload-token' }['projected']['sources'][0]['serviceAccountToken']['audience']
config = get.call('ConfigMap', 'identity-contract')['data']
abort 'Wrong workload or Firebase token audience' unless asserted == JSON.parse(config['credentials.json'])['audience'] && asserted.include?('/projects/123/')
abort 'Missing verified owner' unless config['UCHIVA_OWNER_FIREBASE_UID'] == 'synthetic-owner-uid'
abort 'Wrong runtime identity' unless pod['serviceAccountName'] == 'runtime' && pod['automountServiceAccountToken'] == false
proxy_pod = proxy['template']['spec']
abort 'Proxy obtained credentials' unless proxy_pod['automountServiceAccountToken'] == false && !proxy_pod.key?('serviceAccountName') && proxy_pod['volumes'].map { |v| v['name'] } == ['code'] && !proxy_pod['containers'][0].key?('env')
%w[dns-and-internal-services approved-data-services].each do |name|
  selector = get.call('NetworkPolicy', name)['spec']['podSelector']
  abort 'Proxy may use private services' unless selector['matchExpressions'].include?({'key' => 'platform.vhonta.dev/push-egress', 'operator' => 'DoesNotExist'})
end
policy = get.call('NetworkPolicy', 'restricted-push-proxy')['spec']
abort 'Proxy accepts other namespaces' unless policy['ingress'] == [{'from' => [{'podSelector' => {'matchLabels' => {'app' => 'uchiva'}}}], 'ports' => [{'protocol' => 'TCP', 'port' => 3128}]}]
except = policy['egress'][1]['to'][0]['ipBlock']['except']
%w[10.0.0.0/8 127.0.0.0/8 169.254.0.0/16 199.36.153.8/30].each { |network| abort 'Unsafe proxy IP policy' unless except.include?(network) }
cron = get.call('CronJob', 'uchiva-housekeeping')['spec']
cron_source = public_app.find { |r| r['kind'] == 'CronJob' && r['metadata']['name'] == 'uchiva-housekeeping' }.fetch('spec')
cron_template = cron['jobTemplate']['spec']['template']
cron_source_template = cron_source['jobTemplate']['spec']['template']
expected_cron_image = cron_source_template['spec']['containers'][0]['image'].sub('registry.invalid/uchiva/', 'europe-central2-docker.pkg.dev/dummy-project/uchiva/')
abort 'Housekeeping image pin changed' unless cron_template['spec']['containers'][0]['image'] == expected_cron_image
abort 'Housekeeping revision mismatch' unless cron_template['metadata']['annotations']['platform.vhonta.dev/source-revision'] == app['template']['metadata']['annotations']['platform.vhonta.dev/source-revision']
cron_pod = cron_template['spec']
cron_audience = cron_pod['volumes'].find { |v| v['name'] == 'workload-token' }['projected']['sources'][0]['serviceAccountToken']['audience']
abort 'Wrong housekeeping workload token audience' unless cron_audience == asserted
abort 'Housekeeping lost required volumes' unless cron_pod['volumes'].map { |v| v['name'] }.sort == %w[asset-credential ca firebase-credential tmp workload-token]
abort 'Wrong housekeeping identity' unless cron_pod['serviceAccountName'] == 'runtime' && cron_pod['automountServiceAccountToken'] == false && cron_pod['restartPolicy'] == 'Never'
cron_container = cron_pod['containers'][0]
abort 'Housekeeping command or pool limit wrong' unless cron_container['command'] == ['node', 'apps/backend/dist/account-deletion/run-housekeeping.js'] && cron_container['env'].include?({'name' => 'PGPOOL_MAX', 'value' => '1'})
cron_env_names = cron_container['env'].map { |e| e['name'] }
abort 'Housekeeping must omit session/VAPID/proxy secrets' if (cron_env_names & %w[APPLICATION_SESSION_KEY_ID APPLICATION_SESSION_KEYS APPLICATION_SESSION_RECOVERY_KEY VAPID_PUBLIC_KEY VAPID_PRIVATE_KEY WEB_PUSH_PROXY_URL]).any?
requests = [app['template'], proxy['template'], cron_template].map { |tpl| tpl['spec']['containers'][0]['resources']['requests'] }
limits = [app['template'], proxy['template'], cron_template].map { |tpl| tpl['spec']['containers'][0]['resources']['limits'] }
quota = get.call('ResourceQuota', 'application-capacity')['spec']['hard']
{'cpu' => 'm', 'memory' => 'Mi'}.each_key do |resource|
  abort 'Uchiva resource quota exceeded' unless requests.sum { |r| r[resource].to_i } <= quota['requests.' + resource].to_i && limits.sum { |r| r[resource].to_i } <= quota['limits.' + resource].to_i
end
abort 'Uchiva quota not expanded for housekeeping' unless quota['requests.cpu'] == '400m' && quota['limits.cpu'] == '750m' && quota['requests.memory'] == '448Mi' && quota['limits.memory'] == '768Mi' && quota['pods'] == '6'
app_container = pod['containers'][0]
abort 'Uchiva readiness probe not tuned' unless app_container.dig('readinessProbe', 'periodSeconds') == 15 && app_container.dig('readinessProbe', 'failureThreshold') == 3
abort 'Uchiva graceful shutdown missing' unless pod['terminationGracePeriodSeconds'] == 30 && app_container.dig('lifecycle', 'preStop', 'exec', 'command') == ['sleep', '3']
compress = get.call('Middleware', 'uchiva-compress')['spec']['compress']
abort 'Uchiva compress middleware misconfigured' unless compress['minResponseBodyBytes'] == 1024 && (%w[text/event-stream image/webp image/png image/jpeg] - Array(compress['excludedContentTypes'])).empty?
chain = get.call('Middleware', 'uchiva-limits')['spec']['chain']['middlewares'].map { |m| m['name'] }
abort 'Uchiva compress middleware not chained' unless chain.include?('uchiva-compress')
es_intervals = resources.select { |r| r['kind'] == 'ExternalSecret' }.map { |r| r.dig('spec', 'refreshInterval') }
abort 'ExternalSecret refreshInterval must be 1h' unless es_intervals.size == 4 && es_intervals.uniq == ['1h']
puts 'Uchiva private rendering, projected identity, reviewed release, isolated proxy and resource budget passed.'
RUBY
# A wrong identity project must fail before rendering any private configuration.
sed 's/vhonta-uchiva-auth/other-project/g' "$work/identity.json" > "$work/identity-wrong.json"
mv "$work/identity-wrong.json" "$work/identity.json"
if render >/dev/null 2>&1; then
  echo 'Wrong Firebase identity contract unexpectedly accepted' >&2
  exit 1
fi
# Validate the actual public desired state and reject wrong namespace/TLS,
# excess replicas and a diverging app/proxy release before a review can merge.
cp -R "$root/gitops" "$work/invalid-gitops"
mkdir "$work/invalid"
mv "$work/invalid-gitops" "$work/invalid/gitops"
invalid="$work/invalid/gitops/apps/uchiva"
for mode in namespace tls replicas release; do
  cp "$root/gitops/apps/uchiva/"*.yaml "$invalid/"
  python3 - "$invalid" "$mode" <<'PYTHON'
import re, sys
from pathlib import Path
app = Path(sys.argv[1])
mode = sys.argv[2]
if mode == 'namespace':
    p = app / 'kustomization.yaml'
    p.write_text(p.read_text().replace('namespace: uchiva', 'namespace: gitops-smoke'))
elif mode == 'tls':
    p = app / 'ingress.yaml'
    p.write_text(p.read_text().replace('certresolver: letsencrypt', 'certresolver: staging'))
elif mode == 'replicas':
    p = app / 'deployment.yaml'
    text, count = re.subn(r'(?m)^(  replicas: )\d+$', r'\g<1>2', p.read_text())
    assert count == 1
    p.write_text(text)
else:
    p = app / 'deployment.yaml'
    text, count = re.subn(r'sha256:([a-f0-9]{64})', lambda m: 'sha256:' + ('b' if m[1] == 'a'*64 else 'a')*64, p.read_text())
    assert count == 1
    p.write_text(text)
PYTHON
  if ruby "$root/scripts/gitops/validate.rb" "$work/invalid" >/dev/null 2>&1; then
    echo "Invalid Uchiva $mode configuration unexpectedly accepted" >&2
    exit 1
  fi
done
revision=$(printf 'a%.0s' {1..40})
digest="sha256:$(printf 'b%.0s' {1..64})"
for mode in migrate receipts; do
  python3 "$root/scripts/gitops/render-uchiva-operation.py" "$work/delivery.json" "$mode" "$revision" "$digest" > "$work/job-$mode.json"
done
if python3 "$root/scripts/gitops/render-uchiva-operation.py" "$work/delivery.json" import "$revision" "$digest" >/dev/null 2>&1; then
  echo 'Retired Uchiva import operation unexpectedly accepted' >&2
  exit 1
fi
python3 - "$work" <<'PYTHON'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
for mode in ('migrate', 'receipts'):
    job = json.loads((root / f'job-{mode}.json').read_text())
    pod = job['spec']['template']['spec']
    container = pod['containers'][0]
    assert job['metadata']['namespace'] == 'uchiva-operations'
    assert pod['serviceAccountName'] == 'migration' and not pod['automountServiceAccountToken']
    assert container['image'] == 'europe-central2-docker.pkg.dev/dummy-project/uchiva/uchiva@sha256:' + 'b'*64
    assert {'name': 'PGUSER', 'value': 'uchiva_migration'} in container['env']
    assert {'name': 'PGPASSWORD', 'valueFrom': {'secretKeyRef': {'name':'migration-db','key':'password'}}} in container['env']
    assert all(v.get('projected') is None for v in pod['volumes'])
    assert job['spec']['backoffLimit'] == 0
print('Migration and recovery jobs use the exact reviewed digest and migration identity.')
PYTHON
node --test "$root/scripts/tests/push-proxy-test.mjs"
