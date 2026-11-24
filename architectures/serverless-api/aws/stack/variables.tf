variable "project" {
  description = "Short project name, used as the first part of every resource name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 lowercase letters, digits or hyphens and start with a letter."
  }
}

variable "environment" {
  description = "Environment name (dev, prod …)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,9}$", var.environment))
    error_message = "environment must be 2-10 lowercase letters or digits."
  }
}

variable "lambda_memory_mb" {
  description = "Memory for the API function. CPU scales with it."
  type        = number
  default     = 256
}

variable "lambda_reserved_concurrency" {
  description = "Upper bound of concurrent executions; protects the table and the bill. -1 means unreserved."
  type        = number
  default     = 20
}

variable "throttle_rate_limit" {
  description = "Steady-state requests per second allowed by the API stage."
  type        = number
  default     = 50
}

variable "throttle_burst_limit" {
  description = "Burst requests allowed by the API stage."
  type        = number
  default     = 100
}

variable "log_retention_days" {
  description = "Retention of function and access logs."
  type        = number
  default     = 30
}

variable "deletion_protection" {
  description = "Protect the table from deletion. Turn on in production."
  type        = bool
  default     = false
}

variable "cors_allowed_origins" {
  description = "Origins allowed to call the API from a browser. Empty disables CORS."
  type        = list(string)
  default     = []
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary attached to every role this stack creates. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
