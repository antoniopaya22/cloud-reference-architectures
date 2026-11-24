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
  default     = "github-com-acme-event-driven"
}

variable "db_admin_iam_users" {
  description = "Google user e-mails that get an IAM database login with cloudsqlsuperuser (to apply db/schema.sql)."
  type        = list(string)
  default     = []
}

variable "orders_invokers" {
  description = "IAM members allowed to call the orders function, e.g. user:dev@example.com."
  type        = list(string)
  default     = []
}

variable "relay_image" {
  description = "Relay job image for the first deployment; `gcloud run jobs deploy --source` deploys later ones."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/job:latest"
}

variable "email_sender" {
  description = "From address for SendGrid; empty logs instead of sending. Add the API key secret version first."
  type        = string
  default     = ""
}

variable "alert_email" {
  description = "E-mail for dead-letter, lag and relay alerts. Empty: policies without a notification channel."
  type        = string
  default     = ""
}
