locals {
  registry_repositories = jsondecode(file("${path.module}/enrollment/registry.json"))
  validation_hostname   = "gitops-test.vhonta.dev."
}

resource "google_artifact_registry_repository" "application" {
  for_each               = local.registry_repositories
  location               = var.region
  repository_id          = each.key
  description            = "Private container artifacts for ${each.key}"
  format                 = "DOCKER"
  cleanup_policy_dry_run = !each.value.cleanup_enabled

  # Digest pins form the release identity. Tags use the API's default mutable
  # configuration so protection can be added to previously published digests.
  # Keep protected tags attached to their reviewed digest.

  cleanup_policies {
    id     = "delete-after-30-days"
    action = "DELETE"
    condition {
      tag_state  = "ANY"
      older_than = "2592000s"
    }
  }
  cleanup_policies {
    id     = "keep-approved-digests"
    action = "KEEP"
    condition {
      tag_state    = "TAGGED"
      tag_prefixes = ["active-", "rollback-"]
    }
  }
  cleanup_policies {
    id     = "keep-recent-versions"
    action = "KEEP"
    most_recent_versions {
      keep_count = 5
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_dns_managed_zone" "validation" {
  name        = "gitops-validation"
  dns_name    = local.validation_hostname
  description = "Delegated non-production GitOps validation hostname"
  visibility  = "public"
}

resource "google_dns_record_set" "validation" {
  managed_zone = google_dns_managed_zone.validation.name
  name         = local.validation_hostname
  type         = "A"
  ttl          = 300
  rrdatas      = [google_compute_address.ingress.address]
}

output "delivery_contract" {
  description = "Private operator inputs for registry and validation delegation."
  value = {
    registries             = { for app, repository in google_artifact_registry_repository.application : app => repository.registry_uri }
    validation_hostname    = local.validation_hostname
    validation_nameservers = google_dns_managed_zone.validation.name_servers
    ingress_ip             = google_compute_address.ingress.address
  }
}
