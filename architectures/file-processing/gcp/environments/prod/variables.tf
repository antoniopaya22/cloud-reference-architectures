variable "gcp_project_id" {
  description = "The GCP project this root deploys into."
  type        = string
}

variable "region" {
  description = "GCP region."
  type        = string
  default     = "europe-west1"
}

variable "documentai_location" {
  description = "Document AI multi-region that contains the region: eu or us."
  type        = string
  default     = "eu"
}

variable "project" {
  description = "Short project name."
  type        = string
  default     = "acme"
}

variable "repository" {
  description = "Repository that owns this stack, recorded in the labels (lowercase, no dots or slashes)."
  type        = string
  default     = "github-com-acme-file-processing"

  validation {
    condition     = can(regex("^[a-z0-9_-]{0,63}$", var.repository))
    error_message = "repository must be a valid label value: lowercase letters, digits, hyphens or underscores."
  }
}

variable "scanner_image" {
  description = "ClamAV scanner image built from GoogleCloudPlatform/docker-clamav-malware-scanner (see the platform README)."
  type        = string
}

variable "api_invokers" {
  description = "Principals allowed to call the API, e.g. group:uploaders@example.com or your front end's service account."
  type        = list(string)
  default     = []
}

variable "cors_allowed_origins" {
  description = "Browser origins of your front end (API calls and direct uploads)."
  type        = list(string)
  default     = []
}

variable "alert_email" {
  description = "Address for alert notifications. Null creates the alert policies without a channel."
  type        = string
  default     = null
}
