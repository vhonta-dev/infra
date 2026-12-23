#!/usr/bin/env bash
# Root-only readiness check for the socket. The proxy itself has no credentials.
set -euo pipefail
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
expected=${1:-}

for _ in {1..30}; do
  if /usr/local/bin/k3s kubectl --request-timeout=5s -n argocd get service argocd-server -o json >"$work/service.json" &&
     upstream=$(python3 - "$work/service.json" <<'PY'
import ipaddress
import json
import sys

with open(sys.argv[1]) as stream:
    service = json.load(stream)
spec = service["spec"]
if (spec.get("type") != "ClusterIP" or spec.get("externalIPs") or
    spec.get("clusterIPs") != [spec.get("clusterIP")] or
    not any(port["port"] == 443 and port.get("protocol", "TCP") == "TCP" for port in spec["ports"])):
    sys.exit("Expected a single private ClusterIP Argo service on TCP 443")
address = ipaddress.IPv4Address(spec["clusterIP"])
if address not in ipaddress.IPv4Network("10.43.0.0/16"):
    sys.exit("Argo service address is outside the enrolled service range")
print(address)
PY
     ) &&
     [[ -z $expected || $upstream == "$expected" ]]; then
    # s_client may report a peer's EOF after receiving its certificate.
    timeout 5 openssl s_client -connect "$upstream:443" -servername argocd-server.argocd -showcerts </dev/null >"$work/chain.pem" 2>/dev/null || true
    if openssl x509 -in "$work/chain.pem" -out "$work/argo.pem" &&
       openssl verify -partial_chain -CAfile "$work/argo.pem" -verify_hostname argocd-server.argocd "$work/argo.pem" >/dev/null; then
      printf '%s\n' "$upstream"
      exit 0
    fi
  fi
  sleep 2
done
echo 'Argo ClusterIP or TLS hostname could not be verified. Reconcile through IAP.' >&2
exit 1
