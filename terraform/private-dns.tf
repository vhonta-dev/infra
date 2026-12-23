variable "private_dns" {
  description = "Approved private DNS suffix and A records, supplied through protected deployment inputs. Record keys are opaque stable identifiers."
  type = object({
    zone = string
    records = map(object({
      name    = string
      address = string
    }))
  })
  sensitive = true
  nullable  = false

  validation {
    condition = (
      length(var.private_dns.zone) <= 254 &&
      can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.){2,}$", var.private_dns.zone)) &&
      length(var.private_dns.records) > 0 &&
      length(distinct([for record in values(var.private_dns.records) : record.name])) == length(var.private_dns.records) &&
      alltrue([
        for key, record in var.private_dns.records :
        can(regex("^record-[0-9]+$", key)) &&
        length(record.name) <= 254 &&
        can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.){2,}$", record.name)) &&
        endswith(record.name, ".${var.private_dns.zone}") &&
        can(cidrnetmask("${record.address}/32"))
      ])
    )
    error_message = "Provide a fully qualified private zone, unique A records within that zone, IPv4 addresses and stable opaque record identifiers."
  }
}

resource "google_dns_managed_zone" "private_infrastructure" {
  name        = "private-infrastructure"
  dns_name    = var.private_dns.zone
  description = "Private infrastructure service discovery"
  visibility  = "private"

  private_visibility_config {
    networks {
      network_url = google_compute_network.cluster.id
    }
  }
}

resource "google_dns_record_set" "private_infrastructure" {
  for_each = nonsensitive(toset(keys(var.private_dns.records)))

  managed_zone = google_dns_managed_zone.private_infrastructure.name
  name         = var.private_dns.records[each.key].name
  type         = "A"
  ttl          = 60
  rrdatas      = [var.private_dns.records[each.key].address]
}
