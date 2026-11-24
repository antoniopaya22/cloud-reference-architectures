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

variable "max_upload_mb" {
  description = "Largest file a presigned POST accepts; S3 rejects anything bigger (content-length-range)."
  type        = number
  default     = 20

  validation {
    condition     = var.max_upload_mb >= 1 && var.max_upload_mb <= 500
    error_message = "max_upload_mb must be between 1 and 500 (Textract accepts PDFs up to 500 MB asynchronously)."
  }
}

variable "upload_url_ttl_seconds" {
  description = "How long an upload URL stays valid. Keep it short: it is a bearer credential for one key."
  type        = number
  default     = 300

  validation {
    condition     = var.upload_url_ttl_seconds >= 60 && var.upload_url_ttl_seconds <= 3600
    error_message = "upload_url_ttl_seconds must be between 60 and 3600."
  }
}

variable "pending_expiry_hours" {
  description = "Records still `pending` (URL issued, nothing uploaded) are removed by DynamoDB TTL after this."
  type        = number
  default     = 24
}

variable "original_retention_days" {
  description = "Days an uploaded original is kept under incoming/ (the extracted text stays in the table)."
  type        = number
  default     = 30
}

variable "quarantine_retention_days" {
  description = "Days infected, unsupported or unscanned objects are kept (unreadable) before deletion."
  type        = number
  default     = 7

  validation {
    condition     = var.quarantine_retention_days >= 1 && var.quarantine_retention_days <= var.original_retention_days
    error_message = "quarantine_retention_days must be at least 1 and not longer than original_retention_days (S3 applies the shorter expiration)."
  }
}

variable "max_text_chars" {
  description = "Extracted text kept per file in the table (DynamoDB items are limited to 400 KB)."
  type        = number
  default     = 30000

  validation {
    condition     = var.max_text_chars >= 1000 && var.max_text_chars <= 100000
    error_message = "max_text_chars must be between 1000 and 100000."
  }
}

variable "processor_memory_mb" {
  description = "Memory for the processor function. CPU scales with it."
  type        = number
  default     = 512
}

variable "processor_max_concurrency" {
  description = "Concurrent processor executions (reserved concurrency and SQS maximum concurrency). Size it to your Textract TPS quota."
  type        = number
  default     = 5

  validation {
    condition     = var.processor_max_concurrency >= 2 && var.processor_max_concurrency <= 1000
    error_message = "processor_max_concurrency must be between 2 and 1000 (SQS event sources need at least 2)."
  }
}

variable "api_reserved_concurrency" {
  description = "Upper bound of concurrent API executions; protects the table and the bill."
  type        = number
  default     = 10
}

variable "throttle_rate_limit" {
  description = "Steady-state requests per second allowed by the API stage."
  type        = number
  default     = 20
}

variable "throttle_burst_limit" {
  description = "Burst requests allowed by the API stage."
  type        = number
  default     = 40
}

variable "jwt_issuer" {
  description = "OIDC issuer URL. When set, every route requires a JWT from it and the tenant prefix comes from its claims. Null leaves the API open with one shared 'public' tenant."
  type        = string
  default     = null

  validation {
    condition     = var.jwt_issuer == null || startswith(coalesce(var.jwt_issuer, "x"), "https://")
    error_message = "jwt_issuer must be an https:// URL."
  }
}

variable "jwt_audience" {
  description = "Accepted audiences of the JWT (client ids or API identifiers)."
  type        = list(string)
  default     = []
}

variable "jwt_tenant_claim" {
  description = "JWT claim used as the per-tenant key prefix (sub = per user; use a tenant/org claim for per-tenant)."
  type        = string
  default     = "sub"
}

variable "cors_allowed_origins" {
  description = "Browser origins allowed to call the API and to post files to the bucket. Empty disables CORS."
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  description = "Retention of function and access logs."
  type        = number
  default     = 30
}

variable "queue_age_alarm_seconds" {
  description = "Alarm when the oldest message waiting for the processor is older than this."
  type        = number
  default     = 900
}

variable "alarm_email" {
  description = "E-mail address subscribed to the alerts topic (confirm the subscription). Null subscribes nobody."
  type        = string
  default     = null
}

variable "deletion_protection" {
  description = "Protect the table from deletion and keep the bucket from being destroyed with objects. Turn on in production."
  type        = bool
  default     = false
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary attached to every role this stack creates. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
