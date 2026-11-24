variable "project" {
  description = "Short project name, used as the first part of every resource name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 lowercase letters, digits or hyphens and start with a letter."
  }
}

# ---------------------------------------------------------------------------
# The GitHub repository whose workflows may use the CI service accounts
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
  description = "Numeric ID of the owner (gh api orgs/<owner> --jq .id). Survives renames; a recreated owner with the same name gets a new ID."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{1,20}$", var.github_owner_id))
    error_message = "github_owner_id must be the numeric owner ID."
  }
}

variable "github_repository_id" {
  description = "Numeric ID of the repository (gh api repos/<owner>/<repo> --jq .id)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{1,20}$", var.github_repository_id))
    error_message = "github_repository_id must be the numeric repository ID."
  }
}

variable "github_immutable_subject" {
  description = "The repository emits GitHub's immutable subject (repo:<owner>@<id>/<repo>@<id>:…). Default for repositories created, renamed or transferred after 2026-07-15; older ones opt in."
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

variable "protected_branch" {
  description = "The only branch from which the apply service account can be used."
  type        = string
  default     = "main"
}

variable "plan_workflow" {
  description = "Path of the workflow file that may use the plan service account."
  type        = string
  default     = ".github/workflows/plan.yml"

  validation {
    condition     = can(regex("^\\.github/workflows/[A-Za-z0-9._-]+\\.ya?ml$", var.plan_workflow))
    error_message = "plan_workflow must be a file under .github/workflows/."
  }
}

variable "apply_workflow" {
  description = "Path of the workflow file that may use the apply service account."
  type        = string
  default     = ".github/workflows/apply.yml"

  validation {
    condition     = can(regex("^\\.github/workflows/[A-Za-z0-9._-]+\\.ya?ml$", var.apply_workflow))
    error_message = "apply_workflow must be a file under .github/workflows/."
  }
}

# ---------------------------------------------------------------------------
# Permissions
# ---------------------------------------------------------------------------

variable "workload_project_ids" {
  description = "Projects that application stacks deploy into; plan and apply get their roles there. Keep the bootstrap project (the provider's project) out of this list."
  type        = list(string)

  validation {
    condition     = length(var.workload_project_ids) > 0 && alltrue([for p in var.workload_project_ids : can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", p))])
    error_message = "workload_project_ids must be a non-empty list of GCP project IDs."
  }
}

variable "plan_roles" {
  description = "Roles of the plan service account in each workload project."
  type        = list(string)
  default     = ["roles/viewer"]
}

variable "apply_roles" {
  description = "Roles of the apply service account in each workload project. roles/owner is refused: it could grant anything to anyone."
  type        = list(string)
  default     = ["roles/editor"]

  validation {
    condition     = !contains(var.apply_roles, "roles/owner")
    error_message = "Do not give the apply service account roles/owner; list the admin roles it needs instead."
  }
}

variable "enable_deny_policy" {
  description = "Attach an IAM deny policy to the bootstrap project that stops both CI service accounts from changing service accounts, the workload identity pool, the state bucket or project IAM there. Needs roles/iam.denyAdmin on the organisation."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# State bucket
# ---------------------------------------------------------------------------

variable "state_location" {
  description = "Location of the state bucket. A multi-region keeps state reachable through a regional outage."
  type        = string
  default     = "EU"
}

variable "state_bucket_name" {
  description = "Name of the state bucket. Empty derives <project>-tfstate-<suffix> (suffix from the GCP project ID, globally unique)."
  type        = string
  default     = ""
}

variable "kms_key_name" {
  description = "Cloud KMS key (projects/…/locations/…/keyRings/…/cryptoKeys/…) to encrypt state with (CMEK). Empty uses Google-managed keys. The key must be in the bucket's location."
  type        = string
  default     = ""

  validation {
    condition     = var.kms_key_name == "" || can(regex("^projects/[^/]+/locations/[^/]+/keyRings/[^/]+/cryptoKeys/[^/]+$", var.kms_key_name))
    error_message = "kms_key_name must be a full Cloud KMS key name."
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

variable "soft_delete_days" {
  description = "Days a deleted object can still be restored (GCS soft delete, 7-90)."
  type        = number
  default     = 30

  validation {
    condition     = var.soft_delete_days >= 7 && var.soft_delete_days <= 90
    error_message = "soft_delete_days must be between 7 and 90."
  }
}
