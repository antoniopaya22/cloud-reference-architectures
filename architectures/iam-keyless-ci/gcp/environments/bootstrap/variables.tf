variable "gcp_project_id" {
  description = "The bootstrap project: state bucket, workload identity pool and CI service accounts live here."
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
  default     = "github-com-acme-infra"

  validation {
    condition     = can(regex("^[a-z0-9_-]{0,63}$", var.repository))
    error_message = "repository must be a valid label value: lowercase letters, digits, hyphens or underscores."
  }
}

variable "github_owner" {
  description = "Owner of the repository whose workflows get the CI service accounts."
  type        = string
}

variable "github_repository" {
  description = "Repository name (without the owner) whose workflows get the CI service accounts."
  type        = string
}

variable "github_owner_id" {
  description = "Numeric owner ID: gh api orgs/<owner> --jq .id (users/<owner> for a personal account)."
  type        = string
}

variable "github_repository_id" {
  description = "Numeric repository ID: gh api repos/<owner>/<repo> --jq .id"
  type        = string
}

variable "workload_project_ids" {
  description = "Projects that application stacks deploy into (not the bootstrap project)."
  type        = list(string)
}

variable "apply_roles" {
  description = "Roles of the apply service account in each workload project."
  type        = list(string)
  default     = ["roles/editor"]
}

variable "enable_deny_policy" {
  description = "Attach the IAM deny policy to the bootstrap project (needs roles/iam.denyAdmin on the organisation)."
  type        = bool
  default     = false
}

variable "state_location" {
  description = "Location of the state bucket (multi-region or region)."
  type        = string
  default     = "EU"
}

variable "kms_key_name" {
  description = "Optional Cloud KMS key for the state bucket (CMEK)."
  type        = string
  default     = ""
}
