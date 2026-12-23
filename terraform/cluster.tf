locals {
  node_name = "shared-k3s"
  zone      = "${var.region}-b"
  node_tag  = "shared-k3s-node"
}

resource "google_compute_network" "cluster" {
  name                    = "shared-platform"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
}

resource "google_compute_subnetwork" "cluster" {
  name                     = "shared-platform-warsaw"
  region                   = var.region
  network                  = google_compute_network.cluster.id
  ip_cidr_range            = "10.60.0.0/24"
  private_ip_google_access = true
}

resource "google_compute_address" "ingress" {
  name         = "shared-platform-ingress"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_compute_firewall" "public_ingress" {
  name          = "shared-platform-http-https"
  network       = google_compute_network.cluster.name
  direction     = "INGRESS"
  source_ranges = ["0.0.0.0/0"]
  target_tags   = [local.node_tag]

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }
}

resource "google_compute_firewall" "iap_ssh" {
  name          = "shared-platform-iap-ssh"
  network       = google_compute_network.cluster.name
  direction     = "INGRESS"
  source_ranges = ["35.235.240.0/20"]
  target_tags   = [local.node_tag]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "wireguard_admin" {
  name          = "shared-platform-wireguard-admin"
  network       = google_compute_network.cluster.name
  direction     = "INGRESS"
  source_ranges = ["0.0.0.0/0"]
  target_tags   = [local.node_tag]

  allow {
    protocol = "udp"
    ports    = ["51820"]
  }
}

data "google_service_account" "cluster_node" {
  account_id = "k3s-node"
}

resource "google_compute_disk" "node" {
  name  = "shared-k3s-boot"
  zone  = local.zone
  type  = "pd-balanced"
  size  = 30
  image = "projects/ubuntu-os-cloud/global/images/ubuntu-2404-noble-amd64-v20261217"

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_compute_instance" "node" {
  name         = local.node_name
  zone         = local.zone
  machine_type = "e2-medium"
  tags         = [local.node_tag]
  labels       = { platform = "shared-k3s" }

  boot_disk {
    source      = google_compute_disk.node.id
    auto_delete = false
  }

  network_interface {
    subnetwork = google_compute_subnetwork.cluster.id
    network_ip = "10.60.0.10"

    access_config {
      nat_ip       = google_compute_address.ingress.address
      network_tier = "PREMIUM"
    }
  }

  metadata = {
    enable-oslogin            = "TRUE"
    enable-oslogin-2fa        = "TRUE"
    block-project-ssh-keys    = "TRUE"
    serial-port-enable        = "FALSE"
    startup-script            = file("${path.module}/../scripts/k3s/bootstrap.sh")
    k3s-health-script         = file("${path.module}/../scripts/k3s/health.py")
    k3s-data-apps             = jsonencode(keys(local.data_apps))
    k3s-database-instance     = local.database_name
    k3s-registry-repositories = jsonencode(keys(local.registry_repositories))
  }

  scheduling {
    automatic_restart   = true
    on_host_maintenance = "MIGRATE"
    provisioning_model  = "STANDARD"
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  service_account {
    email  = data.google_service_account.cluster_node.email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }
}

resource "google_compute_resource_policy" "node_snapshots" {
  name   = "shared-k3s-daily-recovery"
  region = var.region

  snapshot_schedule_policy {
    schedule {
      daily_schedule {
        days_in_cycle = 1
        start_time    = "03:00"
      }
    }

    retention_policy {
      max_retention_days    = 7
      on_source_disk_delete = "APPLY_RETENTION_POLICY"
    }

    snapshot_properties {
      storage_locations = [var.region]
      labels            = { platform = "shared-k3s" }
    }
  }
}

resource "google_compute_disk_resource_policy_attachment" "node" {
  name = google_compute_resource_policy.node_snapshots.name
  disk = google_compute_disk.node.name
  zone = local.zone
}
