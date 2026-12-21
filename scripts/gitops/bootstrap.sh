#!/usr/bin/env bash
# Run from the reviewed checkout via the privileged private IAP path.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
: "${KUBECONFIG:?Use the private maintainer kubeconfig on the K3s node}"
helm upgrade --install argocd argo-cd --repo https://argoproj.github.io/argo-helm \
  --version 10.20.12 --namespace argocd --create-namespace \
  --values "$root/gitops/platform/argocd/values.yaml" --wait --timeout 10m
k3s kubectl apply -f "$root/gitops/platform/argocd/network.yaml"
# Avoid becoming a second writer of platform policies on later bootstrap runs.
if [[ -z $(k3s kubectl -n argocd get application platform-root --ignore-not-found -o name) ]]; then
  k3s kubectl apply -f "$root/gitops/platform/argocd/projects.yaml"
  k3s kubectl apply -f "$root/gitops/platform/argocd/root.yaml"
fi
printf 'Argo CD is installed. Review the initial root application diff privately before enabling reconciliation.\n'
