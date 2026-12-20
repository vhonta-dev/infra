#!/usr/bin/env bash
# Run with the maintainer's restricted admin connection to the node.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)

if [[ $(id -u) != 0 ]]; then
  echo 'Run this script as root on the approved K3s node.' >&2
  exit 1
fi

k3s kubectl apply -k "$root/gitops/platform"
k3s kubectl wait --for=condition=Ready node --all --timeout=300s
k3s kubectl -n kube-system rollout status deployment/traefik --timeout=300s
k3s kubectl -n kube-system rollout status deployment/coredns --timeout=300s
