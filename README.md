# VHonta Dev infrastructure

Shared Google Cloud infrastructure and GitOps for projects in [vhonta-dev](https://github.com/vhonta-dev), starting with [Uchiva](https://github.com/vhonta-dev/uchiva).

The platform targets `europe-central2` (Warsaw), using Terraform for Google Cloud resources and K3s with Argo CD for application deployments. PostgreSQL will be shared through Cloud SQL with separate databases and roles per application. The target monthly budget is approximately $100 (2,300 CZK), with cost monitoring and fixed resource sizes. See the [migration plan](https://github.com/vhonta-dev/uchiva/blob/main/docs/gcloud-migration-plan.md).

## Repository structure

- `terraform/` contains the root module for the shared platform, with the Google provider and a GCS state backend.
- `openspec/config.yaml` connects this repository to the [shared OpenSpec store](https://github.com/vhonta-dev/specs).

The initial Terraform module contains configuration only. Infrastructure resources and Kubernetes manifests will be added through reviewed shared-spec changes.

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
```

To connect the module to the pre-created state bucket, authenticate with your Google account, then supply the project ID and bucket name:

```sh
gcloud auth login
gcloud auth application-default login
export TF_VAR_project_id="YOUR_INFRA_PROJECT_ID"
export TF_STATE_BUCKET="YOUR_PRIVATE_STATE_BUCKET"
terraform -chdir=terraform init -backend-config="bucket=$TF_STATE_BUCKET"
```

The backend places state under the `platform` prefix. Restrict its bucket IAM to authorized infrastructure maintainers and deployment identities. Review the provider lock file when updating dependencies. Only run infrastructure changes after reviewing a Terraform plan against an approved shared change.

The code is public. Store keys and runtime secrets in Google Secret Manager or the appropriate credential store, and keep Terraform state, saved plans, sensitive variables and generated credentials out of Git.

## GitHub Actions and Argo CD

Terraform will provision Google Cloud resources from GitHub Actions. Argo CD will reconcile Kubernetes manifests after the cluster is available.

The Terraform provider's project ID selects the project to manage. The GCS backend uses the existing bucket name to locate state. Both values are ordinary configuration and can be supplied through GitHub Actions repository or environment variables.

| GitHub Actions variable | Terraform input |
| --- | --- |
| `GCP_PROJECT_ID` | `TF_VAR_project_id` |
| `TF_STATE_BUCKET` | `terraform init -backend-config="bucket=$TF_STATE_BUCKET"` |

The same root module and state prefix are used for local runs and CI. The initial workflow will run format and validation checks for pull requests. After the platform's dedicated deployment identity is configured, authenticated plans and applies will use [Workload Identity Federation](https://cloud.google.com/iam/docs/workload-identity-federation-with-deployment-pipelines) with access restricted to trusted workflows and protected deployment branches. Keep cloud credentials out of untrusted pull request jobs.

## Shared specifications

Clone [vhonta-dev/specs](https://github.com/vhonta-dev/specs) next to this repository. Register the checkout once per machine:

```sh
openspec store register ../specs
openspec doctor
openspec status
```

OpenSpec commands in this repository resolve to `vhonta-dev-specs`. Review shared proposals and specs before implementing infrastructure changes, and link their pull requests to implementation pull requests.
