#!/usr/bin/env bash
# Run through the authenticated IAP maintenance path on the approved node.
set -euo pipefail
umask 077
if [[ $(id -u) != 0 ]]; then
  echo 'Run as root on the approved node.' >&2
  exit 1
fi
root=$(cd "$(dirname "$0")/wireguard-admin" && pwd)
exec 9>/run/shared-wireguard-admin-install.lock
flock 9
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
systemctl is-active --quiet shared-wireguard-admin.service
systemctl is-active --quiet shared-wireguard-admin-firewall.service
nft list table inet shared_wireguard_admin >/dev/null
upstream=$(bash "$root/check-argo-upstream.sh")

cat >"$work/shared-wireguard-argo-ready.service" <<EOF
[Unit]
Description=Verify the private Argo CD service and certificate hostname
BindsTo=shared-wireguard-admin.service k3s.service
PartOf=shared-wireguard-admin.service k3s.service
After=shared-wireguard-admin.service k3s.service

[Service]
Type=oneshot
RemainAfterExit=yes
TimeoutStartSec=400s
ExecStart=/usr/local/libexec/shared-wireguard-argo-ready $upstream
EOF
cat >"$work/shared-wireguard-argo.service" <<EOF
[Unit]
Description=Unprivileged TCP relay to the verified Argo CD service
BindsTo=shared-wireguard-argo.socket
PartOf=shared-wireguard-argo.socket
After=shared-wireguard-argo.socket

[Service]
ExecStart=/usr/lib/systemd/systemd-socket-proxyd $upstream:443
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
RestrictAddressFamilies=AF_INET AF_UNIX
CapabilityBoundingSet=
EOF
install -d -o root -g root -m 0755 /usr/local/libexec
install -o root -g root -m 0700 "$root/check-argo-upstream.sh" /usr/local/libexec/shared-wireguard-argo-ready
cp "$root/shared-wireguard-argo.socket" "$work/"
systemd-analyze verify "$work/shared-wireguard-argo-ready.service" "$work/shared-wireguard-argo.socket" "$work/shared-wireguard-argo.service"

# Close old connections before changing the target; never leave an old socket
# forwarding to a recycled ClusterIP during reconciliation.
systemctl stop shared-wireguard-argo.socket shared-wireguard-argo-ready.service 2>/dev/null || true
for unit in shared-wireguard-argo-ready.service shared-wireguard-argo.socket shared-wireguard-argo.service; do
  install -o root -g root -m 0644 "$work/$unit" "/etc/systemd/system/$unit"
done
systemctl daemon-reload
systemctl enable --now shared-wireguard-argo.socket
systemctl is-active --quiet shared-wireguard-argo-ready.service shared-wireguard-argo.socket
printf 'Argo relay: 10.250.254.1:8443 -> %s:443\n' "$upstream"
