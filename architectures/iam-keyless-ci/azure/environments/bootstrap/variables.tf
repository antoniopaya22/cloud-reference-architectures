variable "subscription_id" {
  description = "The only subscription this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "westeurope"
}

variable "project" {
  description = "Short project name."
  type        = string
  default     = "acme"
}

variable "repository" {
  description = "Repository that owns this stack, recorded in the tags."
  type        = string
  default     = "github.com/acme/infra"
}

variable "github_owner" {
  description = "Owner of the repository whose workflows get the CI identities."
  type        = string
}

variable "github_repository" {
  description = "Repository name (without the owner) whose workflows get the CI identities."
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

variable "apply_scope" {
  description = "Where the apply identity deploys: ideally a workload subscription other than this one."
  type        = string
}

variable "apply_assignable_roles" {
  description = "Roles that apply may grant to the managed identities of application stacks."
  type        = list(string)
  default     = []
}

variable "allowed_ip_ranges" {
  description = "Public IP ranges allowed to reach the state account (empty: any, Entra ID still required)."
  type        = list(string)
  default     = []
}

variable "log_analytics_workspace_id" {
  description = "Central Log Analytics workspace for state access logs (empty: none)."
  type        = string
  default     = ""
}

variable "lock_bootstrap_resources" {
  description = "Keep the delete and read-only locks; set false only to change identities or destroy."
  type        = bool
  default     = true
}
