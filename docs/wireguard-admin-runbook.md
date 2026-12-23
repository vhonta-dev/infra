# WireGuard administrative access runbook

Shared change [establish-wireguard-admin-access](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/establish-wireguard-admin-access). One owner-approved laptop uses the existing Warsaw node and reserved IPv4 address. Review the [cost estimate](governance-cost-estimate.md#wireguard-administrative-access), current billing baseline and node capacity. Keep enrollment inventory, certificate fingerprints, private plans and verification evidence in the protected maintainer workspace.

## Preflight and staged firewall deployment

Confirm `shared-k3s` is Ready via a fresh individual OS Login MFA IAP SSH connection. Verify the reserved address, node's private IP, `argocd-server` ClusterIP and certificate SAN. Check the Mac's actual route table (`netstat -rn -f inet`) with its current network and other VPNs. The approved allocation is `10.250.254.0/30`, server `10.250.254.1`, laptop `10.250.254.2/32`. The laptop routes `10.60.0.10/32` and `10.250.254.1/32` through WireGuard. Record owner approval and enabled peer public key privately.

| Destination | TCP port | Service |
| --- | ---: | --- |
| `10.60.0.10` | 22 | OS Login SSH with MFA |
| `10.60.0.10` | 6443 | Kubernetes named diagnostic identity |
| `10.250.254.1` | 8443 | Argo CD TLS relay |

Review the isolated `google_compute_firewall.wireguard_admin` addition in the existing Terraform platform root. It targets `shared-k3s-node`, UDP 51820 from `0.0.0.0/0`, allowing the enrolled laptop to roam. Confirm format and credential-free validation as described in the [governance runbook](governance-runbook.md). Generate the private saved full plan and inspect its revision and cost review. Expect exactly one firewall creation with the reviewed source range, protocol, port and target. Resolve any other differences before proceeding.

Keep the public UDP rule closed until the installed host firewall, peer count, service bindings and negative isolation checks pass through IAP. Maintain an independent authenticated IAP recovery session. Use the existing protected platform plan/apply workflow for the exact reviewed revision and plan after host verification. Check the live firewall and the existing public application and IAP routes. From an external network, TCP 22, 6443 and 8443 must remain inaccessible at the reserved public address.

For rollback, stop the WireGuard interface and Argo relay over IAP immediately, then remove the UDP rule from Terraform and apply the reviewed removal plan through the same protected workflow. If restoring a node snapshot, close the public UDP rule before restoring and reconcile the persistent peer and host firewall against the owner's current inventory before reopening it. Preserve the existing IAP SSH and HTTP/HTTPS ingress rules.

## Install the guarded host endpoint

Transfer the reviewed `scripts/k3s/` directory to a private node directory using `gcloud compute scp --recurse --tunnel-through-iap`. In the authenticated session, run the disposable firewall check and installer with the laptop's approved public key. The installer uses the signed Ubuntu WireGuard package and the existing nftables installation. It verifies the separately owned metadata table, replaces only the VPN table atomically and starts the tunnel only after the firewall dependency succeeds.

```sh
sudo bash scripts/k3s/check-wireguard-admin.sh
sudo bash scripts/k3s/install-wireguard-admin.sh "$LAPTOP_PUBLIC_KEY"
sudo systemctl is-enabled shared-wireguard-admin-firewall.service shared-wireguard-admin.service
sudo systemctl is-active shared-wireguard-admin-firewall.service shared-wireguard-admin.service
sudo nft list table inet shared_wireguard_admin
sudo nft list table inet shared_k3s_metadata
sudo wg show wg-admin public-key
sudo wg show wg-admin peers
sudo wg show wg-admin allowed-ips
sudo wg show wg-admin listen-port
sudo stat -c '%U:%G %a %n' /etc/wireguard /etc/wireguard/wg-admin.key /etc/wireguard/wg-admin.conf
```

The public key printed by the installer is the server key to pin on the owner laptop. There must be exactly one peer, whose only accepted source is `10.250.254.2/32`. The directory must be root-owned mode `0700`, key and configuration root-owned mode `0600`. Only exchange public keys through the authenticated channel. Never print the private key or use `wg showconf` or `wg show all dump` in captured output. The installer preserves the server key on reapplication, replaces the peer configuration persistently and stops the running tunnel before changing peer keys.

For host rollback, first disable the public UDP rule as described above, or stop the interface immediately through the live IAP session if access must be revoked before the plan can be reviewed. Stop and disable the VPN services, verify `wg-admin` is absent, then remove only its separately owned table. Retain the protected files for a deliberate recovery or retire the keys as part of revocation.

```sh
sudo systemctl disable --now shared-wireguard-admin.service shared-wireguard-admin-firewall.service
ip link show wg-admin # must report no such device
sudo nft delete table inet shared_wireguard_admin
sudo nft list table inet shared_k3s_metadata
```

## Install and reconcile the private Argo relay

With the UDP rule still closed, run `sudo bash scripts/k3s/install-wireguard-argo-relay.sh` from the reviewed checkout. The installer checks the live `argocd-server` ClusterIP and TLS hostname through the local K3s API and host network. The dedicated systemd socket is bound to the WireGuard interface and `10.250.254.1:8443`. A readiness unit rechecks the approved upstream at boot. The unprivileged socket-activated proxy preserves TLS to the fixed service address on port 443.

```sh
sudo k3s kubectl -n argocd get service argocd-server -o wide
sudo systemctl is-active shared-wireguard-argo-ready.service shared-wireguard-argo.socket
sudo ss -lntp 'sport = :8443'
```

Obtain the live certificate over the authenticated IAP session from the verified ClusterIP, check its SAN and SHA-256 fingerprint, and transfer only the public certificate to the protected laptop directory. Use the private hostname `argocd-server.argocd` and map it locally to `10.250.254.1` in `/etc/hosts`. Verify the certificate independently before trusting it for the hostname in the laptop's browser trust store and Argo CLI. For a replaced Service or renewed TLS certificate, stop the socket through IAP, rerun the installer, verify its new upstream and fingerprint, and renew the laptop trust if the certificate changed. The service remains ClusterIP with its existing network policy. Recover using the original [GitOps delivery runbook](gitops-delivery-runbook.md) IAP and loopback port-forward instructions if the relay is unavailable.

## Activate the approved laptop

Install the trusted WireGuard tools on macOS, for example `brew install wireguard-tools`. In the protected laptop directory, generate the device key if it has no existing enrollment and derive the public key. Exchange the public key only through the authenticated IAP session.

```sh
umask 077
mkdir -p "$HOME/.config/wireguard-admin"
chmod 0700 "$HOME/.config/wireguard-admin"
cd "$HOME/.config/wireguard-admin"
test -e laptop.key || wg genkey > laptop.key
chmod 0600 laptop.key
wg pubkey < laptop.key > laptop.pub
```

After the reviewed UDP plan is applied, create `wg-admin.conf` in that directory with mode `0600`. The owner fills the private key directly from `laptop.key` locally and pins the independently obtained server public key and verified reserved external address.

```ini
[Interface]
PrivateKey = LAPTOP_PRIVATE_KEY
Address = 10.250.254.2/32

[Peer]
PublicKey = VERIFIED_SERVER_PUBLIC_KEY
Endpoint = VERIFIED_RESERVED_ADDRESS:51820
AllowedIPs = 10.60.0.10/32, 10.250.254.1/32
PersistentKeepalive = 25
```

Capture `netstat -rn -f inet`, `scutil --dns` and the normal default route before activation. Run `sudo wg-quick up "$HOME/.config/wireguard-admin/wg-admin.conf"` with the trusted Homebrew tools in the administrator's PATH. Verify `sudo wg show`, the two host routes, unchanged default route and normal DNS resolution. Use `gcloud compute ssh shared-k3s --internal-ip --zone=europe-central2-b --project="$GCP_PROJECT_ID"` and approve individual OS Login MFA. Use the verified Kubernetes credential and connect to `https://argocd-server.argocd:8443` with normal TLS validation. Verify Argo CLI login with the pinned certificate, app status and authorized logs, and reject anonymous operations. Verify the same behavior on a second available network. Confirm the IAP path independently.

## Isolation, recovery and ongoing operation

Keep a live IAP session during isolation exercises. Use disposable additional client `/32` routes and harmless TCP probes to a verified private database address, known pod and service addresses, metadata `169.254.169.254`, unauthorized host ports and a public test destination. Verify denial and increasing counters in `sudo nft list table inet shared_wireguard_admin`, then restore the exact two host routes. Test an unenrolled disposable key and an out-of-allocation source on the enrolled tunnel. Remove all temporary keys and routes after the tests. Use the existing [cluster smoke test](shared-cluster-runbook.md) to verify workload isolation; include a harmless connection attempt to the private Argo relay from an ordinary synthetic workload. Recheck application ingress, K3s readiness and the latest data-service backup/export and ExternalSecret readiness without dumping credential values.

To replace a lost key, close the public UDP rule or stop the WireGuard service over IAP, generate a fresh laptop key, obtain owner approval and rerun the installer with the approved new public key. Update the protected inventory and confirm exactly one peer is configured both before and after restarting the service. Test that the old key remains denied; retire the key and restore the approved laptop profile. Remove the named Kubernetes authorization as described below, rotate impacted Argo credentials and exercise short certificate expiration. Confirm IAP recovery while the tunnel is stopped. For server key compromise, stop the VPN and relay, retire the protected server key and prior configuration, run the installer with the approved peer and pin the new server public key on the laptop through IAP.

Reapply the installer and confirm the server public key, peer, firewall, service state and existing K3s/metadata ownership remain correct. During the approved maintenance window reboot the existing VM, verify IAP, VPN, SSH, Kubernetes, Argo and application readiness, and record elapsed downtime. Close the UDP rule before restoring any snapshot, because an old snapshot may contain a revoked peer. Reconcile with the current private inventory and repeat host verification before reopening the rule. Measure node capacity, private handshake and transfer counters and actual billing or forecast against the approved allowance. Clean up all temporary keys, routes, test resources and private saved plans after verification. Record the private evidence and implementation PR reference in the shared change.

## Kubernetes diagnostic identity

The reviewed platform root declares two explicit diagnostic roles with bindings to `vitalii-honta-diagnostics`. The health role covers nodes, namespaces and node metrics. Workload role bindings cover `kube-system`, `argocd`, `external-secrets`, `uchiva`, `uchiva-operations` and `gitops-smoke`. Reconcile the reviewed GitOps revision through Argo CD. For authorization verification, run the following from the MFA-authenticated IAP session, checking each result.

```sh
identity=vitalii-honta-diagnostics
sudo k3s kubectl auth can-i get nodes --as="$identity"
sudo k3s kubectl auth can-i list namespaces --as="$identity"
sudo k3s kubectl auth can-i list nodes.metrics.k8s.io --as="$identity"
sudo k3s kubectl auth can-i get /readyz --as="$identity"
for ns in kube-system argocd external-secrets uchiva uchiva-operations gitops-smoke; do
  for resource in pods services deployments.apps events pods.metrics.k8s.io; do
    sudo k3s kubectl auth can-i list "$resource" -n "$ns" --as="$identity"
  done
  sudo k3s kubectl auth can-i get pods --subresource=log -n "$ns" --as="$identity"
  sudo k3s kubectl auth can-i get secrets -n "$ns" --as="$identity"
  sudo k3s kubectl auth can-i create pods --subresource=exec -n "$ns" --as="$identity"
  sudo k3s kubectl auth can-i create pods --subresource=portforward -n "$ns" --as="$identity"
  sudo k3s kubectl auth can-i create serviceaccounts --subresource=token -n "$ns" --as="$identity"
  sudo k3s kubectl auth can-i patch deployments.apps -n "$ns" --as="$identity"
done
sudo k3s kubectl auth can-i list pods -n default --as="$identity"
sudo k3s kubectl auth can-i get nodes --subresource=proxy --as="$identity"
sudo k3s kubectl auth can-i create certificatesigningrequests --as="$identity"
sudo k3s kubectl auth can-i impersonate users --as="$identity"
sudo k3s kubectl auth can-i create clusterrolebindings --as="$identity"
```

Expect `yes` for health, approved workload reads, metrics and logs, and `no` for the privileged operations and unenrolled namespace. Verify actual live diagnostics using the issued certificate below.

### Issue and renew a short-lived client certificate

Generate a new key and CSR locally on the approved laptop in a private directory. Keep the key on the laptop. For each issuance choose a fresh DNS-compatible CSR name and request 23 hours (82,800 seconds), allowing margin for clock skew while requiring a maximum actual certificate lifetime of 24 hours.

```sh
umask 077
mkdir -p "$HOME/.config/wireguard-admin"
cd "$HOME/.config/wireguard-admin"
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
  -subj '/CN=vitalii-honta-diagnostics' -keyout diagnostics.key -out diagnostics.csr
```

Transfer only `diagnostics.csr` via authenticated IAP. Inspect and verify its signature and exact subject (`CN=vitalii-honta-diagnostics`, with no organization or additional identity) and requested extensions. Create a `certificates.k8s.io/v1` CertificateSigningRequest as the authenticated maintainer, using the base64-encoded CSR as `spec.request`, `signerName: kubernetes.io/kube-apiserver-client`, `expirationSeconds: 82800`, and `usages: [client auth]`. Review the created object and approve that exact CSR with `sudo k3s kubectl certificate approve "$CSR_NAME"`. Wait for the issued certificate and obtain it with `sudo k3s kubectl get csr "$CSR_NAME" -o jsonpath='{.status.certificate}' | base64 -d`. Also obtain the public API server CA from `/var/lib/rancher/k3s/server/tls/server-ca.crt` using the authenticated IAP session. Transfer only the issued client certificate and public server CA to the laptop.

Verify the certificate subject, key match, validity and the time difference between `notBefore` and `notAfter` (at most 24 hours). Discard credentials that fail these checks. Check API TLS using the public CA and node private IP SAN. Then create a separate kubeconfig (mode `0600`) with the named client credential.

```sh
kubectl --kubeconfig diagnostics.kubeconfig config set-cluster shared-k3s \
  --server=https://10.60.0.10:6443 --certificate-authority=server-ca.pem --embed-certs=true
kubectl --kubeconfig diagnostics.kubeconfig config set-credentials vitalii-honta-diagnostics \
  --client-key=diagnostics.key --client-certificate=diagnostics.crt --embed-certs=true
kubectl --kubeconfig diagnostics.kubeconfig config set-context wireguard-diagnostics \
  --cluster=shared-k3s --user=vitalii-honta-diagnostics --namespace=uchiva
kubectl --kubeconfig diagnostics.kubeconfig config use-context wireguard-diagnostics
chmod 0600 diagnostics.kubeconfig
kubectl --kubeconfig diagnostics.kubeconfig auth whoami
kubectl --kubeconfig diagnostics.kubeconfig get nodes
kubectl --kubeconfig diagnostics.kubeconfig get pods -n uchiva
```

Delete the previous local credential when renewing. For revocation, remove the named ClusterRoleBinding and all six named RoleBindings from the reviewed GitOps configuration, then reconcile and confirm denial. If access must be revoked immediately, suspend platform-root automatic reconciliation via the authenticated recovery path and delete only these bindings, then reconcile the removal commit before resuming automation. A certificate may remain cryptographically valid until expiration. Remove the associated peer persistently and rotate affected service credentials as necessary. The root K3s kubeconfig and cluster signing keys stay on the node.
