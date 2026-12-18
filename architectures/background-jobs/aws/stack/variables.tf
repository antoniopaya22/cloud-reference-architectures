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

variable "max_receive_count" {
  description = "Deliveries of a message before SQS moves it to the dead-letter queue."
  type        = number
  default     = 5

  validation {
    condition     = var.max_receive_count >= 1 && var.max_receive_count <= 1000
    error_message = "max_receive_count must be between 1 and 1000."
  }
}

variable "message_retention_seconds" {
  description = "How long a job may wait in the queue before SQS discards it (60 s to 14 days)."
  type        = number
  default     = 345600 # 4 days

  validation {
    condition     = var.message_retention_seconds >= 60 && var.message_retention_seconds <= 1209600
    error_message = "message_retention_seconds must be between 60 and 1209600."
  }
}

variable "worker_timeout_seconds" {
  description = "Worker function timeout: the longest a job may run. The queue visibility timeout is derived from it."
  type        = number
  default     = 60

  validation {
    condition     = var.worker_timeout_seconds >= 1 && var.worker_timeout_seconds <= 900
    error_message = "worker_timeout_seconds must be between 1 and 900 (the Lambda limit); use ECS Fargate for longer jobs."
  }
}

variable "worker_memory_mb" {
  description = "Memory for the worker function. CPU scales with it."
  type        = number
  default     = 256
}

variable "worker_batch_size" {
  description = "Messages handed to one worker invocation."
  type        = number
  default     = 5

  validation {
    condition     = var.worker_batch_size >= 1 && var.worker_batch_size <= 10
    error_message = "worker_batch_size must be between 1 and 10 (larger batches need a batching window)."
  }
}

variable "worker_batch_window_seconds" {
  description = "How long the poller waits to fill a batch. 0 invokes as soon as messages arrive."
  type        = number
  default     = 0

  validation {
    condition     = var.worker_batch_window_seconds >= 0 && var.worker_batch_window_seconds <= 300
    error_message = "worker_batch_window_seconds must be between 0 and 300."
  }
}

variable "worker_max_concurrency" {
  description = "Upper bound of concurrent worker invocations the queue can drive; protects downstream services and the bill."
  type        = number
  default     = 5

  validation {
    condition     = var.worker_max_concurrency >= 2 && var.worker_max_concurrency <= 1000
    error_message = "worker_max_concurrency must be between 2 and 1000 (the event source mapping limits)."
  }
}

variable "producer_reserved_concurrency" {
  description = "Upper bound of concurrent producer executions. -1 means unreserved."
  type        = number
  default     = 10
}

variable "schedule_expression" {
  description = "When the periodic job is enqueued (EventBridge Scheduler cron() or rate() expression)."
  type        = string
  default     = "cron(0 3 * * ? *)"

  validation {
    condition     = can(regex("^(cron|rate)\\(.+\\)$", var.schedule_expression))
    error_message = "schedule_expression must be a cron(...) or rate(...) expression."
  }
}

variable "schedule_timezone" {
  description = "Time zone of schedule_expression. UTC avoids daylight-saving surprises."
  type        = string
  default     = "UTC"
}

variable "schedule_enabled" {
  description = "Whether the periodic job is enqueued."
  type        = bool
  default     = true
}

variable "results_retention_days" {
  description = "Days a result object is kept before it expires."
  type        = number
  default     = 30

  validation {
    condition     = var.results_retention_days >= 1
    error_message = "results_retention_days must be at least 1."
  }
}

variable "status_retention_days" {
  description = "Days a job record is kept (DynamoDB TTL on expires_at)."
  type        = number
  default     = 30
}

variable "oldest_message_alarm_seconds" {
  description = "Alarm when the oldest waiting job is older than this."
  type        = number
  default     = 900
}

variable "alarm_email" {
  description = "Address subscribed to the alarm topic (confirm the e-mail AWS sends). Null leaves the topic without subscribers."
  type        = string
  default     = null
}

variable "log_retention_days" {
  description = "Retention of the function log groups."
  type        = number
  default     = 30
}

variable "deletion_protection" {
  description = "Protect the status table from deletion and keep the results bucket when it has objects. Turn on in production."
  type        = bool
  default     = false
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary attached to every role this stack creates. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
