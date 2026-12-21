#!/usr/bin/env bash
# Run with the maintainer's restricted admin connection to the node.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)

if [[ $(id -u) != 0 ]]; then
  echo 'Run this script as root on the approved K3s node.' >&2
  exit 1
fi

if [[ -n $(k3s kubectl get crd applications.argoproj.io --ignore-not-found -o name) ]] &&
   [[ -n $(k3s kubectl -n argocd get application platform-root --ignore-not-found -o name) ]]; then
  echo 'Platform policies are owned by Argo CD. Review and reconcile through GitOps.' >&2
  exit 1
fi
k3s kubectl apply -k "$root/gitops/platform/namespaces/uchiva"
k3s kubectl apply -f "$root/gitops/platform/tenant-service-policy.yaml"
k3s kubectl wait --for=condition=Ready node --all --timeout=300s
k3s kubectl -n kube-system rollout status deployment/traefik --timeout=300s
k3s kubectl -n kube-system rollout status deployment/coredns --timeout=300s
