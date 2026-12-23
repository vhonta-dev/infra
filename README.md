# VHonta Dev infrastructure

Shared Google Cloud infrastructure and GitOps for projects in [vhonta-dev](https://github.com/vhonta-dev), starting with [Uchiva](https://github.com/vhonta-dev/uchiva).

The platform targets `europe-central2` (Warsaw), using Terraform for Google Cloud resources and K3s with Argo CD for application deployments. PostgreSQL will be shared through Cloud SQL with separate databases and roles per application. The target monthly budget is approximately $100 (2,300 CZK), with cost monitoring and fixed resource sizes. See the [migration plan](https://github.com/vhonta-dev/uchiva/blob/main/docs/gcloud-migration-plan.md).

## Repository structure

- `terraform/` contains the root module for the shared platform, with the Google provider and a GCS state backend.
- `terraform/bootstrap/` manages privileged platform governance, including the state bucket, budgets, API enablement and identities.
- `.github/workflows/` provides credential-free PR checks and the protected platform plan/apply workflow.
- `openspec/config.yaml` connects this repository to the [shared OpenSpec store](https://github.com/vhonta-dev/specs).

The shared cluster configuration lives in `terraform/`, `scripts/k3s/`, and `gitops/platform/`. Follow the [shared cluster runbook](docs/shared-cluster-runbook.md) for the pilot deployment, tenancy verification, monitoring, and recovery procedure.

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) 1.10 or later (1.x).
- [Google Cloud CLI](https://cloud.google.com/sdk/docs/install) and access to the infrastructure project.
- [OpenSpec](https://openspec.dev/docs/installation) with store support.
- A pre-existing private GCS bucket for Terraform state, with uniform bucket-level access, public access prevention and object versioning.

For subsequent Kubernetes administration, use `kubectl`, Helm and the Argo CD CLI.

## Terraform

To initialize and validate the configuration locally, without connecting to Google Cloud:

```sh
terraform -chdir=terraform init -backend=false
terraform -chdir=terraform fmt -check
terraform -chdir=terraform validate
terraform -chdir=terraform/bootstrap init -backend=false
terraform -chdir=terraform/bootstrap fmt -check
terraform -chdir=terraform/bootstrap validate
```

To connect the module to the pre-created state bucket, authenticate with your Google account, then supply the project ID and bucket name:

```sh
gcloud auth login
gcloud auth application-default login
export TF_VAR_project_id="YOUR_INFRA_PROJECT_ID"
export TF_STATE_BUCKET="YOUR_PRIVATE_STATE_BUCKET"
terraform -chdir=terraform init -backend-config="bucket=$TF_STATE_BUCKET"
```

The platform backend places state under the `platform` prefix. The maintainer-run bootstrap root uses the same protected bucket with the separate `bootstrap` prefix. Follow the [governance runbook](docs/governance-runbook.md) to verify inputs, adopt the existing bucket and budgets, and initialize bootstrap with individual maintainer credentials. Review the provider lock files when updating dependencies. Only run infrastructure changes after reviewing a Terraform plan against an approved shared change.

The code is public. Store keys and runtime secrets in Google Secret Manager or the appropriate credential store, and keep Terraform state, saved plans, sensitive variables and generated credentials out of Git.

For local platform plans, supply the approved private DNS enrollment via a protected, gitignored Terraform variable file. Follow [the administrative confidentiality guidance](AGENTS.md) when working on shared specifications or implementation reviews.

## GitHub Actions and Argo CD

Terraform will provision Google Cloud resources from GitHub Actions. Argo CD will reconcile Kubernetes manifests after the cluster is available.

The initial pull request workflow validates both roots without cloud or state credentials. The manually dispatched platform deployment uses GitHub OIDC and Google Workload Identity Federation, with distinct plan and apply identities bound to the `main` branch and deployment workflow. The apply job requires environment approval after the saved plan and cost estimate have been reviewed in the private diagnostics bucket.

Supply the project ID, state bucket, diagnostics bucket, provider and service account as GitHub environment secrets. See the [governance runbook](docs/governance-runbook.md) for the exact configuration, approval, diagnostics and recovery procedure, and the [cost review](docs/governance-cost-estimate.md) for budget and resource-change requirements.

Store the approved private DNS variable file in the existing protected platform state folder at `platform/private-dns.tfvars.json`. The authenticated deployment retrieves it into its temporary work directory and verifies that the enrollment matches the reviewed saved plan before applying.

## Shared specifications

Clone [vhonta-dev/specs](https://github.com/vhonta-dev/specs) next to this repository. Register the checkout once per machine:

```sh
openspec store register ../specs
openspec doctor
openspec status
```

OpenSpec commands in this repository resolve to `vhonta-dev-specs`. Review shared proposals and specs before implementing infrastructure changes, and link their pull requests to implementation pull requests.

The [shared data services runbook](docs/shared-data-services-runbook.md) describes the private PostgreSQL pilot, application storage and role enrollment, workload federation, secret delivery and recovery exercises.

The [GitOps delivery runbook](docs/gitops-delivery-runbook.md) covers regional registries, private Argo CD bootstrap, digest review, the delegated HTTPS validation route and recovery exercises.

The [application identity runbook](docs/application-identity-runbook.md) covers Uchiva's dedicated Firebase project, approved client and provider configuration, scoped workload access and migration verification.

The [WireGuard administrative access runbook](docs/wireguard-admin-runbook.md) covers the single-laptop split tunnel, isolated administrative endpoints and IAP recovery.
