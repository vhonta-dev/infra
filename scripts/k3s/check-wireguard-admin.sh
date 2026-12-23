#!/usr/bin/env bash
# Exercise the exact firewall in disposable Linux network namespaces. No live
# host firewall, WireGuard interface, or Kubernetes objects are changed.
set -euo pipefail
umask 077
if [[ $(id -u) != 0 ]]; then
  echo 'Run as root on the approved Linux node.' >&2
  exit 1
fi
root=$(cd "$(dirname "$0")/wireguard-admin" && pwd)
work=$(mktemp -d)
server=wg-check-server-$$
client=wg-check-client-$$
other=wg-check-other-$$
guard=wg-check-guard-$$.service
tunnel=wg-check-tunnel-$$.service

cleanup() {
  systemctl stop "$tunnel" "$guard" 2>/dev/null || true
  systemctl reset-failed "$tunnel" "$guard" 2>/dev/null || true
  rm -f "/run/systemd/system/$tunnel" "/run/systemd/system/$guard"
  systemctl daemon-reload
  for namespace in "$server" "$client" "$other"; do
    ip netns pids "$namespace" 2>/dev/null | xargs -r kill 2>/dev/null || true
    ip netns delete "$namespace" 2>/dev/null || true
  done
  rm -rf "$work"
}
trap cleanup EXIT

for namespace in "$server" "$client" "$other"; do
  ip netns add "$namespace"
  ip -n "$namespace" link set lo up
done
ip -n "$server" link add wg-admin type veth peer name client-wg netns "$client"
ip -n "$server" link add outside type veth peer name other-wg netns "$other"
ip -n "$server" addr add 10.250.254.1/30 dev wg-admin
ip -n "$server" addr add 10.60.0.10/32 dev lo
ip -n "$server" addr add 169.254.169.254/32 dev lo
ip -n "$server" addr add 192.0.2.1/24 dev outside
ip -n "$server" -6 addr add fd00:250::1/64 dev wg-admin nodad
ip -n "$client" addr add 10.250.254.2/30 dev client-wg
ip -n "$client" addr add 10.250.254.9/32 dev client-wg
ip -n "$client" -6 addr add fd00:250::2/64 dev client-wg nodad
ip -n "$other" addr add 192.0.2.2/24 dev other-wg
ip -n "$server" link set wg-admin up
ip -n "$server" link set outside up
ip -n "$client" link set client-wg up
ip -n "$other" link set other-wg up
ip -n "$server" route add 10.250.254.9/32 dev wg-admin
ip -n "$client" route add default via 10.250.254.1
ip -n "$other" route add default via 192.0.2.1
ip netns exec "$server" sysctl -q -w net.ipv4.ip_forward=1

cat >"$work/listen.py" <<'PY'
import selectors
import socket
import sys

selector = selectors.DefaultSelector()
for port in map(int, sys.argv[1:]):
    listener = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
    listener.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
    listener.bind(("::", port))
    listener.listen()
    selector.register(listener, selectors.EVENT_READ)
while True:
    for key, _ in selector.select():
        connection, _ = key.fileobj.accept()
        connection.close()
PY
ip netns exec "$server" python3 "$work/listen.py" 22 6443 8443 80 &
ip netns exec "$other" python3 "$work/listen.py" 8080 &
ip netns exec "$client" python3 "$work/listen.py" 8080 &
sleep 1

probe() {
  local namespace=$1 source=$2 destination=$3 port=$4 expectation=$5
  ip netns exec "$namespace" python3 - "$source" "$destination" "$port" "$expectation" <<'PY'
import socket
import sys

source, destination, port, expectation = sys.argv[1:]
try:
    with socket.create_connection((destination, int(port)), timeout=1, source_address=(source, 0)):
        connected = True
except OSError:
    connected = False
if connected != (expectation == "allow"):
    sys.exit(f"Unexpected result: {source} -> {destination}:{port} ({expectation})")
print(f"{expectation}: {source} -> {destination}:{port}")
PY
}

# Prove the otherwise-forbidden destinations have reachable listeners.
probe "$client" 10.250.254.2 10.60.0.10 80 allow
probe "$client" 10.250.254.9 10.60.0.10 22 allow
probe "$client" 10.250.254.2 169.254.169.254 80 allow
probe "$client" 10.250.254.2 192.0.2.2 8080 allow
probe "$other" 192.0.2.2 10.250.254.2 8080 allow
probe "$other" 192.0.2.2 10.250.254.1 8443 allow
probe "$client" fd00:250::2 fd00:250::1 8443 allow

# Reload twice to prove atomic replacement is idempotent and preserves an unrelated table.
ip netns exec "$server" nft add table inet wg_check_unrelated
ip netns exec "$server" nft --check -f "$root/firewall.nft"
ip netns exec "$server" nft -f "$root/firewall.nft"
ip netns exec "$server" nft -f "$root/firewall.nft"
ip netns exec "$server" nft list table inet wg_check_unrelated >/dev/null
probe "$client" 10.250.254.2 10.60.0.10 22 allow
probe "$client" 10.250.254.2 10.60.0.10 6443 allow
probe "$client" 10.250.254.2 10.250.254.1 8443 allow
probe "$client" 10.250.254.9 10.60.0.10 22 deny
probe "$client" 10.250.254.2 10.60.0.10 80 deny
probe "$client" 10.250.254.2 169.254.169.254 80 deny
probe "$client" 10.250.254.2 192.0.2.2 8080 deny
probe "$other" 192.0.2.2 10.250.254.2 8080 deny
probe "$other" 192.0.2.2 10.250.254.1 8443 deny
probe "$client" fd00:250::2 fd00:250::1 8443 deny

# Exercise the actual service dependency using an invalid firewall in the
# disposable namespace and a harmless marker in place of wg-quick.
printf 'this is not valid nft syntax\n' >"$work/invalid.nft"
sed -e "s|shared-wireguard-admin.service|$tunnel|g" \
  -e "s|/usr/sbin/nft -f /etc/wireguard/admin-firewall.nft|/usr/sbin/ip netns exec $server /usr/sbin/nft -f $work/invalid.nft|" \
  "$root/shared-wireguard-admin-firewall.service" >"/run/systemd/system/$guard"
sed -e "s|shared-wireguard-admin-firewall.service|$guard|g" \
  -e '/^ExecStartPre=/d' \
  -e "s|^ExecStart=.*|ExecStart=/usr/bin/touch $work/started|" \
  -e 's|^ExecStop=.*|ExecStop=/usr/bin/true|' \
  "$root/shared-wireguard-admin.service" >"/run/systemd/system/$tunnel"
systemctl daemon-reload
if systemctl start "$tunnel" || [[ -e $work/started ]]; then
  echo 'Tunnel started despite a failed firewall dependency.' >&2
  exit 1
fi
[[ $(systemctl show -p Result --value "$guard") == exit-code ]]
ip netns exec "$server" nft list table inet wg_check_unrelated >/dev/null
probe "$client" 10.250.254.2 10.60.0.10 22 allow
probe "$client" 10.250.254.9 10.60.0.10 22 deny
echo 'Atomic replacement, scoped endpoints, forwarding denial and fail-closed ordering passed.'
