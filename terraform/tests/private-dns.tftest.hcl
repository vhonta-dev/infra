mock_provider "google" {}

variables {
  project_id = "synthetic-test-project"
  private_dns = {
    zone = "private.example.invalid."
    records = {
      record-1 = {
        name    = "service.private.example.invalid."
        address = "192.0.2.42"
      }
    }
  }
}

run "private_zone_and_exact_record" {
  command = plan

  assert {
    condition     = google_dns_managed_zone.private_infrastructure.visibility == "private"
    error_message = "The infrastructure DNS zone must be private."
  }

  assert {
    condition     = google_dns_managed_zone.private_infrastructure.dns_name == var.private_dns.zone
    error_message = "The zone must use the enrolled suffix."
  }

  assert {
    condition = (
      length(google_dns_record_set.private_infrastructure) == 1 &&
      google_dns_record_set.private_infrastructure["record-1"].name == var.private_dns.records["record-1"].name &&
      google_dns_record_set.private_infrastructure["record-1"].type == "A" &&
      one(google_dns_record_set.private_infrastructure["record-1"].rrdatas) == var.private_dns.records["record-1"].address
    )
    error_message = "Only the exact enrolled A record should be created."
  }
}

run "reject_outside_zone" {
  command = plan

  variables {
    private_dns = {
      zone = "private.example.invalid."
      records = {
        record-1 = {
          name    = "service.example.invalid."
          address = "192.0.2.42"
        }
      }
    }
  }

  expect_failures = [var.private_dns]
}
