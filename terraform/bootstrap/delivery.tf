locals {
  registry_repositories = jsondecode(file("${path.module}/../enrollment/registry.json"))
  registry_read_permissions = [
    "artifactregistry.locations.get",
    "artifactregistry.locations.list",
    "artifactregistry.repositories.get",
    "artifactregistry.repositories.list",
    "resourcemanager.projects.get",
  ]
  registry_deployment_permissions = {
    terraform-plan  = local.registry_read_permissions
    terraform-apply = concat(local.registry_read_permissions, ["artifactregistry.repositories.create", "artifactregistry.repositories.update"])
  }
  registry_publishers = merge({
    gitops-smoke = {
      repository_id = var.github_repository_id
      workflow_ref  = "vhonta-dev/infra/.github/workflows/gitops-smoke-publish.yml@refs/heads/main"
      events        = ["workflow_dispatch"]
      environment   = "gitops-publish"
    }
    }, var.uchiva_publisher == null ? {} : {
    uchiva = {
      repository_id = var.uchiva_publisher.repository_id
      workflow_ref  = var.uchiva_publisher.workflow_ref
      events        = ["push", "workflow_dispatch"]
      environment   = "uchiva-publish"
    }
  })
  publisher_conditions = [
    for publisher in values(local.registry_publishers) : join(" && ", concat([
      "assertion.repository_id == '${publisher.repository_id}'",
      "assertion.workflow_ref == '${publisher.workflow_ref}'",
      "assertion.event_name in ${jsonencode(publisher.events)}",
    ], publisher.environment == null ? [] : ["assertion.environment == '${publisher.environment}'"]))
  ]
}

# Allow Terraform to plan and provision repository metadata without granting
# repository IAM administration or access to uploaded image contents.
resource "google_project_iam_custom_role" "registry_deployment" {
  for_each    = local.registry_deployment_permissions
  project     = var.project_id
  role_id     = each.key == "terraform-plan" ? "registryMetadataReader" : "registryProvisioner"
  title       = "Artifact Registry ${each.key}"
  permissions = each.value
  depends_on  = [google_project_service.governance]
}

resource "google_project_iam_member" "registry_deployment" {
  for_each = google_project_iam_custom_role.registry_deployment
  project  = var.project_id
  role     = each.value.name
  member   = google_service_account.deployment[each.key].member
}

resource "google_project_iam_member" "dns_deployment" {
  for_each = {
    terraform-plan  = "roles/dns.reader"
    terraform-apply = "roles/dns.admin"
  }
  project    = var.project_id
  role       = each.value
  member     = google_service_account.deployment[each.key].member
  depends_on = [google_project_service.governance]
}

resource "google_project_iam_member" "registry_maintainer" {
  for_each   = var.bootstrap_maintainers
  project    = var.project_id
  role       = "roles/artifactregistry.admin"
  member     = each.value
  depends_on = [google_project_service.governance]
}

# Artifact Registry cleanup dry runs appear in data-write audit logs. Keep
# the service-specific log category enabled while reviewing retention results.
resource "google_project_iam_audit_config" "registry_cleanup" {
  project = var.project_id
  service = "artifactregistry.googleapis.com"
  audit_log_config {
    log_type = "DATA_WRITE"
  }
}

resource "google_iam_workload_identity_pool" "publishers" {
  project                   = var.project_id
  workload_identity_pool_id = "github-app-publish"
  display_name              = "Application image publishing"
  depends_on                = [google_project_service.governance]
}

resource "google_iam_workload_identity_pool_provider" "publishers" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.publishers.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "Trusted publishing workflows"
  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository_id"
  }
  attribute_condition = join(" && ", [
    "assertion.repository_owner_id == '${var.github_owner_id}'",
    "assertion.ref == 'refs/heads/main'",
    "(${join(" || ", [for condition in local.publisher_conditions : "(${condition})"])})",
  ])
  oidc { issuer_uri = "https://token.actions.githubusercontent.com" }
}

resource "google_service_account" "publisher" {
  for_each     = local.registry_publishers
  project      = var.project_id
  account_id   = "${each.key}-publisher"
  display_name = "${each.key} image publisher"
  depends_on   = [google_project_service.governance]
  lifecycle {
    precondition {
      condition     = length(distinct([for publisher in values(local.registry_publishers) : publisher.repository_id])) == length(local.registry_publishers)
      error_message = "Each publisher must use its own verified numeric repository ID."
    }
  }
}

resource "google_service_account_iam_member" "publisher_federation" {
  for_each           = local.registry_publishers
  service_account_id = google_service_account.publisher[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.publishers.name}/attribute.repository/${each.value.repository_id}"
}

# Apply these bindings after the platform root has created the repositories.
resource "google_artifact_registry_repository_iam_member" "publisher" {
  for_each   = local.registry_publishers
  project    = var.project_id
  location   = var.region
  repository = each.key
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.publisher[each.key].member
  depends_on = [google_project_service.governance]
}

resource "google_artifact_registry_repository_iam_member" "node_pull" {
  for_each   = local.registry_repositories
  project    = var.project_id
  location   = var.region
  repository = each.key
  role       = "roles/artifactregistry.reader"
  member     = google_service_account.cluster_node.member
  depends_on = [google_project_service.governance]
}

output "registry_publisher_contract" {
  description = "Private environment configuration for approved publication workflows."
  value = {
    provider = google_iam_workload_identity_pool_provider.publishers.name
    accounts = { for app, account in google_service_account.publisher : app => account.email }
  }
}
