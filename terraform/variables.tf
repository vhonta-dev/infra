variable "project_id" {
  description = "The ID of the shared Google Cloud infrastructure project."
  type        = string
}

variable "region" {
  description = "Default region for shared infrastructure."
  type        = string
  default     = "europe-central2"
}
