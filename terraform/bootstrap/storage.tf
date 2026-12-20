import {
  to = google_storage_bucket.state
  id = var.state_bucket
}

resource "google_storage_bucket" "state" {
  name                        = var.state_bucket
  project                     = var.project_id
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  deletion_policy             = "PREVENT"

  versioning {
    enabled = true
  }

  soft_delete_policy {
    retention_duration_seconds = 604800
  }

  encryption {
    customer_managed_encryption_enforcement_config {
      restriction_mode = "NotRestricted"
    }
    customer_supplied_encryption_enforcement_config {
      restriction_mode = "FullyRestricted"
    }
    google_managed_encryption_enforcement_config {
      restriction_mode = "NotRestricted"
    }
  }

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      with_state         = "ARCHIVED"
      num_newer_versions = 2
    }
  }

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      days_since_noncurrent_time = 7
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_storage_managed_folder" "platform" {
  bucket        = google_storage_bucket.state.name
  name          = "platform/"
  force_destroy = false

  lifecycle {
    prevent_destroy = true
  }
}

# The pre-existing bucket grants legacy access through basic project roles.
# Use named maintainers at bucket scope and separate IAM on platform/ so
# future project viewers cannot acquire state access through those grants.
data "google_iam_policy" "state" {
  binding {
    role    = "roles/storage.admin"
    members = var.bootstrap_maintainers
  }
}

resource "google_storage_bucket_iam_policy" "state" {
  bucket      = google_storage_bucket.state.name
  policy_data = data.google_iam_policy.state.policy_data
}

resource "google_storage_bucket" "diagnostics" {
  name                        = var.diagnostics_bucket
  project                     = var.project_id
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false

  versioning {
    enabled = false
  }

  soft_delete_policy {
    retention_duration_seconds = 0
  }

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age = 7
    }
  }

  depends_on = [google_project_service.governance]
}
