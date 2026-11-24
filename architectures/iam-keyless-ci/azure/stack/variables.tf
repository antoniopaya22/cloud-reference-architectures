variable "project" {
  description = "Short project name, used as the first part of every resource name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 lowercase letters, digits or hyphens and start with a letter."
  }
}

variable "location" {
  description = "Azure region of the state account and the CI identities."
  type        = string
  default     = "westeurope"
}

variable "tags" {
  description = "Tags applied to every taggable resource (project, environment, managed-by, repository, case)."
  type        = map(string)
  default     = {}
}

# ---------------------------------------------------------------------------
# The GitHub repository whose workflows may use the CI identities
# ---------------------------------------------------------------------------

variable "github_owner" {
  description = "GitHub organisation or user that owns the repository (e.g. acme)."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9-]{0,38}$", var.github_owner))
    error_message = "github_owner must be a GitHub organisation or user name."
  }
}

variable "github_repository" {
  description = "Repository name without the owner (e.g. infra)."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]{1,100}$", var.github_repository))
    error_message = "github_repository must be a repository name without the owner."
  }
}

variable "github_owner_id" {
  description = "Numeric ID of the owner (gh api orgs/<owner> --jq .id). Part of the immutable subject."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{1,20}$", var.github_owner_id))
    error_message = "github_owner_id must be the numeric owner ID."
  }
}

variable "github_repository_id" {
  description = "Numeric ID of the repository (gh api repos/<owner>/<repo> --jq .id). Part of the immutable subject."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{1,20}$", var.github_repository_id))
    error_message = "github_repository_id must be the numeric repository ID."
  }
}

variable "github_immutable_subject" {
  description = "The repository emits GitHub's immutable subject (repo:<owner>@<id>/<repo>@<id>:…). Default for repositories created, renamed or transferred after 2026-07-15; older ones opt in. Keep it on: a name-only subject can be recycled by a new repository with the same name."
  type        = bool
  default     = true
}

variable "github_environment" {
  description = "GitHub environment that the apply job declares. Protect it: deployment branches = main only, required reviewers."
  type        = string
  default     = "production"

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]{1,255}$", var.github_environment))
    error_message = "github_environment must be a GitHub environment name without spaces."
  }
}

# ---------------------------------------------------------------------------
# Permissions
# ---------------------------------------------------------------------------

variable "plan_scope" {
  description = "Scope where the plan identity reads (subscription or resource group ID). Empty means the current subscription."
  type        = string
  default     = ""

  validation {
    condition     = var.plan_scope == "" || can(regex("^/subscriptions/[0-9a-fA-F-]{36}(/resourceGroups/[^/]+)?$", var.plan_scope))
    error_message = "plan_scope must be a subscription or resource group ID."
  }
}

variable "plan_roles" {
  description = "Roles of the plan identity at plan_scope."
  type        = list(string)
  default     = ["Reader"]
}

variable "apply_scope" {
  description = "Scope where the apply identity deploys (subscription or resource group ID). Keep the bootstrap resource group outside it: ideally a different subscription."
  type        = string

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]{36}(/resourceGroups/[^/]+)?$", var.apply_scope))
    error_message = "apply_scope must be a subscription or resource group ID."
  }
}

variable "apply_roles" {
  description = "Roles of the apply identity at apply_scope. Roles that can write role assignments or locks are refused: use apply_assignable_roles."
  type        = list(string)
  default     = ["Contributor"]

  validation {
    condition     = length(setintersection(toset(var.apply_roles), toset(["Owner", "User Access Administrator", "Role Based Access Control Administrator"]))) == 0
    error_message = "apply_roles must not contain Owner, User Access Administrator or Role Based Access Control Administrator."
  }
}

variable "apply_assignable_roles" {
  description = "Roles that apply may grant to the workload identities it creates (constrained delegation). Empty: apply cannot create role assignments."
  type        = list(string)
  default     = []

  validation {
    condition     = length(setintersection(toset(var.apply_assignable_roles), toset(["Owner", "User Access Administrator", "Role Based Access Control Administrator", "Contributor"]))) == 0
    error_message = "apply_assignable_roles must only hold data or narrow roles, never Owner, Contributor or role-assignment roles."
  }
}

variable "lock_bootstrap_resources" {
  description = "CanNotDelete lock on the resource group and ReadOnly locks on the CI identities. Contributor cannot remove locks. Set false only to change or destroy this stack."
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# State storage
# ---------------------------------------------------------------------------

variable "state_storage_account_name" {
  description = "Name of the state storage account. Empty derives one from the project and the subscription (globally unique, 3-24 lowercase letters and digits)."
  type        = string
  default     = ""

  validation {
    condition     = var.state_storage_account_name == "" || can(regex("^[a-z0-9]{3,24}$", var.state_storage_account_name))
    error_message = "state_storage_account_name must be 3-24 lowercase letters and digits."
  }
}

variable "state_replication_type" {
  description = "Replication of the state account. GZRS survives a zone outage and keeps a copy in the paired region; state is a few kilobytes, so the extra cost is negligible."
  type        = string
  default     = "GZRS"

  validation {
    condition     = contains(["ZRS", "GRS", "RAGRS", "GZRS", "RAGZRS"], var.state_replication_type)
    error_message = "Use a zone- or geo-redundant replication type for state."
  }
}

variable "soft_delete_days" {
  description = "Days a deleted state blob or container can be restored."
  type        = number
  default     = 30

  validation {
    condition     = var.soft_delete_days >= 7 && var.soft_delete_days <= 365
    error_message = "soft_delete_days must be between 7 and 365."
  }
}

variable "noncurrent_version_days" {
  description = "Days an overwritten state version is kept before it is deleted."
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_version_days >= 7
    error_message = "Keep old state versions at least 7 days."
  }
}

variable "grant_deployer_state_access" {
  description = "Give the person applying this stack Storage Blob Data Contributor on the bootstrap state container."
  type        = bool
  default     = true
}

variable "log_analytics_workspace_id" {
  description = "Log Analytics workspace that receives the blob read/write/delete logs of the state account. Empty disables them."
  type        = string
  default     = ""
}

variable "allowed_ip_ranges" {
  description = "Public IP ranges allowed to reach the state account. Empty leaves the public endpoint open (GitHub-hosted runners have no fixed IPs); access is Entra ID only either way."
  type        = list(string)
  default     = []
}
