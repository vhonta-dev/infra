# Platform cost review

Shared change: [establish-platform-governance](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/establish-platform-governance).

The governance allocation consists of the existing state bucket, a private diagnostics bucket, budget alerts, service identities and federation. Diagnostics have seven-day lifecycle deletion and no retained object versions. State has bounded noncurrent versions and seven-day soft delete. Storage, requests and egress are metered according to actual use. Allocate an initial 25 CZK/month (about $1) for governance storage and operations. This is a conservative planning estimate for up to 1 GiB of average stored data, 1 GiB of readout and 1,000 Class A and 1,000 Class B requests per month at low-volume [Cloud Storage regional rates](https://cloud.google.com/storage/pricing).

## Shared cluster pilot estimate

Shared change [establish-shared-cluster](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/establish-shared-cluster). Estimate as of December 20, 2026 for Warsaw, 730 hours per month, with an illustrative 23 CZK/USD conversion. Review the actual account's regional CZK SKUs and quota before approval.

| Resource | Monthly allocation | USD estimate |
| --- | --- | ---: |
| Standard `e2-medium` VM | 730 hours × $0.0405 ([Warsaw rate](https://instances.usage.ai/gcp/compute/region/europe-central2)) | 29.57 |
| Balanced zonal boot disk | 30 GiB × $0.13 planning allowance ([disk prices](https://cloud.google.com/compute/disks-image-pricing)) | 3.90 |
| Static external IPv4 | 730 hours × $0.005 ([network prices](https://cloud.google.com/vpc/pricing)) | 3.65 |
| Daily incremental snapshots | Seven-day retention, allow up to 210 GiB × $0.06 ([snapshot prices](https://cloud.google.com/compute/disks-image-pricing)) | 12.60 |
| Internet egress | Allow 5 GiB × $0.12 ([network prices](https://cloud.google.com/vpc/pricing)) | 0.60 |
| Monitoring and logs | Host metrics, two one-minute aggregate metrics, authentication logs, seven alert conditions ([observability prices](https://cloud.google.com/products/observability/pricing)) | 2.00 |
| **Cluster planning total** | | **52.32** |

At 23 CZK/USD the additional conservative allocation is approximately 1,204 CZK/month. Together with 25 CZK governance the platform allocation is approximately 1,229 CZK/month, leaving 471 CZK against the 1,700 CZK platform target before tax, exchange-rate changes, later services and unexpected usage. Snapshots are incremental and actual usage should be substantially smaller than the full-disk allowance. An unattached reserved address costs more per hour during recovery. The recovery drill may temporarily allocate an additional 30 GiB disk and snapshot. Review its incremental cost and delete the test allocations after verification. Review actual snapshot bytes, metrics ingestion, egress, storage and budget forecasts before onboarding more workloads.

The monthly paid-project budget is 2,300 CZK and the shared platform budget is 1,700 CZK. Include free-tier savings in the budget view and exclude promotional credits. Keep margin for tax, currency changes and unexpected variable use. Review the first week's daily costs and the first invoice against the estimate.

Before every change that adds or increases metered resources, update this document with the resource quantities, region, incremental monthly estimate from the [Google Cloud Pricing Calculator](https://cloud.google.com/products/calculator), current baseline and remaining budget margin. Include the approved shared change link and obtain explicit maintainer review. Consider storage, backups, logs, network egress and monitoring as well as fixed compute and database costs. Add capacity thresholds and per-application limits with the corresponding service. Never link an independent application's project or enable new paid AI services without an explicit onboarding decision.

## Shared data services pilot estimate

Shared change [provide-shared-data-services](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/provide-shared-data-services). Planning allowances for Warsaw and 730 hours/month, before the actual regional CZK SKU review and maintainer approval.

| Resource | Monthly allocation | USD estimate |
| --- | --- | ---: |
| Cloud SQL Enterprise shared-core | 730 hours × $0.0126 estimated regional rate | 9.20 |
| Cloud SQL SSD | 10 GiB × $0.21 planning allowance (20 GiB ceiling) | 2.10 |
| Managed backup and WAL storage | 20 GiB × $0.10 planning allowance | 2.00 |
| Regional assets and exports | 4 GiB × $0.03 planning allowance plus low-volume requests | 0.30 |
| Secret Manager and metrics | Four active secret versions, low-volume access, four additional alert families | 0.50 |
| **Incremental pilot total** | | **14.10** |

At the previous illustrative exchange rate this is about 324 CZK monthly, yielding about 1,553 CZK total platform allocation and 147 CZK margin against the 1,700 CZK target. At the 20 GiB disk ceiling, allow another 48 CZK plus corresponding backup/WAL growth. Verify the rates and actual backup bytes before approval using [Cloud SQL prices](https://cloud.google.com/sql/pricing), [storage prices](https://cloud.google.com/storage/pricing), [Secret Manager prices](https://cloud.google.com/secret-manager/pricing) and [monitoring prices](https://cloud.google.com/products/observability/pricing). A one-day synthetic PITR drill at the same tier adds roughly $0.30 compute, $0.07 disk and metered backup/storage/operations. Include overlapping service allocations and deletion timing in the approved estimate. External Secrets runs on the existing node, with capacity measured before onboarding. Shared-core instances lack a Cloud SQL SLA and have limited memory. Decide on a separately priced upgrade before serving real application data if capacity or reliability is insufficient.

## GitOps delivery pilot estimate

Shared change [establish-gitops-delivery](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/establish-gitops-delivery). Use the existing node and IPv4 address. The owner-approved dedicated Cloud DNS zone is `gitops-test.vhonta.dev`; confirm regional and account-specific CZK prices before approval.

| Resource | Monthly allocation | USD estimate |
| --- | --- | ---: |
| Two private Warsaw Artifact Registry allocations | 2 GiB total × $0.10 planning allowance | 0.20 |
| Dedicated Cloud DNS validation zone | One zone, low-volume DNS queries | 0.21 |
| Registry transfer, validation workload and requests | Low-volume regional pulls and validation traffic | 0.20 |
| **Incremental pilot total** | | **0.61** |

See [Artifact Registry pricing](https://cloud.google.com/artifact-registry/pricing) and [Cloud DNS pricing](https://cloud.google.com/dns/pricing). At 23 CZK/USD the illustrative increment is about 14 CZK per month, totaling about 1,567 CZK after the data-services pilot and leaving 133 CZK margin against 1,700 CZK. Verify real registry storage, retention and pull costs. Argo CD, Traefik and the synthetic workload share the existing VM; measure the resources consumed by all controllers and the available node headroom. Any node increase or registry storage growth needs a separate reviewed cost and capacity decision.

## Uchiva application identity

Shared change [prepare-application-identity](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/prepare-application-identity). On December 21, 2026 the maintainer approved the dedicated `vhonta-uchiva-auth` project, existing CZK billing account and Google and Apple social sign-in. Firebase Authentication with Identity Platform charges by monthly active user (MAU). Google and Apple are Tier 1 social providers, with the first 50,000 MAU per billing account free under the published [Identity Platform pricing](https://cloud.google.com/identity-platform/pricing). Budget 0 CZK/month of incremental authentication charges within that allowance; review account-wide usage monthly and before adding any providers. Phone/SMS, MFA, email/password, anonymous sign-in and unrelated paid Firebase products are disabled in the initial allocation.

The existing 2,300 CZK paid-project budget includes every project linked to the account, including the dedicated identity project once linked. The 1,700 CZK platform budget continues to select the shared infrastructure project. At the previous estimated platform baseline of 1,567 CZK/month, the identity service adds 0 CZK within the allowance, leaving an illustrative 733 CZK account-wide margin before other variable usage, taxes and exchange-rate effects. Review actual Identity Platform usage and the billing account's report after enrollment. Over the free allowance, the next Tier 1 bracket costs $0.0055 per MAU at published USD rates; verify the corresponding CZK SKUs before increasing capacity. The independent Firebase Spark project stays outside this enrollment.

The maintainer also approved `auth.uchiva.vhonta.dev` using the dedicated project's Firebase Hosting site for OAuth authentication helpers only. Firebase Hosting includes managed TLS, 10 GB of free storage and 10 GB/month of free data transfer. Plan 0 CZK/month for the expected low-volume authentication requests within these allowances, maintaining the estimated 733 CZK margin. Excess storage costs $0.026/GB and excess monthly transfer costs $0.15/GB at published USD rates. Review Hosting usage with Identity Platform usage under the existing account-wide budget. See [Firebase Hosting usage and quotas](https://firebase.google.com/docs/hosting/usage-quotas-pricing).

## Uchiva production onboarding

The [shared Uchiva onboarding](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/onboard-uchiva) reuses the enrolled Warsaw node, Cloud SQL instance/database, private registry, GCS allocations, ingress address, Firebase project and managed DNS validation zone. The candidate uses one runtime and one proxy pod (220m CPU and 240 MiB memory requested, 450m CPU and 480 MiB memory limited) inside the current quota, plus a bounded operations job only during migrations or recovery. It proposes three additional Secret Manager secrets with one active version each in `europe-central2`. At the published $0.06 per version per location and $0.03 per 10,000 accesses, conservatively allow approximately $0.27/month for three versions and 30,000 accesses, or 7 CZK at the existing planning exchange rate, ignoring free quotas. See [Secret Manager pricing](https://cloud.google.com/secret-manager/pricing). A period with overlapping active versions adds approximately $0.18 for three additional versions per full month. The fourteen-day receipt lifecycle uses the existing 2 GiB asset allocation and seven-day soft-delete policy; monitor usage, registry image bytes, logs, network egress and actual secret accesses under the existing allocations. No new VM, public IP, database instance or registry allocation is needed in this plan.

Using the previous illustrative platform baseline of 1,567 CZK/month, the incremental 7 CZK would leave approximately 126 CZK against the 1,700 CZK platform target and 726 CZK against the 2,300 CZK paid-project budget before other variable usage, taxes and exchange rate effects. Confirm the actual forecast, node headroom, backup recency, database connection usage and approved retention before applying the bootstrap plan or enabling the workload. Review any capacity increase separately.

## WireGuard administrative access

Shared change [establish-wireguard-admin-access](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/establish-wireguard-admin-access). On December 23, 2026 the maintainer approved an incremental 5 CZK/month allowance for one laptop on the existing Warsaw VM and reserved Premium Tier IPv4 address. Allow 1 GiB/month of outbound administrative traffic. The published initial paid Premium Tier rate to Europe is $0.12/GiB, approximately 2.76 CZK at the planning exchange rate of 23 CZK/USD. The remaining allowance covers incremental logging and metrics. The existing VM, disk and address allocations are reused. See [Google Cloud network pricing](https://cloud.google.com/vpc/network-pricing).

Against the approved illustrative 1,567 CZK baseline, the allowance leaves 128 CZK below the 1,700 CZK platform target and 728 CZK below the 2,300 CZK paid-project budget. These margins are planning estimates. Review the underlying actual billing forecast and representative VPN transfer counters, CPU, memory and disk usage during verification. Investigate sustained transfer above 1 GiB/month or reduced node headroom before expanding the enrollment.

## Private service discovery

On December 23, 2026 the maintainer approved an incremental 5 CZK/month allowance for one private Cloud DNS managed zone and low-volume queries. At the published USD rates of approximately $0.20/month for a zone and $0.40 per million regular queries, 10,000 queries cost approximately 0.09 CZK at the planning exchange rate. The illustrative total allocation is 1,577 CZK/month, leaving 123 CZK against the platform target and 723 CZK against the paid-project budget. Monitor actual usage and billing. Source: [Cloud DNS pricing](https://cloud.google.com/dns/pricing).

## Platform and Uchiva runtime optimization

Shared change [optimize-platform-and-uchiva-runtime](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/optimize-platform-and-uchiva-runtime) offloads Uchiva's periodic account deletion and database/avatar housekeeping from an in-process 15-second timer into a once-daily `uchiva-housekeeping` `CronJob` (`30 4 * * *`, `Etc/UTC`) in the `uchiva` namespace, adds SSD-appropriate Cloud SQL PostgreSQL 17 planner/diagnostic flags, enables Traefik response compression (`uchiva-compress`), tunes Uchiva readiness probes and graceful shutdown, and raises all four `ExternalSecret` `refreshInterval` settings from `5m` to `1h`.

- **Namespace quota & compute:** `uchiva`'s `ResourceQuota/application-capacity` increases from `250m/500m CPU`, `256Mi/512Mi RAM`, `4` pods to `400m/750m CPU`, `448Mi/768Mi RAM`, `6` pods. Steady-state baseline remains `220m CPU / 240Mi RAM` (`uchiva` + `push-proxy`), bursting temporarily to `320m CPU / 368Mi RAM` (`700m CPU / 736Mi RAM` limits) for under a minute once per day on the existing `e2-medium` VM.
- **Database connection budget:** `uchiva.connections.runtime` rises from `5` to `7` (`10/25` total enrolled connections across runtime, migration, and backup roles, preserving `15 >= 9` reserved connections) so the web pod (`4` pool + `1` `LISTEN`) and daily `CronJob` (`PGPOOL_MAX=1`) never contend on the existing `db-f1-micro` instance.
- **Secret Manager accesses:** Raising `ExternalSecret` `refreshInterval` from `5m` to `1h` reduces steady-state Secret Manager API requests from ~51,840/month to ~4,320/month (well within the 30,000 accesses/month onboarding estimate).
- **Incremental recurring cost:** **0 CZK/month** (net reduction in Secret Manager API usage; no VM, IP, Cloud SQL tier, or registry changes).

Supply enrollment values through protected Terraform inputs and review the exact saved plan privately. The detailed implementation plan and operating inventory are maintained in protected local files.
