locals {
  uchiva_identity_project = "vhonta-uchiva-auth"
  uchiva_auth_domain      = "auth.uchiva.vhonta.dev"
  uchiva_auth_domains = [
    "uchiva.vhonta.dev",
    "${local.uchiva_identity_project}.firebaseapp.com",
    local.uchiva_auth_domain,
  ]
}

resource "google_project" "uchiva_identity" {
  provider            = google.identity_setup
  name                = "Uchiva Authentication"
  project_id          = local.uchiva_identity_project
  billing_account     = var.billing_account
  auto_create_network = false
  deletion_policy     = "PREVENT"
  labels              = { firebase = "enabled" }

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = local.uchiva_identity_project != var.project_id
      error_message = "Application identity must use a separate project."
    }
  }
}

resource "google_project_service" "uchiva_identity" {
  provider = google.identity_setup
  for_each = toset([
    "cloudbilling.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "firebase.googleapis.com",
    "firebasehosting.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "identitytoolkit.googleapis.com",
    "securetoken.googleapis.com",
    "serviceusage.googleapis.com",
  ])

  project            = google_project.uchiva_identity.project_id
  service            = each.key
  disable_on_destroy = false
}

resource "google_firebase_project" "uchiva" {
  provider = google-beta.application_identity
  project  = google_project.uchiva_identity.project_id

  lifecycle { prevent_destroy = true }
  depends_on = [google_project_service.uchiva_identity]
}

resource "google_identity_platform_config" "uchiva" {
  provider           = google-beta.application_identity
  project            = google_firebase_project.uchiva.project
  authorized_domains = local.uchiva_auth_domains

  sign_in {
    allow_duplicate_emails = false
    anonymous { enabled = false }
    email { enabled = false }
    phone_number { enabled = false }
  }

  mfa { state = "DISABLED" }
  multi_tenant { allow_tenants = false }

  lifecycle { prevent_destroy = true }
}

resource "google_firebase_web_app" "uchiva" {
  provider        = google-beta.application_identity
  project         = google_firebase_project.uchiva.project
  display_name    = "Uchiva Web"
  deletion_policy = "PREVENT"
  lifecycle { prevent_destroy = true }
}

# Firebase already provisioned the default site when the project was enrolled.
# Adopt it for the reserved authentication endpoints without deploying app assets.
import {
  to = google_project_service.uchiva_identity["firebasehosting.googleapis.com"]
  id = "${local.uchiva_identity_project}/firebasehosting.googleapis.com"
}

import {
  to = google_firebase_hosting_site.uchiva_auth
  id = "projects/${local.uchiva_identity_project}/sites/${local.uchiva_identity_project}"
}

resource "google_firebase_hosting_site" "uchiva_auth" {
  provider        = google-beta.application_identity
  project         = google_firebase_project.uchiva.project
  site_id         = local.uchiva_identity_project
  deletion_policy = "PREVENT"

  lifecycle { prevent_destroy = true }
  depends_on = [google_project_service.uchiva_identity]
}

resource "google_firebase_hosting_custom_domain" "uchiva_auth" {
  provider              = google-beta.application_identity
  project               = google_firebase_project.uchiva.project
  site_id               = google_firebase_hosting_site.uchiva_auth.site_id
  custom_domain         = local.uchiva_auth_domain
  wait_dns_verification = false # The owner publishes the required Cloudflare DNS records separately.
  deletion_policy       = "PREVENT"

  lifecycle { prevent_destroy = true }
}

resource "google_firebase_android_app" "uchiva" {
  provider        = google-beta.application_identity
  project         = google_firebase_project.uchiva.project
  display_name    = "Uchiva Android"
  package_name    = "dev.vhonta.uchiva"
  deletion_policy = "PREVENT"

  # Verified from the debug and sideloaded release APKs and the owner's
  # classical and post-quantum Play App Signing certificates. Also include
  # the verified signer of the APK installed by Google Play.
  sha1_hashes = [
    "23e7d6b84131fa5d321e60764717a95b7ee9ab95",
    "ca01dc30628cb1b464cbc466fed3c387135e9bef",
    "a3eba28d03b4f431bf37c92b1c85f10bfa156c58",
    "9f0f30dcb4330d41d31818c6d7401a5c289bf821",
    "b3957e74e09b593f6759ac5d784590f684576994",
  ]
  sha256_hashes = [
    "49f884b228650a6beca0948d70178cdb2d237a3bfe1702889968106346c18d0b",
    "2280190d2ae85e57e590131316e4c4d258e49158b45d9cbac612c1dfe7a84031",
    "5cb05dda56238ea83a0eb49e228f553cbf6f05b8d15d8fa947a322a5c0cde49e",
    "0da823df29276cbedd23ba0669bf0493ab9a6f436a7742b2b1f9f5b77a4240b7",
    "4df3f28c2abf6cd78ea5bde6a5f27dc864e177259764babd232fdc5ef8da86bd",
  ]

  lifecycle { prevent_destroy = true }
}

resource "google_firebase_apple_app" "uchiva" {
  provider        = google-beta.application_identity
  project         = google_firebase_project.uchiva.project
  display_name    = "Uchiva iPhone"
  bundle_id       = "dev.vhonta.uchiva.ios"
  team_id         = "UA256Y6TB4"
  deletion_policy = "PREVENT"
  lifecycle { prevent_destroy = true }
}

# Only the previously enrolled Uchiva runtime subject may impersonate this
# service account. It has user lifecycle permissions in the identity project.
resource "google_service_account" "uchiva_identity_runtime" {
  provider        = google-beta.application_identity
  project         = google_firebase_project.uchiva.project
  account_id      = "uchiva-identity-runtime"
  display_name    = "Uchiva identity runtime"
  deletion_policy = "PREVENT"

  depends_on = [google_project_service.uchiva_identity]
}

resource "google_project_iam_custom_role" "uchiva_identity_lifecycle" {
  provider = google-beta.application_identity
  project  = google_firebase_project.uchiva.project
  role_id  = "uchivaUserLifecycle"
  title    = "Uchiva user lifecycle"
  permissions = [
    "firebaseauth.users.create",
    "firebaseauth.users.get",
    "firebaseauth.users.update",
    "firebaseauth.users.delete",
  ]
}

resource "google_project_iam_member" "uchiva_identity_runtime" {
  provider = google-beta.application_identity
  project  = google_firebase_project.uchiva.project
  role     = google_project_iam_custom_role.uchiva_identity_lifecycle.name
  member   = google_service_account.uchiva_identity_runtime.member
}

resource "google_service_account_iam_member" "uchiva_identity_runtime" {
  provider           = google-beta.application_identity
  service_account_id = google_service_account.uchiva_identity_runtime.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "${local.workload_principal}system:serviceaccount:uchiva:runtime"

  lifecycle {
    precondition {
      condition     = contains(local.workload_subjects, "system:serviceaccount:uchiva:runtime")
      error_message = "The Uchiva runtime workload identity must be enrolled in data services."
    }
  }
}

output "uchiva_identity_contract" {
  description = "Non-secret Uchiva authentication and dedicated server identity configuration."
  value = {
    project_id         = google_firebase_project.uchiva.project
    issuer             = "https://securetoken.google.com/${google_firebase_project.uchiva.project}"
    audience           = google_firebase_project.uchiva.project
    authorized_domains = local.uchiva_auth_domains
    auth_domain        = local.uchiva_auth_domain
    provider_redirect  = "https://${local.uchiva_auth_domain}/__/auth/handler"
    web_app_id         = google_firebase_web_app.uchiva.app_id
    android_app_id     = google_firebase_android_app.uchiva.app_id
    apple_app_id       = google_firebase_apple_app.uchiva.app_id
    server_account     = google_service_account.uchiva_identity_runtime.email
    workload_audience  = local.workload_audience
    impersonation_url  = "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/${google_service_account.uchiva_identity_runtime.email}:generateAccessToken"
  }
}

output "uchiva_auth_domain_dns_updates" {
  description = "Firebase Hosting DNS records required for the dedicated Uchiva authentication hostname."
  value       = google_firebase_hosting_custom_domain.uchiva_auth.required_dns_updates
}
