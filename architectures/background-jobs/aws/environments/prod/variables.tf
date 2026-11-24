variable "aws_account_id" {
  description = "The only account this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "region" {
  description = "AWS region."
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
  default     = "github.com/acme/background-jobs"
}

variable "alarm_email" {
  description = "Address subscribed to the alarm topic. Null leaves the topic without subscribers."
  type        = string
  default     = null
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary passed to the stack. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
