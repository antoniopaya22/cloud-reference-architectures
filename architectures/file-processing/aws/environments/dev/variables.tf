variable "aws_account_id" {
  description = "The only account this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "region" {
  description = "AWS region (GuardDuty Malware Protection for S3 and Textract must be available in it)."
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
  default     = "github.com/acme/file-processing"
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary passed to the stack. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}

variable "cors_allowed_origins" {
  description = "Browser origins of your front end (API calls and direct uploads)."
  type        = list(string)
  default     = []
}

variable "alarm_email" {
  description = "E-mail address for alarms and malware alerts (confirm the subscription)."
  type        = string
  default     = null
}

variable "jwt_audience" {
  description = "Accepted JWT audiences."
  type        = list(string)
  default     = []
}

variable "jwt_tenant_claim" {
  description = "JWT claim used as the per-tenant key prefix."
  type        = string
  default     = "sub"
}

variable "jwt_issuer" {
  description = "OIDC issuer URL. Null leaves the dev API open with one shared \"public\" tenant."
  type        = string
  default     = null
}
