locals {
  data_apps                = jsondecode(file("${path.module}/enrollment/data-services.json"))
  database_name            = "shared-postgresql"
  database_max_connections = 25
}

resource "google_compute_global_address" "database_services" {
  name          = "shared-private-services"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = "10.61.0.0"
  prefix_length = 16
  network       = google_compute_network.cluster.id
}

resource "google_service_networking_connection" "database_services" {
  network                 = google_compute_network.cluster.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.database_services.name]
  deletion_policy         = "ABANDON"
}

resource "google_sql_database_instance" "shared" {
  name                = local.database_name
  region              = var.region
  database_version    = "POSTGRES_17"
  deletion_protection = true

  settings {
    edition                     = "ENTERPRISE"
    tier                        = "db-f1-micro"
    availability_type           = "ZONAL"
    disk_type                   = "PD_SSD"
    disk_size                   = 10
    disk_autoresize             = true
    disk_autoresize_limit       = 20
    deletion_protection_enabled = true

    location_preference {
      zone = local.zone
    }

    ip_configuration {
      ipv4_enabled       = false
      private_network    = google_compute_network.cluster.id
      allocated_ip_range = google_compute_global_address.database_services.name
      ssl_mode           = "ENCRYPTED_ONLY"
      server_ca_mode     = "GOOGLE_MANAGED_INTERNAL_CA"
    }

    backup_configuration {
      enabled                        = true
      start_time                     = "02:00"
      location                       = var.region
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7
      backup_retention_settings {
        retained_backups = 7
        retention_unit   = "COUNT"
      }
    }

    database_flags {
      name  = "max_connections"
      value = tostring(local.database_max_connections)
    }

    database_flags {
      name  = "random_page_cost"
      value = "1.1"
    }

    database_flags {
      name  = "effective_io_concurrency"
      value = "200"
    }

    database_flags {
      name  = "log_min_duration_statement"
      value = "250"
    }

    database_flags {
      name  = "log_lock_waits"
      value = "on"
    }
  }

  lifecycle {
    prevent_destroy = true
    # Cloud SQL may grow the disk. A later plan must preserve its actual size.
    ignore_changes = [settings[0].disk_size]
    precondition {
      condition     = sum(flatten([for app in values(local.data_apps) : values(app.connections)])) <= local.database_max_connections - 9
      error_message = "Reserve at least nine connections for Cloud SQL and operator work. Review capacity before enrolling additional apps."
    }
  }

  depends_on = [google_service_networking_connection.database_services]
}

resource "google_sql_database" "application" {
  for_each        = local.data_apps
  name            = each.value.database
  instance        = google_sql_database_instance.shared.name
  deletion_policy = "ABANDON"

  lifecycle {
    prevent_destroy = true
  }
}

output "database_contract" {
  description = "Private operator inputs for client configuration. No passwords."
  sensitive   = true
  value = {
    host      = google_sql_database_instance.shared.private_ip_address
    ca        = google_sql_database_instance.shared.server_ca_cert[0].cert
    instance  = google_sql_database_instance.shared.name
    databases = local.data_apps
  }
}
