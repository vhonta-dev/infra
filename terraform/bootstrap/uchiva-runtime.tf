locals {
  # Metadata and grants only. The maintainer adds secret versions through the
  # protected bootstrap operations path without sending payloads to Terraform.
  uchiva_runtime_secrets = toset([
    "uchiva-session-signing",
    "uchiva-session-recovery",
    "uchiva-vapid-key-pair",
  ])
}

resource "google_secret_manager_secret" "uchiva_runtime" {
  for_each            = local.uchiva_runtime_secrets
  secret_id           = each.value
  deletion_protection = true
  replication {
    user_managed {
      replicas { location = var.region }
    }
  }
  lifecycle { prevent_destroy = true }
  depends_on = [google_project_service.governance]
}

resource "google_secret_manager_secret_iam_member" "uchiva_runtime" {
  for_each  = google_secret_manager_secret.uchiva_runtime
  secret_id = each.value.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "${local.workload_principal}system:serviceaccount:uchiva:runtime-secrets"
}
