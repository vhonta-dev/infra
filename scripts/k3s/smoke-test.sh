#!/usr/bin/env bash
# Run privately on the pilot node as root. The two namespaces contain fixtures only.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
namespaces=(platform-smoke-a platform-smoke-b)
work=$(mktemp -d)
host_probe_pid=''
trap 'if [[ -n "$host_probe_pid" ]]; then kill "$host_probe_pid" 2>/dev/null || true; fi; rm -rf "$work"' EXIT

k() { k3s kubectl "$@"; }
gitops_ingress_active() {
  [[ -n $(k get validatingadmissionpolicybinding tenant-ingress-hosts --ignore-not-found -o name) ]]
}
owned_namespace() {
  [[ $(k get namespace "$1" -o 'jsonpath={.metadata.labels.platform\.vhonta\.dev/smoke}' 2>/dev/null) == 'true' ]]
}
require_owned_namespaces() {
  for namespace in "${namespaces[@]}"; do
    owned_namespace "$namespace" || { echo "Missing owned smoke namespace: $namespace" >&2; exit 1; }
  done
}

case ${1:-} in
  prepare)
    cp -R "$root/gitops/platform/policies" "$work/policies"
    for namespace in "${namespaces[@]}"; do
      if k get namespace "$namespace" >/dev/null 2>&1 && ! owned_namespace "$namespace"; then
        echo "Namespace $namespace already exists without the smoke label" >&2
        exit 1
      fi
      mkdir -p "$work/$namespace"
      cat >"$work/$namespace/kustomization.yaml" <<YAML
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: $namespace
resources:
  - ../policies
patches:
  - target:
      kind: Namespace
    patch: |-
      - op: add
        path: /metadata/labels/platform.vhonta.dev~1smoke
        value: "true"
YAML
      k apply -k "$work/$namespace"
      k -n "$namespace" create rolebinding smoke-deployer --role=workload-deployer \
        --group="$namespace-deployers" --dry-run=client -o yaml | k apply -f -
      k -n "$namespace" apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: smoke-http
spec:
  replicas: 1
  selector:
    matchLabels: {app: smoke-http}
  template:
    metadata:
      labels:
        app: smoke-http
        platform.vhonta.dev/http-ingress: "true"
    spec:
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
        fsGroup: 10001
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: http
          image: busybox:1.37.0
          command: [sh, -ec, 'echo healthy > /www/index.html; exec httpd -f -p 8080 -h /www']
          ports: [{containerPort: 8080}]
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
          volumeMounts: [{name: www, mountPath: /www}]
          readinessProbe:
            httpGet: {path: /, port: 8080}
      volumes:
        - name: www
          emptyDir: {sizeLimit: 16Mi}
---
apiVersion: v1
kind: Service
metadata:
  name: smoke-http
spec:
  selector: {app: smoke-http}
  ports: [{port: 8080, targetPort: 8080}]
YAML
      k -n "$namespace" rollout status deployment/smoke-http --timeout=300s
    done
    if ! gitops_ingress_active; then
      k -n "${namespaces[0]}" apply -f - <<'YAML'
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: smoke-http
spec:
  ingressClassName: traefik
  rules:
    - host: cluster-smoke.invalid
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: smoke-http
                port: {number: 8080}
YAML
    fi
    ;;
  check)
    require_owned_namespaces
    for namespace in "${namespaces[@]}"; do
      k -n "$namespace" rollout status deployment/smoke-http --timeout=180s
    done
    # Execute as a non-root workload with the tenant's actual network policy.
    pod_b_ip=$(k -n "${namespaces[1]}" get pods -l app=smoke-http -o jsonpath='{.items[0].status.podIP}')
    [[ -n "$pod_b_ip" ]]
    k -n "${namespaces[0]}" exec deployment/smoke-http -- wget -T 5 -qO- http://smoke-http:8080/ | grep -Fx healthy >/dev/null
    k -n "${namespaces[0]}" exec deployment/smoke-http -- nslookup example.com >/dev/null
    if k -n "${namespaces[0]}" exec deployment/smoke-http -- wget -T 3 -qO- "http://$pod_b_ip:8080/" >/dev/null 2>&1; then
      echo 'Cross-namespace pod access unexpectedly allowed' >&2; exit 1
    fi
    if k -n "${namespaces[0]}" exec deployment/smoke-http -- wget -T 3 -qO- http://smoke-http.platform-smoke-b.svc.cluster.local:8080/ >/dev/null 2>&1; then
      echo 'Cross-namespace service access unexpectedly allowed' >&2; exit 1
    fi
    # Deliberately allow the metadata IP in a disposable policy to independently
    # test the host firewall. The fixture namespaces are removed on cleanup.
    k -n "${namespaces[0]}" apply -f - <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: smoke-metadata-host-firewall
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - ipBlock: {cidr: 169.254.169.254/32}
      ports: [{protocol: TCP, port: 80}]
    - to:
        - ipBlock: {cidr: 10.60.0.10/32}
      ports: [{protocol: TCP, port: 18080}]
YAML
    if k -n "${namespaces[0]}" exec deployment/smoke-http -- wget -T 3 -qO- --header='Metadata-Flavor: Google' http://169.254.169.254/computeMetadata/v1/instance/id >/dev/null 2>&1; then
      k -n "${namespaces[0]}" delete networkpolicy smoke-metadata-host-firewall
      echo 'Metadata access unexpectedly allowed' >&2; exit 1
    fi
    printf 'host-probe\n' >"$work/index.html"
    python3 -m http.server 18080 --bind 10.60.0.10 --directory "$work" >"$work/host-probe.log" 2>&1 &
    host_probe_pid=$!
    curl --fail --silent --retry 5 --retry-connrefused --max-time 3 http://10.60.0.10:18080/ | grep -Fx host-probe >/dev/null
    if k -n "${namespaces[0]}" exec deployment/smoke-http -- wget -T 3 -qO- http://10.60.0.10:18080/ >/dev/null 2>&1; then
      k -n "${namespaces[0]}" delete networkpolicy smoke-metadata-host-firewall
      echo 'Host access unexpectedly allowed' >&2; exit 1
    fi
    kill "$host_probe_pid"
    host_probe_pid=''
    k -n "${namespaces[0]}" delete networkpolicy smoke-metadata-host-firewall

    [[ $(k auth can-i create deployments -n "${namespaces[0]}" --as=smoke-deployer --as-group="${namespaces[0]}-deployers") == yes ]]
    [[ $(k auth can-i list pods -n "${namespaces[1]}" --as=smoke-deployer --as-group="${namespaces[0]}-deployers") == no ]]
    [[ $(k auth can-i get secrets -n "${namespaces[0]}" --as="system:serviceaccount:${namespaces[0]}:default") == no ]]

    # Check admission in the actual namespace without persisting an unsafe pod.
    for violation in hostNetwork privileged hostPath; do
      python3 - "$violation" >"$work/admission.json" <<'PY'
import json, sys

container = {
    "name": "probe", "image": "busybox:1.37.0",
    "securityContext": {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}},
}
spec = {
    "securityContext": {"runAsNonRoot": True, "runAsUser": 10001, "seccompProfile": {"type": "RuntimeDefault"}},
    "containers": [container],
}
violation = sys.argv[1]
if violation == "hostNetwork":
    spec["hostNetwork"] = True
elif violation == "privileged":
    container["securityContext"]["privileged"] = True
else:
    spec["volumes"] = [{"name": "host", "hostPath": {"path": "/"}}]
print(json.dumps({"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "rejected"}, "spec": spec}))
PY
      if k -n "${namespaces[0]}" apply --dry-run=server -f "$work/admission.json" >"$work/admission.log" 2>&1; then
        echo 'Unsafe workload admission unexpectedly allowed' >&2; exit 1
      fi
      grep -qi 'violates PodSecurity' "$work/admission.log"
      grep -qi "$violation" "$work/admission.log"
    done
    if k -n "${namespaces[0]}" apply --dry-run=server -f - >"$work/quota.log" 2>&1 <<'YAML'
apiVersion: v1
kind: Pod
metadata: {name: exceeds-quota}
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 10001
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: over-budget
      image: busybox:1.37.0
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: {drop: [ALL]}
      resources:
        requests: {cpu: "1", memory: 64Mi, ephemeral-storage: 64Mi}
        limits: {cpu: "1", memory: 128Mi, ephemeral-storage: 128Mi}
YAML
    then
      echo 'Quota unexpectedly allowed an oversized workload' >&2; exit 1
    fi
    grep -qi 'exceeded quota' "$work/quota.log"
    if gitops_ingress_active; then
      echo "Verify HTTPS through the approved GitOps validation hostname separately."
    else
      curl --fail --silent --show-error --max-time 10 -H 'Host: cluster-smoke.invalid' http://10.60.0.10/ | grep -Fx healthy >/dev/null
    fi
    k top nodes
    k top pods --all-namespaces
    echo 'Synthetic cluster policy and capacity checks passed.'
    ;;
  cleanup)
    for namespace in "${namespaces[@]}"; do
      if owned_namespace "$namespace"; then k delete namespace "$namespace"; fi
    done
    ;;
  *) echo 'Usage: smoke-test.sh prepare|check|cleanup' >&2; exit 2 ;;
esac
