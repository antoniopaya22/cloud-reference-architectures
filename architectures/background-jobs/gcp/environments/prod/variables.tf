variable "gcp_project_id" {
  description = "The GCP project this root deploys into."
  type        = string
}

variable "region" {
  description = "GCP region."
  type        = string
  default     = "europe-west1"
}

variable "project" {
  description = "Short project name."
  type        = string
  default     = "acme"
}

variable "repository" {
  description = "Repository that owns this stack, recorded in the labels (lowercase, no dots or slashes)."
  type        = string
  default     = "github-com-acme-background-jobs"

  validation {
    condition     = can(regex("^[a-z0-9_-]{0,63}$", var.repository))
    error_message = "repository must be a valid label value: lowercase letters, digits, hyphens or underscores."
  }
}

variable "alert_email" {
  description = "Address that receives the queue alerts (oldest job age, dead letters). Null leaves the policies without a channel."
  type        = string
  default     = null
}

variable "api_invoker_members" {
  description = "IAM members allowed to call the producer API (e.g. serviceAccount:frontend@<project>.iam.gserviceaccount.com)."
  type        = list(string)
  default     = []
}
