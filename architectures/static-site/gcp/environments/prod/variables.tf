variable "gcp_project_id" {
  description = "Google Cloud project this root deploys into."
  type        = string
}

variable "region" {
  description = "Region for the buckets and the form function (the load balancer and Cloud CDN are global)."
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
  default     = "github-com-acme-static-site"
}

variable "live_release" {
  description = "Release the load balancer serves (releases/<id>/ in the site bucket). CI passes it on every deploy: -var live_release=<id>."
  type        = string
  default     = "initial"
}

variable "assets_path" {
  description = "Path of the content-hashed assets your generator emits (/assets/, /_astro/ …)."
  type        = string
  default     = "/assets/"
}

variable "domain" {
  description = "Public host name for the managed certificate. Required in production: no plain HTTP."
  type        = string

  validation {
    condition     = var.domain != ""
    error_message = "prod needs a domain so the load balancer serves HTTPS."
  }
}
