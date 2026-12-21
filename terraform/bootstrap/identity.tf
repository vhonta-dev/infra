locals {
  deployment_environments = toset(["terraform-plan", "terraform-apply"])
  bootstrap_roles = toset([
    "roles/iam.roleAdmin",
    "roles/iam.serviceAccountAdmin",
    "roles/iam.workloadIdentityPoolAdmin",
    "roles/resourcemanager.projectIamAdmin",
    "roles/serviceusage.serviceUsageAdmin",
    "roles/serviceusage.serviceUsageConsumer",
    "roles/storage.admin",
  ])
  maintainer_roles = {
    for pair in setproduct(var.bootstrap_maintainers, local.bootstrap_roles) :
    "${pair[0]}:${pair[1]}" => { member = pair[0], role = pair[1] }
  }
}

resource "google_project_iam_member" "maintainer" {
  for_each = local.maintainer_roles

  project = var.project_id
  role    = each.value.role
  member  = each.value.member

  depends_on = [google_project_service.governance["cloudresourcemanager.googleapis.com"]]
}

resource "google_billing_account_iam_member" "maintainer" {
  for_each = var.bootstrap_maintainers

  billing_account_id = var.billing_account
  role               = "roles/billing.costsManager"
  member             = each.value

  depends_on = [google_project_service.governance["cloudbilling.googleapis.com"]]
}

resource "google_service_account" "deployment" {
  for_each = local.deployment_environments

  project      = var.project_id
  account_id   = each.key
  display_name = "GitHub infrastructure ${each.key}"

  depends_on = [google_project_service.governance]
}

resource "google_iam_workload_identity_pool" "github" {
  project                   = var.project_id
  workload_identity_pool_id = "github-infra"
  display_name              = "Infrastructure GitHub Actions"

  depends_on = [google_project_service.governance]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "Trusted infra deployment"

  attribute_mapping = {
    "google.subject"        = "assertion.sub"
    "attribute.environment" = "assertion.environment"
  }

  attribute_condition = join(" && ", [
    "assertion.repository_id == '${var.github_repository_id}'",
    "assertion.repository_owner_id == '${var.github_owner_id}'",
    "assertion.ref == 'refs/heads/main'",
    "assertion.workflow_ref == 'vhonta-dev/infra/.github/workflows/terraform-deploy.yml@refs/heads/main'",
    "assertion.event_name == 'workflow_dispatch'",
    "assertion.environment in ['terraform-plan', 'terraform-apply']",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "federation" {
  for_each = google_service_account.deployment

  service_account_id = each.value.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.environment/${each.key}"
}

# Both identities need backend locking and state reads. Add resource-specific
# roles here through later approved bootstrap changes as the platform grows.
resource "google_storage_managed_folder_iam_member" "platform" {
  for_each = google_service_account.deployment

  bucket         = google_storage_bucket.state.name
  managed_folder = google_storage_managed_folder.platform.name
  role           = "roles/storage.objectAdmin"
  member         = each.value.member
}

data "google_iam_policy" "diagnostics" {
  binding {
    role    = "roles/storage.admin"
    members = var.bootstrap_maintainers
  }

  binding {
    role    = "roles/storage.objectCreator"
    members = [for account in google_service_account.deployment : account.member]
  }

  binding {
    role    = "roles/storage.objectViewer"
    members = [google_service_account.deployment["terraform-apply"].member]
  }
}

resource "google_storage_bucket_iam_policy" "diagnostics" {
  bucket      = google_storage_bucket.diagnostics.name
  policy_data = data.google_iam_policy.diagnostics.policy_data
}
