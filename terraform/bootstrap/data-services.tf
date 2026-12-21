locals {
  data_apps = jsondecode(file("${path.module}/../enrollment/data-services.json"))
  data_roles = merge([
    for app, config in local.data_apps : {
      for role in keys(config.connections) : "${app}-${role}" => {
        app       = app
        role      = role
        namespace = role == "runtime" ? app : "${app}-operations"
        account   = "${role}-secrets"
      }
    }
  ]...)
  data_buckets = merge([
    for app, config in local.data_apps : {
      for purpose in ["assets", "exports"] : "${app}-${purpose}" => {
        app     = app
        purpose = purpose
      }
    }
  ]...)
  workload_subjects = concat(
    [for role in values(local.data_roles) : "system:serviceaccount:${role.namespace}:${role.account}"],
    flatten([for app in keys(local.data_apps) : [
      "system:serviceaccount:${app}:runtime",
      "system:serviceaccount:${app}-operations:backup",
      "system:serviceaccount:${app}-operations:restore"
    ]])
  )
  workload_audience  = "//iam.googleapis.com/projects/${var.project_number}/locations/global/workloadIdentityPools/k3s-workloads/providers/k3s-issuer"
  workload_principal = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.k3s.name}/subject/"
  data_deployment_roles = {
    terraform-plan  = toset(["roles/cloudsql.viewer", "roles/servicenetworking.viewer"])
    terraform-apply = toset(["roles/cloudsql.admin", "roles/servicenetworking.networksAdmin"])
  }
  data_deployment_bindings = {
    for binding in flatten([
      for environment, roles in local.data_deployment_roles : [
        for role in roles : { environment = environment, role = role }
      ]
    ]) : "${binding.environment}:${binding.role}" => binding
  }
}

resource "google_project_iam_member" "data_deployment" {
  for_each   = local.data_deployment_bindings
  project    = var.project_id
  role       = each.value.role
  member     = google_service_account.deployment[each.value.environment].member
  depends_on = [google_project_service.governance]
}

resource "google_iam_workload_identity_pool" "k3s" {
  project                   = var.project_id
  workload_identity_pool_id = "k3s-workloads"
  display_name              = "Shared K3s workloads"
  depends_on                = [google_project_service.governance]
}

resource "google_iam_workload_identity_pool_provider" "k3s" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.k3s.workload_identity_pool_id
  workload_identity_pool_provider_id = "k3s-issuer"
  display_name                       = "Private K3s issuer"
  attribute_mapping                  = { "google.subject" = "assertion.sub" }
  attribute_condition                = "assertion.sub in ${jsonencode(local.workload_subjects)}"

  oidc {
    issuer_uri        = var.k3s_issuer_uri
    jwks_json         = var.k3s_jwks_json
    allowed_audiences = [local.workload_audience]
  }
}

# Bucket administration stays in bootstrap. Runtime, backup and restoration
# subjects are granted data-plane access only to their own allocations.
resource "google_storage_bucket" "application" {
  for_each                    = local.data_buckets
  name                        = "${var.project_id}-${each.key}"
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  deletion_policy             = "PREVENT"

  versioning {
    enabled = false
  }

  soft_delete_policy {
    retention_duration_seconds = each.value.purpose == "exports" ? 0 : 604800
  }

  dynamic "retention_policy" {
    for_each = each.value.purpose == "exports" ? [1] : []
    content {
      retention_period = 1209600
      is_locked        = false
    }
  }

  dynamic "lifecycle_rule" {
    for_each = each.value.purpose == "exports" ? [1] : []
    content {
      action { type = "Delete" }
      condition { age = 14 }
    }
  }

  # Receipts cover the full independent export retention. The bucket's
  # existing seven-day soft-delete policy also covers lifecycle erasure.
  dynamic "lifecycle_rule" {
    for_each = each.key == "uchiva-assets" ? [1] : []
    content {
      action { type = "Delete" }
      condition {
        age            = 14
        matches_prefix = ["deletion-receipts/"]
      }
    }
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.governance]
}

resource "google_storage_bucket_iam_policy" "assets" {
  for_each = local.data_apps
  bucket   = google_storage_bucket.application["${each.key}-assets"].name
  policy_data = jsonencode({
    version = 3
    bindings = concat([
      { role = "roles/storage.admin", members = sort(tolist(var.bootstrap_maintainers)) },
      ], [for binding in [
        {
          role    = "roles/storage.objectUser"
          members = ["${local.workload_principal}system:serviceaccount:${each.key}:runtime"]
          condition = {
            title       = "avatarObjects"
            expression  = "!resource.name.startsWith('projects/_/buckets/${google_storage_bucket.application["${each.key}-assets"].name}/objects/deletion-receipts/')"
            description = "Allow normal avatar operations and listing outside the protected receipt prefix."
          }
        },
        {
          role    = "roles/storage.objectCreator"
          members = ["${local.workload_principal}system:serviceaccount:${each.key}:runtime"]
          condition = {
            title      = "createDeletionReceipts"
            expression = "resource.name.startsWith('projects/_/buckets/${google_storage_bucket.application["${each.key}-assets"].name}/objects/deletion-receipts/')"
          }
        },
        {
          role    = "roles/storage.objectViewer"
          members = ["${local.workload_principal}system:serviceaccount:${each.key}:runtime"]
          condition = {
            title      = "verifyDeletionReceipts"
            expression = "resource.name.startsWith('projects/_/buckets/${google_storage_bucket.application["${each.key}-assets"].name}/objects/deletion-receipts/')"
          }
        },
        ] : binding if each.key == "uchiva"], [for binding in [
        { role = "roles/storage.objectUser", members = ["${local.workload_principal}system:serviceaccount:${each.key}:runtime"] }
    ] : binding if each.key != "uchiva"])
  })
}

resource "google_storage_bucket_iam_policy" "exports" {
  for_each = local.data_apps
  bucket   = google_storage_bucket.application["${each.key}-exports"].name
  policy_data = jsonencode({ bindings = [
    { role = "roles/storage.admin", members = sort(tolist(var.bootstrap_maintainers)) },
    { role = "roles/storage.objectCreator", members = ["${local.workload_principal}system:serviceaccount:${each.key}-operations:backup"] },
    { role = "roles/storage.objectViewer", members = ["${local.workload_principal}system:serviceaccount:${each.key}-operations:restore"] }
  ] })
}

resource "google_secret_manager_secret" "database_admin" {
  secret_id           = "shared-postgresql-admin-password"
  deletion_protection = true
  replication {
    user_managed {
      replicas { location = var.region }
    }
  }
  lifecycle { prevent_destroy = true }
  depends_on = [google_project_service.governance]
}

resource "google_secret_manager_secret" "database_role" {
  for_each            = local.data_roles
  secret_id           = "${each.key}-db-password"
  deletion_protection = true
  replication {
    user_managed {
      replicas { location = var.region }
    }
  }
  lifecycle { prevent_destroy = true }
  depends_on = [google_project_service.governance]
}

resource "google_secret_manager_secret_iam_member" "database_role_reader" {
  for_each  = local.data_roles
  secret_id = google_secret_manager_secret.database_role[each.key].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "${local.workload_principal}system:serviceaccount:${each.value.namespace}:${each.value.account}"
}

resource "google_project_iam_member" "data_maintainer" {
  for_each = {
    for pair in setproduct(var.bootstrap_maintainers, toset(["roles/secretmanager.admin", "roles/cloudsql.admin"])) : "${pair[0]}:${pair[1]}" => { member = pair[0], role = pair[1] }
  }
  project    = var.project_id
  role       = each.value.role
  member     = each.value.member
  depends_on = [google_project_service.governance]
}

output "data_workload_contract" {
  description = "Private non-secret configuration used by the GitOps bootstrap."
  value = {
    project_id     = var.project_id
    project_number = var.project_number
    audience       = local.workload_audience
    buckets        = { for key, bucket in google_storage_bucket.application : key => bucket.name }
  }
}

# The node health timer reads backup status metadata only. It has no SQL
# database credentials, secret access, or object access to recovery buckets.
resource "google_project_iam_custom_role" "backup_status" {
  project     = var.project_id
  role_id     = "cloudSqlBackupStatus"
  title       = "Cloud SQL backup status reader"
  permissions = ["cloudsql.backupRuns.list"]
  depends_on  = [google_project_service.governance]
}

resource "google_project_iam_member" "node_backup_status" {
  project = var.project_id
  role    = google_project_iam_custom_role.backup_status.name
  member  = google_service_account.cluster_node.member
}

resource "google_monitoring_metric_descriptor" "managed_backup_age" {
  project      = var.project_id
  type         = "custom.googleapis.com/k3s/managed_backup_age_seconds"
  display_name = "Age of latest successful automated Cloud SQL backup"
  metric_kind  = "GAUGE"
  value_type   = "INT64"
  unit         = "s"
  depends_on   = [google_project_service.governance["monitoring.googleapis.com"]]
}

resource "google_monitoring_metric_descriptor" "export_age" {
  project      = var.project_id
  type         = "custom.googleapis.com/k3s/export_age_seconds"
  display_name = "Age of latest successful logical export"
  metric_kind  = "GAUGE"
  value_type   = "INT64"
  unit         = "s"
  labels {
    key        = "application"
    value_type = "STRING"
  }
  depends_on = [google_project_service.governance["monitoring.googleapis.com"]]
}
