# Platform governance runbook

## Initial inventory and bootstrap

Use an individual maintainer account with MFA on Google and GitHub. Verify both before applying. Authenticate locally and confirm the account, project, bucket and billing linkage.

```sh
gcloud auth login
gcloud auth application-default login
gcloud auth list
gcloud auth application-default print-access-token >/dev/null
gcloud projects describe "$GCP_PROJECT_ID"
gcloud billing projects describe "$GCP_PROJECT_ID"
gcloud billing accounts describe "$BILLING_ACCOUNT"
gcloud billing projects list --billing-account="$BILLING_ACCOUNT"
# First-run prerequisites for provider quota-project API calls and budget import.
gcloud services enable cloudresourcemanager.googleapis.com cloudbilling.googleapis.com \
  billingbudgets.googleapis.com --project="$GCP_PROJECT_ID"
gcloud --billing-project="$GCP_PROJECT_ID" projects get-iam-policy "$GCP_PROJECT_ID"
gcloud --billing-project="$GCP_PROJECT_ID" billing accounts get-iam-policy "$BILLING_ACCOUNT"
gcloud billing budgets list --billing-account="$BILLING_ACCOUNT"
gcloud storage buckets describe "gs://$TF_STATE_BUCKET"
gcloud storage buckets get-iam-policy "gs://$TF_STATE_BUCKET"
```

The project must be active, linked to the intended open CZK billing account and the existing state bucket must be in Warsaw, with uniform access, public access prevention, versioning and soft delete. Confirm existing bucket access and recovery settings. Enable the Resource Manager, Cloud Billing and Billing Budget APIs before the first authenticated Terraform plan. The provider uses the infrastructure project for quota attribution, and those APIs must be available before it can read project and billing IAM or import budgets. Wait until the two quota-project IAM checks above succeed before planning. Terraform subsequently manages the enabled services through the governance resources. Record the numeric GitHub repository and owner IDs using `gh api repos/vhonta-dev/infra` and verify the maintainer account. Keep actual inventory and variable values in ignored local files.

Create `terraform/bootstrap/governance.auto.tfvars` with the verified inputs:

```hcl
project_id            = "VERIFIED_PROJECT_ID"
project_number        = "VERIFIED_NUMERIC_PROJECT_NUMBER"
billing_account       = "VERIFIED_BILLING_ACCOUNT_ID"
state_bucket          = "EXISTING_PRIVATE_STATE_BUCKET"
diagnostics_bucket    = "NEW_PRIVATE_DIAGNOSTICS_BUCKET"
github_repository_id  = "VERIFIED_NUMERIC_REPOSITORY_ID"
github_owner_id       = "VERIFIED_NUMERIC_ORGANIZATION_ID"
bootstrap_maintainers = ["user:MAINTAINER_EMAIL"]
existing_budget_ids = {
  paid_projects = "EXISTING_ACCOUNT_BUDGET_ID"
  platform      = null # Replace with the ID if a matching budget exists.
}
```

Use `null` only for a budget verified to be absent. Match by actual scope, currency and purpose before recording an ID. The import blocks adopt the existing bucket and matching budgets in the reviewed plan. Confirm the plan imports the existing resources, changes only expected policies, creates the diagnostics bucket and missing budget, and never replaces or destroys the state bucket. The bucket IAM policies explicitly retain named maintainer administration and remove the default legacy project-role bindings; the platform identities receive only managed-folder IAM on the state bucket and object roles on diagnostics. Keep the saved plan and its full output private, and apply it only after review against the approved revision.

```sh
export TF_VAR_project_id="$GCP_PROJECT_ID"
umask 077
terraform -chdir=terraform/bootstrap init -backend-config="bucket=$TF_STATE_BUCKET"
terraform -chdir=terraform/bootstrap plan -lock-timeout=5m -out=bootstrap.tfplan
terraform -chdir=terraform/bootstrap show bootstrap.tfplan
# After review of the exact plan:
terraform -chdir=terraform/bootstrap apply -lock-timeout=5m bootstrap.tfplan
```

Store the bootstrap plan securely and remove it after use. Bootstrap runs through local credentials and the `bootstrap/` prefix. The sole account administrator retains account recovery access and uses individual scoped bootstrap roles for IAM, API enablement, bucket policy and billing budget management. New maintainers must be explicitly approved, verify MFA and receive only the roles needed for their duties. Billing account IAM changes require a billing account administrator. Routine automation uses separate short-lived plan and apply identities restricted to the `platform/` managed folder. Both need state object read, list, create and delete for locking. Neither receives project IAM, billing, service account administration or bucket administration. Add resource-specific project permissions with the reviewed change that needs them, with read and write scopes assigned separately where possible. If prefix-scoped backend permissions fail the backend exercise, establish a separate protected bootstrap state bucket and migrate bootstrap state with maintainer credentials before granting platform automation broader state access.

## Enforce GitHub review and configure environments

Configure `main` branch protection to require pull requests and both Terraform validation checks, prevent deletions and force pushes, and enforce the rules for administrators. For the sole-maintainer phase, the maintainer reviews the PR and can merge it after checks, then explicitly approves the protected deploy job after private plan review. Configure required independent PR and deployment approval when a second maintainer is onboarded.

Create two GitHub Actions environments with deployment branch policy allowing only `main`. Configure `terraform-apply` with the named maintainer as a required reviewer and administrator bypass disabled. The `terraform-plan` environment provides credentials for generating the review material. Set the following as environment secrets for both environments; the service account differs by environment. The values come from the verified inventory and bootstrap outputs.

| Secret | Value |
| --- | --- |
| `GCP_PROJECT_ID` | Existing infrastructure project ID |
| `TF_STATE_BUCKET` | Existing state bucket name |
| `TF_DIAGNOSTICS_BUCKET` | Private diagnostics bucket name |
| `GCP_WORKLOAD_IDENTITY_PROVIDER` | Bootstrap `workload_identity_provider` output |
| `GCP_SERVICE_ACCOUNT` | Entry from bootstrap `deployment_service_accounts` corresponding to the environment |

Restrict Google Cloud federation to the expected workflow on `main`. Do not enable credential access for PRs. Verify the provider attribute condition and IAM bindings against numeric repository and organization IDs, workflow reference, branch, dispatch event and environment. Dispatch Federation denial check on `main` and verify that Google STS rejects its OIDC token because the workflow reference fails the attribute condition. The platform deployment checks that both deployment identities cannot read bootstrap state even with the exact object path. Verify a successful lock, state read/write and unlock with the actual GCS backend. Any failure of folder isolation blocks deployment until corrected.

## Review and apply a platform change

Link the approved shared proposal in the implementation PR. Review the code, validation checks and updated [cost estimate](governance-cost-estimate.md), then merge the PR. Manually dispatch Platform deployment on `main`. Wait for the plan job to succeed. Its run reference contains the run ID and attempt. Retrieve private review material with your authenticated maintainer account into a secure local directory.

```sh
umask 077
review_dir=$(mktemp -d)
gcloud storage cp "gs://$TF_DIAGNOSTICS_BUCKET/runs/$RUN_ID/$RUN_ATTEMPT/review.txt" "$review_dir/"
gcloud storage cp "gs://$TF_DIAGNOSTICS_BUCKET/runs/$RUN_ID/$RUN_ATTEMPT/revision.txt" "$review_dir/"
gcloud storage cp "gs://$TF_DIAGNOSTICS_BUCKET/runs/$RUN_ID/$RUN_ATTEMPT/cost-estimate.md" "$review_dir/"
gcloud storage cp "gs://$TF_DIAGNOSTICS_BUCKET/runs/$RUN_ID/$RUN_ATTEMPT/platform.tfplan" "$review_dir/"
```

Inspect these files locally, confirm the revision and cost estimate, then approve the `terraform-apply` environment job. The workflow downloads and applies the saved plan only for that revision and attempt before the seven-day expiry, then verifies a no-change plan. Re-run the entire workflow and review the new plan if it expired, state changed, or a job needs retry. Diagnostics are restricted to the bucket; the public output contains status, counts and run reference. Do not copy saved plans, state or raw logs into GitHub artifacts, issue comments or PRs. Delete the local review directory when done.

## Billing and anomaly response

Verify the account-wide 2,300 CZK budget covers the intended paid projects alone. Verify the 1,700 CZK budget selects the numeric infrastructure project. Confirm both alert at 50%, 75%, 90% and 100% actual and 100% forecast, include free-tier credits, exclude promotions, and notify the approved billing admins and costs managers. Use Billing > Reports with the same project scopes, credit filters and month to verify underlying spend before trial credits; use the full invoice to reconcile actual charges. Confirm email delivery when a threshold is reached. Check the trial credit amount, expiration date, linked account and payment method before production, then check spend and credit expiry weekly while on trial. Review daily spend in the first week and reconcile the first invoice.

When a threshold or anomaly alert fires, inspect daily and per-project/service spend, identify the resource and change, compare with the current estimate, and alert the maintainer for a decision. Pause optional stateless workloads or stop new deployments as appropriate. Retain stateful data, backups and recovery capacity. Budgets provide alerts and forecasts. Resource-specific capacity, quota and storage limits are part of the service's own reviewed resource configuration.

## Recover state and handle failed applies

Pause deployment workflows and local operations before any repair. Acquire the backend lock through normal Terraform operations; never forcibly unlock until you have confirmed the recorded holder is gone. Inspect the failed run's `plan-diagnostics.log` or `apply-diagnostics.log` at the private run path above, then inspect current state and actual resources locally. If upload or authentication failed, diagnose in the maintainer's trusted terminal or Cloud Audit Logs. Preserve the existing state and avoid running an old plan again. Generate a fresh plan, reconcile any partial changes and obtain approval before applying. If a lock is abandoned, use `terraform force-unlock LOCK_ID` only after confirming the original operation is no longer running.

If the initial apply reports `SERVICE_DISABLED` while enabling governance APIs, wait for the service-enablement operations and verify the actual services using `gcloud services list --enabled --project="$GCP_PROJECT_ID"`. Repeat the quota-project IAM checks from the initial inventory. A failed provider read can mark an API service resource as tainted even when its enable operation succeeded. If a fresh plan proposes replacing a tainted `google_project_service.governance` instance solely for this reason, verify that exact API is enabled and its state address matches, then clear the taint with `terraform -chdir=terraform/bootstrap untaint 'google_project_service.governance["SERVICE.googleapis.com"]'`. Generate and review a new saved plan against the partial state before continuing. Preserve the existing imported state bucket and budgets throughout recovery.

Exercise recovery in an isolated path using a scratch root with a `terraform_data` resource and the GCS backend. Use a unique prefix such as `recovery/$(date -u +%Y%m%dT%H%M%SZ)`; never use `platform/` or `bootstrap/` for the drill. Initialize, apply a synthetic input, change it and apply again. Confirm the backend creates and releases the lock and creates state versions. List object generations with `gcloud storage ls --all-versions gs://BUCKET/RECOVERY_PREFIX/default.tfstate`. Download the previous generation using its `#GENERATION` suffix to a restricted local file. While no operation is active, restore it using `gcloud storage cp` with the exact current-generation precondition. Run `terraform state pull` and inspect the synthetic value to verify restoration, then reconcile the scratch configuration. Remove or retire only the isolated scratch objects after the exercise. Production recovery follows the same procedure with the verified affected prefix and a reviewed reconciliation plan; take a private backup of the current state before restoration.

Verify the diagnostics bucket has uniform access, public access prevention, a seven-day deletion rule, disabled versioning and zero soft-delete retention. Upload and retrieve a harmless synthetic diagnostic using maintainer credentials. Confirm an anonymous object request is denied. Check public run logs, summaries, comments and artifacts for absence of saved plans, raw values, credentials and diagnostic output. Check tracked Git files for state, plan and credential files before publishing.

## Revoke credentials

If trust is compromised, pause deployments and disable the GitHub identity provider in the Google Cloud console or with `gcloud iam workload-identity-pools providers update-oidc PROVIDER_ID --workload-identity-pool=POOL_ID --location=global --project=PROJECT_ID --disabled`. Disable affected service accounts to stop their use and remove the affected workload identity binding. Review active runs, Cloud Audit Logs and state generations; treat outstanding short-lived credentials as potentially valid until expiration. Remove deployment environment credentials if needed. Reconcile the reviewed bootstrap configuration and restore federation only after the trusted revision and conditions are verified. Test denial using an unrelated workflow and re-run the protected no-change deployment after remediation.
