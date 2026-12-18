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

variable "vpc_cidr" {
  description = "CIDR of the VPC that holds only the database. Two private /20 subnets are taken from it."
  type        = string
  default     = "10.30.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) <= 16
    error_message = "vpc_cidr must be a valid IPv4 CIDR of /16 or larger."
  }
}

# --- database ------------------------------------------------------------------

variable "db_engine_version" {
  description = "Aurora PostgreSQL version. The Data API and scaling to 0 ACU need 16.3+ (or 13.15+, 14.12+, 15.7+)."
  type        = string
  default     = "17.4"
}

variable "db_min_acu" {
  description = "Minimum Aurora capacity units. 0 lets the cluster pause when idle (dev)."
  type        = number
  default     = 0.5

  validation {
    condition     = var.db_min_acu >= 0 && var.db_min_acu <= 256
    error_message = "db_min_acu must be between 0 and 256."
  }
}

variable "db_max_acu" {
  description = "Maximum Aurora capacity units."
  type        = number
  default     = 4
}

variable "db_instances" {
  description = "Aurora instances: 1 is a writer only, 2 adds a reader in the other AZ for fail-over."
  type        = number
  default     = 1

  validation {
    condition     = var.db_instances >= 1 && var.db_instances <= 3
    error_message = "db_instances must be 1, 2 or 3."
  }
}

variable "db_backup_retention_days" {
  description = "Days of continuous backups (point-in-time recovery)."
  type        = number
  default     = 7
}

variable "db_password_version" {
  description = "Bump to generate new passwords for the orders and relay database roles; then run db/bootstrap.py again."
  type        = number
  default     = 1
}

# --- outbox relay ----------------------------------------------------------------

variable "relay_schedule" {
  description = "How often EventBridge Scheduler starts the relay. Keep it above the database auto-pause delay if you want dev to pause."
  type        = string
  default     = "rate(1 minute)"
}

variable "relay_poll_seconds" {
  description = "How long one relay run keeps polling the outbox (one query per second when empty). 0 drains once and exits."
  type        = number
  default     = 50

  validation {
    condition     = var.relay_poll_seconds >= 0 && var.relay_poll_seconds <= 840
    error_message = "relay_poll_seconds must be between 0 and 840 (the Lambda timeout is this plus 60 s)."
  }
}

# --- consumers -----------------------------------------------------------------

variable "consumer_max_concurrency" {
  description = "Upper bound of concurrent executions per consumer; protects what the consumer writes to and keeps one consumer from starving the others."
  type        = number
  default     = 5

  validation {
    condition     = var.consumer_max_concurrency >= 2 && var.consumer_max_concurrency <= 1000
    error_message = "consumer_max_concurrency must be between 2 and 1000 (the SQS event source mapping minimum is 2)."
  }
}

variable "consumer_max_receive_count" {
  description = "Deliveries of one message to a consumer before it moves to that consumer's dead-letter queue."
  type        = number
  default     = 5
}

variable "consumer_lag_alarm_seconds" {
  description = "Alarm when the oldest message waiting for a consumer is older than this."
  type        = number
  default     = 900
}

variable "orders_reserved_concurrency" {
  description = "Upper bound of concurrent executions of the orders function; protects the database."
  type        = number
  default     = 10
}

variable "notification_email" {
  description = "Verified SES identity used as sender (and, in this sample, as recipient) of order notifications. Null logs instead of sending."
  type        = string
  default     = null

  validation {
    condition     = var.notification_email == null || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.notification_email))
    error_message = "notification_email must be an e-mail address."
  }
}

# --- bus, analytics, operations --------------------------------------------------

variable "archive_retention_days" {
  description = "Days the event bus archive keeps events for replay. 0 keeps them indefinitely."
  type        = number
  default     = 30
}

variable "analytics_buffer_seconds" {
  description = "Seconds Data Firehose buffers events before writing a Parquet file to S3."
  type        = number
  default     = 300
}

variable "alarm_email" {
  description = "Address subscribed to the alarm topic. Null creates the topic without subscriptions."
  type        = string
  default     = null
}

variable "log_retention_days" {
  description = "Retention of function, Firehose, database and flow logs."
  type        = number
  default     = 30
}

variable "deletion_protection" {
  description = "Protect the database from deletion and keep a final snapshot. Off only in dev."
  type        = bool
  default     = true
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary attached to every role this stack creates. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
