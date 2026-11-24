variable "aws_account_id" {
  description = "The only account this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "region" {
  description = "AWS region of the state bucket and key."
  type        = string
  default     = "eu-west-1"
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
  description = "Owner of the repository whose workflows get the CI roles."
  type        = string
}

variable "github_repository" {
  description = "Repository name (without the owner) whose workflows get the CI roles."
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

variable "create_oidc_provider" {
  description = "Set false when the account already has the token.actions.githubusercontent.com provider."
  type        = bool
  default     = true
}

variable "apply_policy_arns" {
  description = "Managed policies for the apply role, capped by its permissions boundary."
  type        = list(string)
}

variable "object_lock_enabled" {
  description = "Create the state bucket with S3 Object Lock (decided once, at creation)."
  type        = bool
  default     = false
}
