variable "gcp_project_id" {
  description = "Google Cloud project this root deploys into."
  type        = string
}

variable "region" {
  description = "Region for Cloud Run, Cloud SQL, Memorystore and the SPA bucket."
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
  default     = "github-com-acme-web-app"
}

variable "api_image" {
  description = "API image for the first deployment; CI deploys later ones."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "db_admin_iam_users" {
  description = "Google user e-mails that get an IAM database login with cloudsqlsuperuser."
  type        = list(string)
  default     = []
}

variable "domain" {
  description = "Public host name for the managed certificate. Required in production: no plain HTTP."
  type        = string

  validation {
    condition     = var.domain != ""
    error_message = "prod needs a domain so the load balancer serves HTTPS."
  }
}
