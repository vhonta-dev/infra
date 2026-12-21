provider "google" {
  project               = var.project_id
  region                = var.region
  billing_project       = var.project_id
  user_project_override = true
}

# Project creation and API enablement precede quota attribution to the new
# project. Subsequent Firebase and identity operations use that project's quota.
provider "google" {
  alias                 = "identity_setup"
  user_project_override = false
}

provider "google-beta" {
  alias                 = "application_identity"
  user_project_override = true
}
