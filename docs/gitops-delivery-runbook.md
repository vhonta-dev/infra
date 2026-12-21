# GitOps delivery runbook

Shared change [establish-gitops-delivery](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/establish-gitops-delivery). Use the disposable `gitops-smoke` application and owner-approved `gitops-test.vhonta.dev` hostname. Keep verified cloud identifiers, administrative data, live diffs, events, logs, certificate material and detailed evidence in the authorized private workspace.

## Review and provision the regional services

Confirm the [governance](governance-runbook.md) and [cluster](shared-cluster-runbook.md) readiness exercises have passed. Review the [cost estimate](governance-cost-estimate.md), registry and DNS SKUs, quota and node capacity. The initial Artifact Registry allocations are `uchiva` and `gitops-smoke`, each a private Warsaw Docker repository. Cleanup is in dry-run mode. It keeps at least five recent versions per package plus all `active-` and `rollback-` tagged versions, and proposes deletion after 30 days. Before changing `cleanup_enabled` in `terraform/enrollment/registry.json`, privately inspect the evaluated results and verify that the exact currently reviewed and rollback digests are retained. The deletion mode change requires its own reviewed platform plan.

The platform root creates repositories and the delegated Cloud DNS zone. Bootstrap owns API activation, repository metadata deployment roles, publishing federation and repository IAM. On the first merged revision containing both the data-service and delivery changes, apply a reviewed targeted bootstrap plan for `google_project_service.governance` first. Then apply a reviewed targeted plan for `google_project_iam_member.maintainer` so new custom-role permissions are available. Before the full platform deployment, review a saved targeted bootstrap plan containing the dependencies required for the initial platform plan:

```sh
terraform -chdir=terraform/bootstrap plan -lock-timeout=5m -out=delivery-prerequisites.tfplan \
  -target=google_project_iam_member.registry_deployment \
  -target=google_project_iam_member.dns_deployment \
  -target=google_project_iam_member.data_deployment \
  -target=google_project_iam_member.node_backup_status \
  -target=google_monitoring_metric_descriptor.managed_backup_age \
  -target=google_monitoring_metric_descriptor.export_age
```

Review and apply the exact saved plan via the maintainer's protected bootstrap path. Dispatch the normal platform plan/apply from the merged `main` revision and review the exact private plan before approval. Confirm the repositories and the validation zone exist. Generate a fresh full bootstrap plan and apply after review, including the repository-specific publisher and node-reader bindings and the approved [data-services](shared-data-services-runbook.md) enrollment. The Uchiva publishing identity is enrolled when its application migration is approved by supplying the verified numeric repository ID and exact protected-main workflow reference in ignored `uchiva_publisher` bootstrap variables. The initial synthetic publisher is bound to the infra repository's numeric ID, owner, specific `gitops-smoke-publish.yml` on `main`, `workflow_dispatch` and `gitops-publish` environment. Each publisher receives repository-level writer access and the shared node has reader access to enrolled repositories. Configure the `gitops-publish` GitHub environment to allow only `main` with the approved maintainer reviewer. Set its `GCP_PROJECT_ID`, `GCP_WORKLOAD_IDENTITY_PROVIDER` and `GCP_SERVICE_ACCOUNT` secrets privately using the verified inventory and bootstrap `registry_publisher_contract` output.

Retrieve the private delivery contract from the authenticated platform root.

```sh
umask 077
terraform -chdir=terraform output -json delivery_contract > delivery.local.json
```

On the node, use IAP and the reviewed startup script after applying the metadata configuration. Verify the pinned `auth-provider-gcp` binary SHA-512 against the [Kubernetes v1.35.12 installation script](https://github.com/kubernetes/kubernetes/blob/v1.35.12/cluster/gce/gci/configure.sh) and the configured [download version](https://github.com/kubernetes/kubernetes/blob/v1.35.12/cluster/gce/config-common.sh). Restart K3s through the normal bootstrap maintenance procedure. Confirm the node is Ready and the kubelet exec credential provider matches only the enrolled Warsaw repository paths. No service account key or persistent image-pull secret is required. The node retrieves short-lived metadata credentials; ordinary pods continue to have metadata access blocked. Verify publishing with the trusted synthetic workflow, its explicit denied push into the Uchiva repository, and an uncached pull by the node after the prior credential expires and after a node restart. Use a new disposable image or remove only an unused synthetic image from the node cache in the controlled maintenance window. Record the private status and verify the node cannot push.

## Install and transfer platform ownership

Use the reviewed checkout via the authorized IAP SSH path. Ensure the node has a verified Helm installation compatible with Kubernetes 1.35 (or transfer the verified Helm binary from a trusted maintainer workstation). The K3s kubeconfig is readable by root only. Run the pinned bootstrap script locally on the node.

```sh
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml bash scripts/gitops/bootstrap.sh
```

The pinned non-HA Argo CD 3.6.6 chart (Helm chart 10.20.12) runs a single application controller, API server, repository server and Redis. The API has a ClusterIP service, TLS enabled, no public ingress or NodePort and a same-namespace ingress NetworkPolicy. Do not expose it through Traefik. For private UI/API access, connect with `gcloud compute ssh shared-k3s --zone=europe-central2-b --tunnel-through-iap -- -L 8443:127.0.0.1:8443`. On the node use `sudo k3s kubectl -n argocd port-forward --address 127.0.0.1 svc/argocd-server 8443:443`, then authenticate via the local forwarded HTTPS endpoint. Retrieve the initial administrator password privately from `argocd-initial-admin-secret`, rotate it immediately through Argo CD's authenticated password flow and remove the initial-password Secret after verifying the replacement. Trust the server certificate obtained via the private path; use `argocd login` with the verified certificate or browser certificate fingerprint. Any scoped local operator account must be individually approved, enabled via the reviewed Helm values and assigned its own protected password. The supplied per-project RBAC accounts start disabled. Verify that an enabled synthetic operator can read only the synthetic app status and logs and cannot sync, edit projects or read Uchiva. Keep administrator authentication separate and private.

The bootstrap creates a restricted default project, trusted platform project, and the per-app projects. The root Application starts with automatic reconciliation disabled. Stop the manual platform policy apply and compare the privately rendered manifests with the initial Argo diff. Review the expected transition of the Uchiva deployer role to read-only diagnostics. Use the private UI or CLI to sync the exact reviewed root revision first, and confirm the resources and tracking annotations are correct. Verify the Argo root owns the baseline policies, hostname registry, Traefik configuration and External Secrets Application. No manual policy applies are needed after ownership transfers. Then enable automatic self-healing and pruning of reviewed manifest changes:

```sh
sudo k3s kubectl -n argocd patch application platform-root --type=merge \
  -p '{"spec":{"syncPolicy":{"automated":{"enabled":true,"prune":true,"selfHeal":true}}}}'
```

The private operator-managed Application for data services uses the verified connection contract described in the data-services runbook. The root tracks its source-independent, version-pinned External Secrets controller. Check that ESO is healthy before enabling data-service reconciliation. The bootstrap path owns the pinned Argo installation and root Application. Argo owns the platform policy manifests. Kubernetes' built-in Helm controller reconciles the packaged Traefik chart from the reviewed HelmChartConfig.

Verify the `gitops-smoke` and Uchiva AppProjects accept only the infra source repo and their own destination namespace. The default project has no approved destinations or source. Attempt to create a disposable test Application in the synthetic project targeting `uchiva` and expect rejection. Inspect a synthetic project Application targeting a path containing a cluster-scoped object, such as `gitops/platform` (manual mode, use a dry-run sync only), and confirm the forbidden resource is rejected. Remove temporary test Applications. Check external probes to Argo administrative ports/UI/API fail. Privately check the actual Services and ingress inventory and confirm `argocd-server` is ClusterIP only. Public workflows expose credential-free checks and the approved status/digest/source tuple, with no cluster credentials, events, diffs or workload logs.

## Delegate and verify the validation hostname

The approved hostname is `gitops-test.vhonta.dev`. Public DNS currently delegates `vhonta.dev` to Cloudflare and the validation subdomain had no nameserver delegation when checked for this PR. Before any change, privately record the current authoritative nameservers, DNSSEC status, existing validation records, the current `uchiva.vhonta.dev` resolution and TTLs. The Terraform plan creates a dedicated zone for the validation subdomain and an A record at its apex pointing to the existing reserved ingress IP. Obtain the allocated nameservers from the private `delivery_contract`. In the current authoritative DNS provider, add only the NS records delegating `gitops-test` to those exact nameservers. Review the delegation and preserve the parent nameservers, mail/verification records, DNSSEC and production record. If the subdomain delegation fails, remove the newly added validation NS records and restore any previous validation-specific records.

Verify delegation via `dig +trace gitops-test.vhonta.dev`, authoritative A lookup and ordinary public DNS resolution. Compare the result privately with the reserved IP, and verify `uchiva.vhonta.dev` still resolves to its recorded destination. The platform owns the hostname map at `gitops/platform/ingress/hosts.env`. PR validation renders all reviewed app manifests, forbids duplicate or unassigned hosts, incorrect TLS settings and mutable/unreviewed image references. Kubernetes admission enforces the same hostname-to-namespace/Ingress ownership and approved HTTPS settings in tenant namespaces. The tenant project cannot create alternate Traefik route types. Additional hostnames and namespace allocations require reviewed changes.

## Publish, reconcile and verify the synthetic application

Dispatch **Publish GitOps validation image** from protected `main` with the healthy input. The workflow builds a pinned-base, non-root Python test server, verifies readiness and three streamed events, obtains a short-lived federated publishing token and publishes to the synthetic repository. It also exercises the denied cross-project push. The public output contains source revision and digest. An unexpected successful forbidden push fails the exercise; inspect the exact synthetic `gitops-smoke-denial` package privately and clean it up under review before continuing.

Use the actual private repository URI from `delivery.local.json` and the public digest. Before approving the digest PR, add an `active-<digest-hex>` tag to the exact candidate and retain the prior active digest with a `rollback-<digest-hex>` tag, using the maintainer's authenticated `gcloud artifacts docker tags add IMAGE@sha256:DIGEST-HEX IMAGE:active-DIGEST-HEX` command. Do not move those digest-specific tags to other versions. Inspect cleanup dry-run results for both digests. Remove obsolete protection tags only after a reviewed decision that they are no longer rollback candidates.

Open a reviewed infra PR changing `gitops/apps/gitops-smoke/deployment.yaml` to one replica with the published `sha256` digest and source revision annotation. The registry name in the public manifest uses the placeholder `registry.invalid/gitops-smoke/validation`. Generate the private operator Application after the digest PR merges. The Kustomize override supplies only the actual registry prefix and preserves the exact reviewed digest. Review the private Application before applying it using the authorized control path.

```sh
python3 scripts/gitops/render-application.py delivery.local.json gitops-smoke validation > validation-app.local.json
sudo k3s kubectl apply -f validation-app.local.json
```

Check Argo sync and health for the reviewed commit and inspect the deployment and pod image IDs privately. Confirm the readiness probe succeeds and the ingress serves the intended test image. The initial validation used the ACME `staging` resolver first. For a fresh staging exercise, enable the staging resolver and admit its annotation through a reviewed change. Traefik's dedicated local PV stores account keys and certificates on the protected K3s boot disk in a mode-0700 directory with mode-0600 files. The chart uses a single replica with `Recreate` strategy so two processes cannot concurrently write ACME files. Verify a staging certificate was issued (issuer/hostname inspection only). Submit a reviewed infra PR changing the resolver annotation to `letsencrypt` and disabling the staging resolver and its admission allowance. Traefik shares its TLS store across resolvers, so the existing staging certificate can otherwise continue to be served. After the change reconciles, verify the real certificate with normal TLS validation. Keep the staging and production account files separate on the protected volume. Renewal is automatic; monitor expiry and recover the protected ACME directory with the node boot-disk snapshot. If recovery cannot preserve certificates, reissue them after checking DNS and ACME rate limits.

Verify HTTP redirects to HTTPS, `curl --fail https://gitops-test.vhonta.dev/healthz` returns healthy, the workload serves its exact prefix and unknown host/SNI requests are rejected or safely receive no application content. A test with a duplicate hostname must fail PR validation and Kubernetes admission. Inspect the resource settings, namespace quota and `kubectl top` privately. Check the bounded Traefik entrypoint timeouts and per-route request-rate/concurrency middleware. Test incremental streaming with the following command and verify each event arrives separately about one second apart:

```sh
curl --no-buffer --fail --max-time 10 https://gitops-test.vhonta.dev/events
```

Each app provides readiness/liveness paths and sets explicit container resource requests/limits; the platform creates its namespace quota, network policy and reviewed middleware. The app supplies the approved host and route without stripping path prefixes, preserving long-lived streams for up to the configured connection lifetime. Follow `gitops/apps/template/README.md` for onboarding; application repositories own their build, test, source revision, image and schema migrations. Application build workflows request deployment updates via reviewed infra PRs and never receive cluster credentials.

## Exercise rollback, cleanup and record evidence

Dispatch the synthetic workflow with the unhealthy option and verify its distinct digest and expected readiness failure. Protect the current healthy digest before approving a PR changing to the unhealthy digest/source revision. Wait for the Argo failure/progress status. Inspect the private diff, pod events and synthetic diagnostic logs through IAP and the appropriate Argo role. Revert via a reviewed infra PR to the prior healthy digest/source revision and confirm recovery without rebuilding. In real application rollback, review data/schema compatibility first. Check that every active/recent rollback image remains protected from the cleanup preview. After credential expiry and node reboot verify an uncached pull, HTTPS/certificate recovery and readiness. Verify external administrative probes remain denied and public CI has no live diagnostic output.

Measure the node with Argo, Traefik, External Secrets and the synthetic workload, review the actual recurring baseline and remaining budget margin before production onboarding. Remove the disposable release through a reviewed change (remove its ingress and scale the Deployment to zero or remove its desired-state resources), then remove the private synthetic Application if desired. Delete only the reviewed unused synthetic image versions/protection tags once their rollback exercise is complete, keeping the reusable repository and validation hostname allocation. Record the private outcomes, cost/cleanup approvals, evidence and implementation PR reference in the shared change before tracking completion.
