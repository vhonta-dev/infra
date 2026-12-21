#!/usr/bin/env bash
# Runs as root through Compute Engine startup or an IAP maintenance session.
set -euo pipefail
umask 077

version='v1.35.12+k3s1'
checksum='441bc6a6df0a6a6dae20a7519ac574b4c460676c5e910bdfe4e4218c74e33d24'
pod_cidr='10.42.0.0/16'

if [[ $(id -u) != 0 || $(uname -m) != x86_64 ]]; then
  echo 'Run on the approved x86_64 Linux node as root.' >&2
  exit 1
fi

exec 9>/run/shared-k3s-bootstrap.lock
flock 9
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
changed=false

# Install only when the on-disk executable differs from the reviewed digest.
if ! printf '%s  %s\n' "$checksum" /usr/local/bin/k3s | sha256sum --check --status; then
  curl --fail --silent --show-error --location --retry 4 \
    "https://github.com/k3s-io/k3s/releases/download/${version}/k3s" \
    --output "$work/k3s"
  printf '%s  %s\n' "$checksum" "$work/k3s" | sha256sum --check --status
  install -m 0755 "$work/k3s" /usr/local/bin/k3s.new
  mv /usr/local/bin/k3s.new /usr/local/bin/k3s
  changed=true
fi

# Use the credential provider and SHA-512 pinned by Kubernetes v1.35.12's
# GCE installation scripts. Kubelet invokes it only for enrolled repositories.
provider_version='v0.0.2-gke.4'
provider_checksum='156058e5b3994cba91c23831774033e0d505d6d8b80f43541ef6af91b320fd9dfaabe42ec8a8887b51d87104c2b57e1eb895649d681575ffc80dd9aee8e563db'
install -d -m 0755 /usr/local/libexec/kubelet-credential-providers
provider=/usr/local/libexec/kubelet-credential-providers/auth-provider-gcp
if ! printf '%s  %s\n' "$provider_checksum" "$provider" | sha512sum --check --status; then
  curl --fail --silent --show-error --location --retry 4 \
    "https://storage.googleapis.com/gke-release/auth-provider-gcp/${provider_version}/linux_amd64/auth-provider-gcp" \
    --output "$work/auth-provider-gcp"
  printf '%s  %s\n' "$provider_checksum" "$work/auth-provider-gcp" | sha512sum --check --status
  install -m 0755 "$work/auth-provider-gcp" "$provider.new"
  mv "$provider.new" "$provider"
  changed=true
fi

# ACME account and certificate files live on the separately protected boot
# disk. Only the single Traefik pod's non-root UID can access this directory.
install -d -o 65532 -g 65532 -m 0700 /var/lib/rancher/k3s/traefik-acme
for acme_file in acme.json acme-staging.json; do
  if [[ ! -e /var/lib/rancher/k3s/traefik-acme/$acme_file ]]; then
    install -o 65532 -g 65532 -m 0600 /dev/null "/var/lib/rancher/k3s/traefik-acme/$acme_file"
  fi
done

install -d -m 0700 /etc/rancher/k3s
cat >"$work/config.yaml" <<'YAML'
cluster-cidr: 10.42.0.0/16
service-cidr: 10.43.0.0/16
cluster-dns: 10.43.0.10
resolv-conf: /etc/rancher/k3s/resolv.conf
secrets-encryption: true
write-kubeconfig-mode: "0600"
disable:
  - local-storage
kubelet-arg:
  - "system-reserved=cpu=200m,memory=512Mi"
  - "kube-reserved=cpu=200m,memory=512Mi"
  - "image-credential-provider-config=/etc/rancher/k3s/credential-provider.json"
  - "image-credential-provider-bin-dir=/usr/local/libexec/kubelet-credential-providers"
YAML

replace_if_changed() {
  if ! cmp -s "$1" "$2"; then
    install -m "$3" "$1" "$2"
    changed=true
  fi
}
replace_if_changed "$work/config.yaml" /etc/rancher/k3s/config.yaml 0600

# Read the private project and the reviewed repository names from VM metadata.
# Neither is a long-lived credential; the plugin retrieves a fresh metadata token.
python3 - "$work/credential-provider.json" <<'PYTHON'
import json, sys, urllib.request

def metadata(path):
    request = urllib.request.Request("http://169.254.169.254/computeMetadata/v1/" + path, headers={"Metadata-Flavor": "Google"})
    with urllib.request.urlopen(request, timeout=5) as response:
        return response.read().decode()

project = metadata("project/project-id")
repositories = json.loads(metadata("instance/attributes/k3s-registry-repositories"))
config = {
    "apiVersion": "kubelet.config.k8s.io/v1",
    "kind": "CredentialProviderConfig",
    "providers": [{
        "name": "auth-provider-gcp", "apiVersion": "credentialprovider.kubelet.k8s.io/v1",
        "matchImages": [f"europe-central2-docker.pkg.dev/{project}/{repository}" for repository in repositories],
        "args": ["get-credentials", "--v=0"], "defaultCacheDuration": "1m",
    }],
}
with open(sys.argv[1], "w") as stream:
    json.dump(config, stream, indent=2)
PYTHON
replace_if_changed "$work/credential-provider.json" /etc/rancher/k3s/credential-provider.json 0600

# The VM resolver may forward to the metadata IP. Give CoreDNS explicit
# upstreams so the pod metadata restriction does not break public DNS.
cat >"$work/resolv.conf" <<'CONF'
nameserver 8.8.8.8
nameserver 8.8.4.4
CONF
replace_if_changed "$work/resolv.conf" /etc/rancher/k3s/resolv.conf 0644

# Deny link-local VM metadata for all pod traffic before destination NAT.
# This dedicated table never flushes the K3s/host firewall rules.
if ! command -v nft >/dev/null; then
  apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nftables
fi
cat >"$work/metadata-firewall.nft" <<EOF
table inet shared_k3s_metadata {
  chain deny_pod_metadata {
    type filter hook prerouting priority -150; policy accept;
    ip saddr $pod_cidr ip daddr 169.254.169.254 drop
    iifname { "cni0", "flannel.1" } ip daddr 169.254.169.254 drop
    iifname { "cni0", "flannel.1" } ip6 daddr fd20:ce::254 drop
  }
  chain restrict_pod_to_host {
    type filter hook input priority -150; policy accept;
    ip saddr $pod_cidr ct state established,related accept
    # K3s system components use the authenticated API and kubelet endpoints.
    ip saddr $pod_cidr tcp dport { 6443, 10250 } accept
    ip saddr $pod_cidr drop
  }
}
EOF
replace_if_changed "$work/metadata-firewall.nft" /etc/rancher/k3s/metadata-firewall.nft 0600
cat >"$work/k3s-metadata-firewall.service" <<'UNIT'
[Unit]
Description=Block Kubernetes pod access to VM metadata
After=nftables.service
Before=k3s.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/rancher/k3s/metadata-firewall.nft

[Install]
WantedBy=multi-user.target
UNIT
replace_if_changed "$work/k3s-metadata-firewall.service" /etc/systemd/system/k3s-metadata-firewall.service 0644

cat >"$work/k3s.service" <<'UNIT'
[Unit]
Description=K3s Kubernetes server
After=network-online.target k3s-metadata-firewall.service
Wants=network-online.target
Requires=k3s-metadata-firewall.service

[Service]
Type=notify
ExecStart=/usr/local/bin/k3s server
KillMode=process
Delegate=yes
Restart=always
RestartSec=5s
LimitNOFILE=1048576
TasksMax=infinity

[Install]
WantedBy=multi-user.target
UNIT
replace_if_changed "$work/k3s.service" /etc/systemd/system/k3s.service 0644

systemctl daemon-reload
systemctl enable k3s-metadata-firewall.service k3s.service >/dev/null
if [[ $changed == true ]] && systemctl is-active --quiet k3s-metadata-firewall.service && nft list table inet shared_k3s_metadata >/dev/null 2>&1; then
  # Apply a single atomic nft transaction, preserving protection during updates.
  { printf 'delete table inet shared_k3s_metadata\n'; cat /etc/rancher/k3s/metadata-firewall.nft; } >"$work/reload.nft"
  nft -f "$work/reload.nft"
fi
systemctl start k3s-metadata-firewall.service
if ! nft list table inet shared_k3s_metadata >/dev/null 2>&1; then
  nft -f /etc/rancher/k3s/metadata-firewall.nft
fi
if [[ $changed == true ]]; then
  systemctl restart k3s.service
else
  systemctl start k3s.service
fi

# The signed Google apt repository supplies the monitoring agent. The official
# installer is used only for the initial repository registration and install.
if ! dpkg-query -W -f='${Status}' google-cloud-ops-agent 2>/dev/null | grep -q 'install ok installed'; then
  curl --fail --silent --show-error --location --retry 4 \
    https://dl.google.com/cloudagents/add-google-cloud-ops-agent-repo.sh \
    --output "$work/install-ops-agent.sh"
  bash "$work/install-ops-agent.sh" --also-install
fi

cat >"$work/ops-agent.yaml" <<'YAML'
logging:
  receivers:
    authentication:
      type: files
      include_paths:
        - /var/log/auth.log
  service:
    pipelines:
      default_pipeline:
        receivers: [authentication]
metrics:
  receivers:
    hostmetrics:
      type: hostmetrics
      collection_interval: 60s
  service:
    pipelines:
      default_pipeline:
        receivers: [hostmetrics]
YAML
if ! cmp -s "$work/ops-agent.yaml" /etc/google-cloud-ops-agent/config.yaml; then
  install -m 0644 "$work/ops-agent.yaml" /etc/google-cloud-ops-agent/config.yaml
  systemctl restart google-cloud-ops-agent
fi
systemctl enable --now google-cloud-ops-agent >/dev/null

# The script comes from reviewed VM metadata, with no credential material.
curl --fail --silent --show-error --retry 4 -H 'Metadata-Flavor: Google' \
  http://169.254.169.254/computeMetadata/v1/instance/attributes/k3s-health-script \
  -o "$work/health.py"
install -m 0700 "$work/health.py" /usr/local/bin/k3s-health.py
cat > /etc/systemd/system/k3s-health.service <<'UNIT'
[Unit]
Description=Publish aggregate shared K3s health
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 /usr/local/bin/k3s-health.py
TimeoutStartSec=45
UNIT
cat > /etc/systemd/system/k3s-health.timer <<'UNIT'
[Unit]
Description=Measure shared K3s health every minute

[Timer]
OnBootSec=60s
OnUnitActiveSec=60s
AccuracySec=5s

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now k3s-health.timer >/dev/null

/usr/local/bin/k3s kubectl wait --for=condition=Ready node --all --timeout=300s

# The local ACME disk belongs to this single-node pilot. The Linux hostname
# may be fully qualified on Compute Engine, so bind the PV to a stable label.
mapfile -t nodes < <(/usr/local/bin/k3s kubectl get nodes -o name)
if [[ ${#nodes[@]} != 1 ]]; then
  echo 'Expected exactly one K3s node for the local ACME volume.' >&2
  exit 1
fi
/usr/local/bin/k3s kubectl label "${nodes[0]}" platform.vhonta.dev/acme-storage=true --overwrite
