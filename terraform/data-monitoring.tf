locals {
  database_metric_filter = "resource.type = \"cloudsql_database\" AND resource.labels.database_id = \"${var.project_id}:${google_sql_database_instance.shared.name}\""
  database_alerts = {
    storage = {
      metric    = "cloudsql.googleapis.com/database/disk/bytes_used"
      threshold = 8 * 1024 * 1024 * 1024
      reducer   = "REDUCE_NONE"
    }
    connections = {
      metric    = "cloudsql.googleapis.com/database/postgresql/num_backends"
      threshold = local.database_max_connections - 5
      reducer   = "REDUCE_SUM"
    }
  }
  bucket_alerts = merge([
    for app, config in local.data_apps : {
      "${app}-assets"  = config.asset_budget_gib
      "${app}-exports" = config.export_budget_gib
    }
  ]...)
  backup_alerts = merge(
    { managed = { metric = "managed_backup_age_seconds", filter = "" } },
    { for app in keys(local.data_apps) : app => { metric = "export_age_seconds", filter = " AND metric.labels.application = \"${app}\"" } }
  )
}

resource "google_monitoring_alert_policy" "database_capacity" {
  for_each              = local.database_alerts
  display_name          = "Shared PostgreSQL ${each.key} capacity"
  combiner              = "OR"
  notification_channels = [data.google_monitoring_notification_channel.operator.name]

  conditions {
    display_name = "Sustained ${each.key} utilization"
    condition_threshold {
      filter          = "${local.database_metric_filter} AND metric.type = \"${each.value.metric}\""
      comparison      = "COMPARISON_GT"
      threshold_value = each.value.threshold
      duration        = "300s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_MAX"
        cross_series_reducer = each.value.reducer
      }
    }
  }
}

resource "google_monitoring_alert_policy" "bucket_capacity" {
  for_each              = local.bucket_alerts
  display_name          = "Application storage growth ${each.key}"
  combiner              = "OR"
  notification_channels = [data.google_monitoring_notification_channel.operator.name]
  conditions {
    display_name = "Storage reaches planning allowance, including soft-deleted objects"
    condition_threshold {
      filter          = "resource.type = \"gcs_bucket\" AND resource.labels.bucket_name = \"${var.project_id}-${each.key}\" AND metric.type = \"storage.googleapis.com/storage/v2/total_bytes\""
      comparison      = "COMPARISON_GT"
      threshold_value = each.value * 1024 * 1024 * 1024
      duration        = "3600s"
      aggregations {
        alignment_period     = "86400s"
        per_series_aligner   = "ALIGN_MAX"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }
}

resource "google_monitoring_alert_policy" "data_backup" {
  for_each              = local.backup_alerts
  display_name          = "Database backup overdue (${each.key})"
  combiner              = "OR"
  notification_channels = [data.google_monitoring_notification_channel.operator.name]
  conditions {
    display_name = "No successful backup within 26 hours"
    condition_threshold {
      filter                  = "${local.node_metric_filter} AND metric.type = \"custom.googleapis.com/k3s/${each.value.metric}\"${each.value.filter}"
      comparison              = "COMPARISON_GT"
      threshold_value         = 26 * 3600
      duration                = "300s"
      evaluation_missing_data = "EVALUATION_MISSING_DATA_ACTIVE"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }
}
