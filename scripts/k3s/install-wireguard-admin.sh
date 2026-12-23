#!/usr/bin/env bash
# Run as root through an authenticated IAP session with the public UDP rule closed.
set +x
set -euo pipefail
umask 077

if [[ $(id -u) != 0 || $# != 1 ]]; then
  echo 'Usage (on the approved node): sudo bash install-wireguard-admin.sh LAPTOP_PUBLIC_KEY' >&2
  exit 1
fi
peer=$1
if [[ ! $peer =~ ^[A-Za-z0-9+/]{43}=$ ]] || [[ $(printf '%s' "$peer" | base64 --decode | wc -c) != 32 ]]; then
  echo 'Expected the approved laptop WireGuard public key.' >&2
  exit 1
fi
if ! ip -4 -o addr show | awk '{print $4}' | grep '^10\.60\.0\.10/' >/dev/null; then
  echo 'The approved node private IP is missing.' >&2
  exit 1
fi
# shellcheck disable=SC1091
source /etc/os-release
if [[ $ID != ubuntu || $VERSION_ID != 24.04 ]]; then
  echo 'Run on the approved Ubuntu 24.04 node.' >&2
  exit 1
fi

root=$(cd "$(dirname "$0")/wireguard-admin" && pwd)
exec 9>/run/shared-wireguard-admin-install.lock
flock 9
work=$(mktemp -d)
check_namespace=wg-admin-config-check-$$
cleanup() {
  ip netns delete "$check_namespace" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

if ! command -v wg >/dev/null || ! command -v wg-quick >/dev/null; then
  apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends wireguard-tools
fi
# nftables is owned by the existing K3s host bootstrap, including its metadata table.
nft list table inet shared_k3s_metadata >/dev/null
nft --check -f "$root/firewall.nft"
systemd-analyze verify "$root/shared-wireguard-admin-firewall.service" "$root/shared-wireguard-admin.service"

install -d -o root -g root -m 0700 /etc/wireguard
key=/etc/wireguard/wg-admin.key
config=/etc/wireguard/wg-admin.conf
if [[ ! -e $key ]]; then
  if [[ -e $config ]]; then
    echo 'Existing configuration has no corresponding protected server key. Reconcile through IAP.' >&2
    exit 1
  fi
  wg genkey >"$work/server.key"
  install -o root -g root -m 0600 "$work/server.key" "$key"
fi
chown root:root "$key"
chmod 0600 "$key"
server_public=$(wg pubkey <"$key")
if [[ $peer == "$server_public" ]]; then
  echo 'The laptop public key must differ from the server public key.' >&2
  exit 1
fi

{
  printf '[Interface]\nAddress = 10.250.254.1/30\nListenPort = 51820\nPrivateKey = '
  cat "$key"
  printf '\n[Peer]\nPublicKey = %s\nAllowedIPs = 10.250.254.2/32\n' "$peer"
} >"$work/wg-admin.conf"
# Parse the wg-quick file with its private output redirected to a protected file.
wg-quick strip "$work/wg-admin.conf" >"$work/wg-admin.stripped"
ip netns add "$check_namespace"
ip -n "$check_namespace" link add wg-admin type wireguard
if ! ip netns exec "$check_namespace" wg setconf wg-admin "$work/wg-admin.stripped" 2>"$work/wg-check.log"; then
  echo 'Kernel rejected the protected WireGuard configuration.' >&2
  exit 1
fi
[[ $(ip netns exec "$check_namespace" wg show wg-admin peers) == "$peer" ]]
ip netns delete "$check_namespace"

# A peer replacement stops the old interface before replacing its persistent file.
# Stop an unexpectedly modified interface as well, even if the file is unchanged.
if systemctl is-active --quiet shared-wireguard-admin.service; then
  if ! cmp -s "$work/wg-admin.conf" "$config" ||
     [[ $(wg show wg-admin peers) != "$peer" ]] ||
     [[ $(wg show wg-admin allowed-ips) != "$peer"$'\t'10.250.254.2/32 ]] ||
     [[ $(wg show wg-admin public-key) != "$server_public" ]] ||
     [[ $(wg show wg-admin listen-port) != 51820 ]]; then
    systemctl stop shared-wireguard-admin.service
  fi
fi
if ! systemctl is-active --quiet shared-wireguard-admin.service && ip link show wg-admin >/dev/null 2>&1; then
  echo 'An unmanaged wg-admin interface exists. Reconcile through IAP before continuing.' >&2
  exit 1
fi

install -o root -g root -m 0600 "$work/wg-admin.conf" "$config.new"
mv -f "$config.new" "$config"
install -o root -g root -m 0600 "$root/firewall.nft" /etc/wireguard/admin-firewall.nft.new
mv -f /etc/wireguard/admin-firewall.nft.new /etc/wireguard/admin-firewall.nft
for unit in shared-wireguard-admin-firewall.service shared-wireguard-admin.service; do
  install -o root -g root -m 0644 "$root/$unit" "/etc/systemd/system/$unit"
done
systemctl daemon-reload
# This transaction also repairs an active unit's missing or stale table.
nft -f /etc/wireguard/admin-firewall.nft
systemctl enable --now shared-wireguard-admin-firewall.service shared-wireguard-admin.service
nft list table inet shared_k3s_metadata >/dev/null
nft list table inet shared_wireguard_admin >/dev/null
[[ $(wg show wg-admin peers) == "$peer" ]]
[[ $(wg show wg-admin allowed-ips) == "$peer"$'\t'10.250.254.2/32 ]]
printf 'Server public key: %s\n' "$server_public"
