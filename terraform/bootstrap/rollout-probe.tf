# Temporary isolated data-service acceptance tenant. Remove this allocation
# after its synthetic data, SQL roles, SecretStores and namespaces are removed.
locals {
  rollout_probe_apps = jsondecode(file("${path.module}/../enrollment/rollout-probe.json"))
  rollout_probe_roles = merge([
    for app, config in local.rollout_probe_apps : {
      for role in keys(config.connections) : "${app}-${role}" => {
        app       = app
        role      = role
        namespace = role == "runtime" ? app : "${app}-operations"
        account   = "${role}-secrets"
      }
    }
  ]...)
  rollout_probe_subjects = concat(
    [for role in values(local.rollout_probe_roles) : "system:serviceaccount:${role.namespace}:${role.account}"],
    flatten([for app in keys(local.rollout_probe_apps) : [
      "system:serviceaccount:${app}:runtime",
      "system:serviceaccount:${app}-operations:backup",
      "system:serviceaccount:${app}-operations:restore"
    ]])
  )
  rollout_probe_buckets = merge([
    for app in keys(local.rollout_probe_apps) : {
      for purpose in ["assets", "exports"] : "${app}-${purpose}" => {
        app     = app
        purpose = purpose
      }
    }
  ]...)
}

resource "google_storage_bucket" "rollout_probe" {
  for_each                    = local.rollout_probe_buckets
  name                        = "${var.project_id}-${each.key}"
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  deletion_policy             = "DELETE"

  # Test objects are synthetic and are removed upon completion.
  soft_delete_policy {
    retention_duration_seconds = 0
  }
}

resource "google_storage_bucket_iam_policy" "rollout_probe" {
  for_each = local.rollout_probe_buckets
  bucket   = google_storage_bucket.rollout_probe[each.key].name
  policy_data = jsonencode({ bindings = concat(
    [{ role = "roles/storage.admin", members = sort(tolist(var.bootstrap_maintainers)) }],
    each.value.purpose == "assets" ? [
      { role = "roles/storage.objectUser", members = ["${local.workload_principal}system:serviceaccount:${each.value.app}:runtime"] }
      ] : [
      { role = "roles/storage.objectCreator", members = ["${local.workload_principal}system:serviceaccount:${each.value.app}-operations:backup"] },
      { role = "roles/storage.objectViewer", members = ["${local.workload_principal}system:serviceaccount:${each.value.app}-operations:restore"] }
    ]
  ) })
}

resource "google_secret_manager_secret" "rollout_probe" {
  for_each            = local.rollout_probe_roles
  secret_id           = "${each.key}-db-password"
  deletion_protection = false
  replication {
    user_managed {
      replicas { location = var.region }
    }
  }
}

resource "google_secret_manager_secret_iam_member" "rollout_probe" {
  for_each  = local.rollout_probe_roles
  secret_id = google_secret_manager_secret.rollout_probe[each.key].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "${local.workload_principal}system:serviceaccount:${each.value.namespace}:${each.value.account}"
}
