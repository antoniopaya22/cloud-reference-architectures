variable "project" {
  description = "Short project name, used as the first part of every resource name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 lowercase letters, digits or hyphens and start with a letter."
  }
}

# ---------------------------------------------------------------------------
# The GitHub repository whose workflows may use the CI roles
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
  description = "The only branch from which the apply role can be used."
  type        = string
  default     = "main"
}

variable "plan_workflow" {
  description = "Path of the workflow file that may use the plan role."
  type        = string
  default     = ".github/workflows/plan.yml"

  validation {
    condition     = can(regex("^\\.github/workflows/[A-Za-z0-9._-]+\\.ya?ml$", var.plan_workflow))
    error_message = "plan_workflow must be a file under .github/workflows/."
  }
}

variable "apply_workflow" {
  description = "Path of the workflow file that may use the apply role."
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

variable "create_oidc_provider" {
  description = "Create the GitHub OIDC provider. An account holds one per issuer URL: set false if another stack already created it."
  type        = bool
  default     = true
}

variable "plan_policy_arns" {
  description = "Managed policies for the plan role. ReadOnlyAccess lets terraform refresh every resource type."
  type        = list(string)
  default     = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]

  validation {
    condition     = alltrue([for arn in var.plan_policy_arns : can(regex("^arn:aws[a-z-]*:iam::(aws|[0-9]{12}):policy/", arn))])
    error_message = "plan_policy_arns must be IAM policy ARNs."
  }
}

variable "apply_policy_arns" {
  description = "Managed policies for the apply role. Whatever they grant is capped by the permissions boundary."
  type        = list(string)

  validation {
    condition     = length(var.apply_policy_arns) > 0 && alltrue([for arn in var.apply_policy_arns : can(regex("^arn:aws[a-z-]*:iam::(aws|[0-9]{12}):policy/", arn))])
    error_message = "apply_policy_arns must be a non-empty list of IAM policy ARNs."
  }
}

variable "require_boundary_on_new_roles" {
  description = "Roles and users the apply role creates must carry the same permissions boundary. Without it, apply can create an unbounded role and act through it."
  type        = bool
  default     = true
}

variable "session_duration_seconds" {
  description = "Maximum session length of both CI roles."
  type        = number
  default     = 3600

  validation {
    condition     = var.session_duration_seconds >= 900 && var.session_duration_seconds <= 43200
    error_message = "session_duration_seconds must be between 900 and 43200."
  }
}

# ---------------------------------------------------------------------------
# State bucket
# ---------------------------------------------------------------------------

variable "state_bucket_name" {
  description = "Name of the state bucket. Empty derives <project>-tfstate-<account>-<region>, which is globally unique."
  type        = string
  default     = ""
}

variable "noncurrent_version_days" {
  description = "Days an overwritten state version is kept before it expires."
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_version_days >= 7
    error_message = "Keep old state versions at least 7 days."
  }
}

variable "object_lock_enabled" {
  description = "Enable S3 Object Lock (GOVERNANCE mode) on the state bucket. Can only be chosen when the bucket is created."
  type        = bool
  default     = false
}

variable "object_lock_retention_days" {
  description = "Default retention of every state version when object lock is enabled. Must be shorter than noncurrent_version_days."
  type        = number
  default     = 14

  validation {
    condition     = var.object_lock_retention_days >= 1 && var.object_lock_retention_days < var.noncurrent_version_days
    error_message = "object_lock_retention_days must be at least 1 and shorter than noncurrent_version_days."
  }
}
