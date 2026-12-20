# Shared K3s cluster runbook

Approved proposal [establish-shared-cluster](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/establish-shared-cluster). The pilot has one permanently running Shielded Ubuntu 24.04 LTS VM in Warsaw, a dedicated custom network, one public ingress IP and seven days of recovery snapshots. Review the [regional estimate](governance-cost-estimate.md) and complete governance verification before provisioning the cluster.

## Review and deploy

1. Link the shared proposal to the infrastructure PR. Run both credential-free Terraform checks and render the platform manifests using `kubectl kustomize gitops/platform`. Review the pinned Ubuntu image and the K3s release digest in `scripts/k3s/bootstrap.sh` against the [release assets](https://github.com/k3s-io/k3s/releases/tag/v1.35.12%2Bk3s1).
2. With the merged, approved revision, use the maintainer's authenticated bootstrap path from the [governance runbook](governance-runbook.md). Enable the newly required APIs first through a reviewed targeted plan for `google_project_service.governance`, so API reads and the Logging import can succeed. Use a fresh saved full bootstrap plan after the APIs are enabled. Verify the actual `_Default` log bucket location before import (`gcloud logging buckets list --location=global --project="$GCP_PROJECT_ID"`). Set `logging_default_bucket_location` in ignored bootstrap variables if it differs. The full bootstrap plan grants the deployment identities their cluster roles, creates the node's minimal identity, creates the named operator email channel and metric descriptors, and adopts the existing default log bucket with 30-day retention. Check that the existing governance resources are preserved. Verify that the notification channel is addressed to the approved primary maintainer.
3. Before the full platform plan, confirm Warsaw zone availability and quota. The reviewed choice is `europe-central2-b` and the allocation needs two vCPUs, one VM, 30 GiB of balanced persistent disk and one static external IPv4 address. Confirm capacity for the recovery disk too. If the zone or quota is unavailable, update and review the plan before applying.

   ```sh
   gcloud compute zones list --filter='region:europe-central2' --project="$GCP_PROJECT_ID"
   gcloud compute machine-types describe e2-medium --zone=europe-central2-b --project="$GCP_PROJECT_ID"
   gcloud compute regions describe europe-central2 --project="$GCP_PROJECT_ID" --format='json(quotas)'
   gcloud compute networks list --project="$GCP_PROJECT_ID"
   gcloud compute networks subnets list --project="$GCP_PROJECT_ID"
   ```

   The initial address allocation is `10.60.0.0/24` for the node subnet, `10.60.0.10` for the IAP target, `10.42.0.0/16` for pods and `10.43.0.0/16` for ClusterIP services. Reserve `10.61.0.0/16` for a later private service allocation. Verify these ranges are disjoint from any intended connected networks before creating the VPC.
4. Dispatch the protected Platform deployment workflow on the merged revision. Inspect the private saved plan and cost estimate before approving the exact apply. The plan must contain a single `e2-medium` VM, one 30 GiB `pd-balanced` disk, one reserved address, a custom VPC and subnet, two ingress firewall rules, the snapshot schedule and the monitoring alerts. There is no managed load balancer, Cloud NAT gateway or autoscaling. Verify the post-apply no-change check succeeds.

## Administer the node

Keep output from all authenticated commands in the trusted maintainer terminal. Use individual OS Login with two-factor authentication and an identity-aware SSH tunnel. The VPC ingress rules permit TCP 80/443 from the internet and TCP 22 only from the IAP forwarder range. The IAP role condition also restricts access to the node's private address and SSH port. A dedicated service account has only log and metric write privileges.

```sh
gcloud compute ssh shared-k3s --zone=europe-central2-b --project="$GCP_PROJECT_ID" --tunnel-through-iap
sudo systemctl status k3s k3s-metadata-firewall google-cloud-ops-agent k3s-health.timer
sudo k3s kubectl get nodes -o wide
sudo k3s kubectl get pods --all-namespaces
sudo k3s secrets-encrypt status
sudo nft list table inet shared_k3s_metadata
```

The startup script verifies the reviewed binary SHA-256 before installation and saves the non-secret cluster configuration under `/etc/rancher/k3s/`. The private SQLite datastore, credentials, signing files and encryption keys live under `/var/lib/rancher/k3s/server` and are generated locally. The administrator kubeconfig is readable by root only. Kubernetes commands use `sudo k3s kubectl` over IAP.

To apply baseline policies, transfer `scripts/` and `gitops/` from the exact approved Git revision to a private directory on the node using `gcloud compute scp --recurse --tunnel-through-iap`. Run `sudo bash scripts/k3s/apply-platform.sh` from that checkout. To verify idempotence, run `sudo bash scripts/k3s/bootstrap.sh` twice from the same revision and verify the node remains Ready, the encryption status stays enabled, and system deployments are healthy. A changed binary or reviewed config restarts K3s. The same script repairs the installed configuration after restarting or replacing the VM.

From a machine outside Google Cloud, obtain the ingress address using the authenticated `gcloud compute addresses describe shared-platform-ingress --region=europe-central2` command. Use TCP probes for 22 and 6443, which must fail, and test HTTP ingress against the synthetic service below. Record the approved zone, running status, machine type, disk type and size, network, OS Login flags, and actual VM and forwarding-rule counts privately. Verify the address is associated with this VM and compare the IAP connection with the failed public SSH probe.

## Tenant and workload verification

`gitops/platform/` is the desired configuration. The reusable tenant base gives each namespace restricted Pod Security admission, bounded container defaults and quotas, a default-deny network policy, same-namespace and CoreDNS connectivity, and a permitted Traefik HTTP route to labeled pods on TCP 8080. CoreDNS uses explicit public DNS upstreams during the pilot because the VM's default resolver can forward to the blocked metadata IP. Review private DNS forwarding when introducing private data services. Tenants have no default service account token. The namespaced deployer role grants only workload operations and uses a separately controlled group. Admission prevents tenant NodePort, LoadBalancer and external-IP services. Ordinary tenant workloads have no metadata, cross-namespace, or general external egress. Add future approved private-service/API destinations explicitly in each tenant's overlay. Host-level metadata protection is enforced independently with a persistent nftables prerouting rule. Privileged system namespaces are managed by infrastructure maintainers.

From the reviewed checkout on the node:

```sh
sudo bash scripts/k3s/smoke-test.sh prepare
sudo bash scripts/k3s/smoke-test.sh check
```

The smoke test creates two labeled synthetic namespaces, tests internal DNS and service connectivity, ingress via Traefik, namespace access, metadata denial even when explicitly permitted by a synthetic network rule, RBAC, Pod Security and quota enforcement. From an external machine, run `curl --fail -H 'Host: cluster-smoke.invalid' "http://$INGRESS_IP/"` and expect `healthy`. No DNS change is required. Leave the synthetic service idle, then repeat the readiness and HTTP checks. Reboot the node in an approved maintenance window, wait for K3s and IAP to return, then rerun the `check` script and the external HTTP request. Record the elapsed downtime, `kubectl top` node/pod usage and allocatable resources, and whether the quotas preserved spare capacity.

When tests finish use `sudo bash scripts/k3s/smoke-test.sh cleanup` to remove both labeled namespaces, their workloads and temporary ingress. Record verification in a private local log. The future GitOps change will install Argo CD with the `gitops/platform/` root as its approved source. Before enabling automatic reconciliation, stop manual policy applies, compare the rendered manifests and Argo CD's initial diff privately, and sync only the intended resources. Subsequent application resources enter through reviewed Git changes. The node startup procedure owns the host and K3s service configuration, while the platform manifests become Argo CD's responsibility.

## Observe capacity and cost

Cloud Logging accepts the initial authentication log stream with 30-day default retention and retains the required audit logs under Google's fixed policy. Workload request bodies and container logs are excluded from the collector. The Ops Agent reports host metrics every minute. A root-only systemd timer checks K3s readiness and counts unready pods, writing two aggregate custom metrics with the VM identity. Inspect metric history in the private Monitoring console and use `sudo k3s kubectl top nodes` and `sudo k3s kubectl top pods -A` for per-workload utilization. Verify all six metric families report data after deployment. Confirm the operator receives a test notification or temporarily stop the K3s service on the empty pilot for longer than the configured five-minute condition and verify the alert opens, then start the service, wait for recovery and verify the incident resolves. Keep all incident details private. Check the underlying Billing forecast, metrics and logs usage, snapshot bytes and remaining platform margin before onboarding Argo CD or an application.

## Restore the cluster

The separately managed boot disk and reserved public address are protected from accidental Terraform deletion. Standard incremental snapshots run daily in Warsaw at 03:00 UTC and expire after seven days, including after source disk deletion. Google-managed encryption protects the disk and snapshots at rest. Snapshot data includes the K3s database, its server token, TLS and encryption material. Restrict snapshot and disk access to the reviewed deployment and administrator identities. Review snapshot availability and actual usage regularly. Application databases and assets will use independent managed services later.

For the recovery drill, use only the synthetic service. Confirm the approved temporary snapshot/disk cost. With K3s stopped briefly so SQLite is quiescent, create a labeled recovery snapshot of the boot disk using the maintainer's trusted terminal. Wait until it is Ready, start K3s, and verify service health. Use that snapshot in a reviewed recovery PR to create a new 30 GiB balanced disk in the intended Warsaw zone. Retain the old disk resource and its existing configuration, change the instance's `boot_disk.source` to the new disk, and attach the daily snapshot policy to the replacement. The reviewed plan must preserve the ingress address, VPC and old disk and replace only the node as necessary. If a zonal outage is involved, retain the original disk definition in its original zone, choose an available Warsaw zone for the new disk and instance, and verify static internal and external address assignments in the plan.

Apply the exact reviewed recovery plan through protected CI. Connect over IAP, verify the restored K3s secrets encryption status and synthetic workload, rerun the smoke checks, confirm the ingress address remains the same, and compare actual node and disk inventory. If the restored node fails, stop new changes and use a newly reviewed plan to reattach the retained disk when it is safe to do so. After the exercise, independently review deletion of only the obsolete test disk and labeled temporary snapshot and reconcile Terraform state. Scheduled snapshots continue to expire automatically. Record results privately with the PR and run references before completing the shared change.
