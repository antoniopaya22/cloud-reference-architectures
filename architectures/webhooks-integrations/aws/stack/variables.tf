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

# --- receiver --------------------------------------------------------------------

variable "webhook_providers" {
  description = "Providers allowed to call POST /webhooks/<provider>. Each gets its own route and signing secret."
  type        = set(string)
  default     = ["example"]

  validation {
    condition     = length(var.webhook_providers) > 0 && alltrue([for p in var.webhook_providers : can(regex("^[a-z][a-z0-9-]{1,30}$", p))])
    error_message = "webhook_providers needs at least one name of 2-31 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "signing_secret_version" {
  description = "Bump to write a new random value into every signing secret. Normally you replace the value with the provider-issued secret instead (see README)."
  type        = number
  default     = 1
}

variable "signature_tolerance_seconds" {
  description = "Maximum age (or clock skew) of webhook-timestamp. Older signed requests are replays and are rejected."
  type        = number
  default     = 300

  validation {
    condition     = var.signature_tolerance_seconds >= 30 && var.signature_tolerance_seconds <= 900
    error_message = "signature_tolerance_seconds must be between 30 and 900."
  }
}

variable "receiver_reserved_concurrency" {
  description = "Upper bound of concurrent receiver executions; protects the inbox, the queue and the bill from a flood."
  type        = number
  default     = 20
}

variable "receiver_memory_mb" {
  description = "Memory of the receiver function. CPU scales with it, and with it the HMAC and DynamoDB latency."
  type        = number
  default     = 256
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

# --- inbox, queue, processor ------------------------------------------------------

variable "inbox_retention_days" {
  description = "Days an event stays in the inbox before DynamoDB TTL deletes it. Keep it above the DLQ retention so a replay still finds the event."
  type        = number
  default     = 30

  validation {
    condition     = var.inbox_retention_days >= 1 && var.inbox_retention_days <= 365
    error_message = "inbox_retention_days must be between 1 and 365."
  }
}

variable "processor_max_concurrency" {
  description = "Upper bound of concurrent processor executions: the pace at which the third-party API is called."
  type        = number
  default     = 5

  validation {
    condition     = var.processor_max_concurrency >= 2 && var.processor_max_concurrency <= 1000
    error_message = "processor_max_concurrency must be between 2 and 1000 (the SQS event source mapping minimum is 2)."
  }
}

variable "max_receive_count" {
  description = "Deliveries of one message to the processor before it moves to the dead-letter queue."
  type        = number
  default     = 5

  validation {
    condition     = var.max_receive_count >= 1 && var.max_receive_count <= 1000
    error_message = "max_receive_count must be between 1 and 1000."
  }
}

variable "target_url" {
  description = "Third-party endpoint the processor forwards each event to. Null only logs (sample)."
  type        = string
  default     = null

  validation {
    condition     = var.target_url == null || can(regex("^https://", var.target_url))
    error_message = "target_url must use https://."
  }
}

variable "target_timeout_seconds" {
  description = "Timeout of each call to the third party."
  type        = number
  default     = 5

  validation {
    condition     = var.target_timeout_seconds >= 1 && var.target_timeout_seconds <= 20
    error_message = "target_timeout_seconds must be between 1 and 20 (three attempts per event must fit the processor timeout)."
  }
}

# --- operations -------------------------------------------------------------------

variable "queue_age_alarm_seconds" {
  description = "Alarm when the oldest event waiting for the processor is older than this."
  type        = number
  default     = 900
}

variable "alarm_email" {
  description = "Address subscribed to the alarm topic. Null creates the topic without subscriptions."
  type        = string
  default     = null
}

variable "log_retention_days" {
  description = "Retention of function and access logs."
  type        = number
  default     = 30
}

variable "deletion_protection" {
  description = "Protect the inbox table from deletion and keep deleted signing secrets recoverable for 30 days. Off only in dev."
  type        = bool
  default     = true
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary attached to every role this stack creates. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
