variable "gcp_project_id" {
  description = "Google Cloud project this root deploys into."
  type        = string
}

variable "region" {
  description = "Region of every regional resource (and of the stack key)."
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
  default     = "github-com-acme-webhooks-integrations"

  validation {
    condition     = can(regex("^[a-z0-9_-]{0,63}$", var.repository))
    error_message = "repository must be a valid label value: lowercase letters, digits, hyphens or underscores."
  }
}

variable "webhook_providers" {
  description = "Webhook providers accepted on POST /webhooks/{provider}; each gets its own signing secret."
  type        = set(string)
  default     = ["example"]
}

variable "target_url" {
  description = "Third-party API (https://) the processor forwards events to. Empty: the processor only logs."
  type        = string
  default     = ""
}

variable "receiver_image" {
  description = "Receiver image for the first deployment; `gcloud run deploy --source src/receiver` deploys later ones."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "alert_email" {
  description = "E-mail for dead-letter, lag and receiver alerts. Empty: policies without a notification channel."
  type        = string
  default     = ""
}
