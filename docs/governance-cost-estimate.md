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
