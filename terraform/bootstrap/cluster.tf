resource "google_service_account" "cluster_node" {
  project      = var.project_id
  account_id   = "k3s-node"
  display_name = "Shared K3s node"

  depends_on = [google_project_service.governance]
}

locals {
  cluster_deployment_roles = {
    terraform-plan = toset([
      "roles/compute.viewer",
      "roles/monitoring.viewer",
      "roles/iam.serviceAccountViewer",
      "roles/serviceusage.serviceUsageConsumer",
    ])
    terraform-apply = toset([
      "roles/compute.instanceAdmin.v1",
      "roles/compute.networkAdmin",
      "roles/compute.securityAdmin",
      "roles/monitoring.alertPolicyEditor",
      "roles/monitoring.viewer",
      "roles/iam.serviceAccountViewer",
      "roles/serviceusage.serviceUsageConsumer",
    ])
  }
  cluster_deployment_bindings = {
    for binding in flatten([
      for environment, roles in local.cluster_deployment_roles : [
        for role in roles : { environment = environment, role = role }
      ]
    ]) : "${binding.environment}:${binding.role}" => binding
  }
  cluster_operator_bindings = {
    for pair in setproduct(var.bootstrap_maintainers, toset([
      "roles/compute.osAdminLogin",
      "roles/compute.viewer",
    ])) : "${pair[0]}:${pair[1]}" => { member = pair[0], role = pair[1] }
  }
}

resource "google_project_iam_member" "cluster_deployment" {
  for_each   = local.cluster_deployment_bindings
  project    = var.project_id
  role       = each.value.role
  member     = google_service_account.deployment[each.value.environment].member
  depends_on = [google_project_service.governance]
}

resource "google_project_iam_member" "cluster_operator" {
  for_each   = local.cluster_operator_bindings
  project    = var.project_id
  role       = each.value.role
  member     = each.value.member
  depends_on = [google_project_service.governance]
}

# Restrict tunneling to SSH on the named runtime instance.
resource "google_project_iam_member" "cluster_iap" {
  for_each = var.bootstrap_maintainers
  project  = var.project_id
  role     = "roles/iap.tunnelResourceAccessor"
  member   = each.value

  condition {
    title      = "SharedClusterSSH"
    expression = "destination.port == 22 && destination.ip == '10.60.0.10'"
  }

  depends_on = [google_project_service.governance]
}

# Only this specific VM service account may be attached by deployment automation
# or used by the authorized operators for OS Login.
resource "google_service_account_iam_member" "cluster_node_user" {
  for_each = merge(
    { for member in var.bootstrap_maintainers : member => member },
    { deployment = google_service_account.deployment["terraform-apply"].member }
  )
  service_account_id = google_service_account.cluster_node.name
  role               = "roles/iam.serviceAccountUser"
  member             = each.value
}

resource "google_project_iam_member" "cluster_node_observability" {
  for_each   = toset(["roles/logging.logWriter", "roles/monitoring.metricWriter"])
  project    = var.project_id
  member     = google_service_account.cluster_node.member
  role       = each.key
  depends_on = [google_project_service.governance]
}

resource "google_monitoring_notification_channel" "cluster_maintainer" {
  project      = var.project_id
  display_name = "Shared platform operator"
  type         = "email"
  labels = {
    email_address = trimprefix(sort(tolist(var.bootstrap_maintainers))[0], "user:")
  }
  user_labels = {
    platform = "shared-k3s"
  }
  depends_on = [google_project_service.governance["monitoring.googleapis.com"]]
}

resource "google_monitoring_metric_descriptor" "cluster_health" {
  for_each = {
    api_ready    = "Whether the K3s API is ready (1 ready, 0 unavailable)."
    unready_pods = "Number of pods that have not completed and are not Ready."
  }
  project      = var.project_id
  type         = "custom.googleapis.com/k3s/${each.key}"
  display_name = "K3s ${each.key}"
  description  = each.value
  metric_kind  = "GAUGE"
  value_type   = "INT64"
  unit         = "1"
  depends_on   = [google_project_service.governance["monitoring.googleapis.com"]]
}

# Adopt the pre-existing default bucket and retain essential administration logs
# for 30 days. Required audit logs retain Google's mandated lifetime.
import {
  to = google_logging_project_bucket_config.default
  id = "projects/${var.project_id}/locations/${var.logging_default_bucket_location}/buckets/_Default"
}

resource "google_logging_project_bucket_config" "default" {
  # The Logging provider stores the imported project as a canonical resource
  # name. Match it for this existing bucket to avoid a spurious replacement.
  # https://github.com/hashicorp/terraform-provider-google/issues/19137
  project        = "projects/${var.project_id}"
  location       = var.logging_default_bucket_location
  bucket_id      = "_Default"
  retention_days = 30

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.governance["logging.googleapis.com"]]
}

# Keep logging configuration with privileged governance; neither deployment
# account needs access to operational logs or log sinks.
resource "google_logging_project_exclusion" "cluster_low_value_logs" {
  name        = "shared-k3s-unnecessary-workload-logs"
  description = "Exclude container request payloads and routine workload logs; retain administrative and audit logs."
  project     = var.project_id
  filter      = "resource.type=\"gce_instance\" AND (log_id(\"k3s_workloads\") OR log_id(\"containers\"))"
  depends_on  = [google_project_service.governance["logging.googleapis.com"]]
}
