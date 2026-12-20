variable "project_id" {
  description = "The existing shared infrastructure project ID."
  type        = string
}

variable "project_number" {
  description = "The verified numeric ID of the infrastructure project."
  type        = string
  validation {
    condition     = can(regex("^[0-9]+$", var.project_number))
    error_message = "Provide the numeric project number."
  }
}

variable "region" {
  description = "Region for platform governance buckets."
  type        = string
  default     = "europe-central2"
}

variable "billing_account" {
  description = "The existing paid-projects billing account ID, without the billingAccounts/ prefix."
  type        = string
}

variable "state_bucket" {
  description = "The existing private state bucket to adopt."
  type        = string
}

variable "diagnostics_bucket" {
  description = "A globally unique name for the private diagnostics bucket."
  type        = string
}

variable "existing_budget_ids" {
  description = "Existing budget IDs by key, or null for a verified absent budget."
  type = object({
    paid_projects = string
    platform      = string
  })
}

variable "bootstrap_maintainers" {
  description = "Individual Google user IAM principals approved to administer bootstrap resources."
  type        = set(string)
  validation {
    condition     = length(var.bootstrap_maintainers) > 0 && alltrue([for member in var.bootstrap_maintainers : startswith(member, "user:")])
    error_message = "Provide at least one individual user: principal."
  }
}

variable "github_repository_id" {
  description = "Immutable numeric GitHub infrastructure repository ID."
  type        = string
  validation {
    condition     = can(regex("^[0-9]+$", var.github_repository_id))
    error_message = "Provide the numeric repository ID."
  }
}

variable "github_owner_id" {
  description = "Immutable numeric GitHub organization ID."
  type        = string
  validation {
    condition     = can(regex("^[0-9]+$", var.github_owner_id))
    error_message = "Provide the numeric organization ID."
  }
}

variable "logging_default_bucket_location" {
  description = "Verified location of the existing Cloud Logging _Default bucket."
  type        = string
  default     = "global"
}
