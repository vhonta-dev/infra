output "workload_identity_provider" {
  description = "Set GCP_WORKLOAD_IDENTITY_PROVIDER in both GitHub environments."
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "deployment_service_accounts" {
  description = "Set GCP_SERVICE_ACCOUNT for the corresponding GitHub environment."
  value       = { for environment, account in google_service_account.deployment : environment => account.email }
}
