data "google_monitoring_notification_channel" "operator" {
  display_name = "Shared platform operator"
  type         = "email"
}

locals {
  node_metric_filter = "resource.type = \"gce_instance\" AND resource.labels.instance_id = \"${google_compute_instance.node.instance_id}\""
  capacity_alerts = {
    cpu = {
      metric    = "compute.googleapis.com/instance/cpu/utilization"
      filter    = ""
      threshold = 0.80
    }
    memory = {
      metric    = "agent.googleapis.com/memory/percent_used"
      filter    = " AND metric.labels.state = \"used\""
      threshold = 85
    }
    disk = {
      metric    = "agent.googleapis.com/disk/percent_used"
      filter    = " AND metric.labels.state = \"used\""
      threshold = 80
    }
  }
}

resource "google_monitoring_alert_policy" "capacity" {
  for_each              = local.capacity_alerts
  display_name          = "Shared K3s ${each.key} saturation"
  combiner              = "OR"
  notification_channels = [data.google_monitoring_notification_channel.operator.name]

  conditions {
    display_name = "Sustained ${each.key} saturation"
    condition_threshold {
      filter          = "${local.node_metric_filter} AND metric.type = \"${each.value.metric}\"${each.value.filter}"
      comparison      = "COMPARISON_GT"
      threshold_value = each.value.threshold
      duration        = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }
}

resource "google_monitoring_alert_policy" "node_unavailable" {
  display_name          = "Shared K3s node unavailable"
  combiner              = "OR"
  notification_channels = [data.google_monitoring_notification_channel.operator.name]

  conditions {
    display_name = "Missing Compute Engine uptime"
    condition_absent {
      filter   = "${local.node_metric_filter} AND metric.type = \"compute.googleapis.com/instance/uptime\""
      duration = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_RATE"
      }
    }
  }

  conditions {
    display_name = "Missing host agent metrics"
    condition_absent {
      filter   = "${local.node_metric_filter} AND metric.type = \"agent.googleapis.com/memory/percent_used\" AND metric.labels.state = \"used\""
      duration = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }

  conditions {
    display_name = "K3s API unavailable"
    condition_threshold {
      filter                  = "${local.node_metric_filter} AND metric.type = \"custom.googleapis.com/k3s/api_ready\""
      comparison              = "COMPARISON_LT"
      threshold_value         = 1
      duration                = "300s"
      evaluation_missing_data = "EVALUATION_MISSING_DATA_ACTIVE"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MIN"
      }
    }
  }

  conditions {
    display_name = "Sustained unready Kubernetes pods"
    condition_threshold {
      filter          = "${local.node_metric_filter} AND metric.type = \"custom.googleapis.com/k3s/unready_pods\""
      comparison      = "COMPARISON_GT"
      threshold_value = 0
      duration        = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }
}
