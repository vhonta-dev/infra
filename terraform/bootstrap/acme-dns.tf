# The validation ACME solver has its own token audience and exact Kubernetes
# subject. It can manage DNS records in the delegated validation zone only.
resource "google_iam_workload_identity_pool_provider" "validation_acme" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.k3s.workload_identity_pool_id
  workload_identity_pool_provider_id = "k3s-acme"
  display_name                       = "Validation ACME solver"
  attribute_mapping                  = { "google.subject" = "assertion.sub" }
  attribute_condition                = "assertion.sub == 'system:serviceaccount:kube-system:traefik'"

  oidc {
    issuer_uri        = var.k3s_issuer_uri
    jwks_json         = var.k3s_jwks_json
    allowed_audiences = ["https://gitops-test.vhonta.dev/acme"]
  }
}

resource "google_project_iam_custom_role" "validation_acme_dns" {
  project = var.project_id
  role_id = "validationAcmeDns"
  title   = "Validation ACME DNS record manager"
  permissions = [
    "dns.changes.create",
    "dns.changes.get",
    "dns.changes.list",
    "dns.managedZones.get",
    "dns.resourceRecordSets.create",
    "dns.resourceRecordSets.delete",
    "dns.resourceRecordSets.get",
    "dns.resourceRecordSets.list",
    "dns.resourceRecordSets.update",
  ]
}

resource "google_dns_managed_zone_iam_member" "validation_acme_dns" {
  project      = var.project_id
  managed_zone = "gitops-validation"
  role         = google_project_iam_custom_role.validation_acme_dns.name
  member       = "${local.workload_principal}system:serviceaccount:kube-system:traefik"
}
