variable "aws_account_id" {
  description = "The only account this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "region" {
  description = "AWS region. Check that the chat and embedding models are offered there (or through the inference profile)."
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
  default     = "github.com/acme/ai-rag"
}

variable "jwt_issuer" {
  description = "OIDC issuer URL of your identity provider."
  type        = string
}

variable "jwt_audience" {
  description = "Accepted audiences (client ids) of the access token."
  type        = list(string)
}

variable "jwt_groups_claim" {
  description = "Token claim that lists the caller's groups."
  type        = string
  default     = "groups"
}

variable "chat_model_id" {
  description = "Bedrock foundation model that writes the answers."
  type        = string
  default     = "anthropic.claude-opus-5-5"
}

variable "chat_inference_profile_prefix" {
  description = "Cross-region inference profile prefix (eu, us, apac, global) or null."
  type        = string
  default     = "eu"
}

variable "orchestrator_image_tag" {
  description = "Orchestrator image tag in the stack's ECR repository."
  type        = string
  default     = "0.1.0"
}

variable "ingest_image_tag" {
  description = "Ingestion image tag in the stack's ECR repository."
  type        = string
  default     = "0.1.0"
}

variable "create_ecr_public_cache_rule" {
  description = "Create the account-wide ECR Public pull-through cache rule. Set false if another stack already created it."
  type        = bool
  default     = true
}

variable "log_prompts" {
  description = "Opt-in recording of prompts and answers (privacy: off by default)."
  type        = bool
  default     = false
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary passed to the stack. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
