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

variable "region" {
  description = "Region of every regional resource (functions, job, Cloud SQL, BigQuery, Firestore, key ring). CMEK keys must live where the data lives."
  type        = string
  default     = "europe-west1"
}

variable "subnet_cidrs" {
  description = "Ranges of the VPC: `run` for Direct VPC egress of the orders function and the relay job, `services` for Private Service Access (Cloud SQL)."
  type = object({
    run      = string
    services = string
  })
  default = {
    run      = "10.10.0.0/24"
    services = "10.20.0.0/20"
  }

  validation {
    condition     = alltrue([for c in values(var.subnet_cidrs) : can(cidrhost(c, 0))])
    error_message = "every entry of subnet_cidrs must be a valid CIDR block."
  }
}

# --- database ----------------------------------------------------------------

variable "db_tier" {
  description = "Cloud SQL machine tier (Enterprise edition). Shared-core tiers (db-f1-micro, db-g1-small) have no SLA."
  type        = string
  default     = "db-custom-1-3840"
}

variable "db_high_availability" {
  description = "REGIONAL (standby in a second zone, automatic failover) instead of ZONAL."
  type        = bool
  default     = false
}

variable "db_disk_size_gb" {
  description = "Initial SSD size; it grows automatically."
  type        = number
  default     = 10
}

variable "db_backup_retention" {
  description = "Number of daily backups kept."
  type        = number
  default     = 7
}

variable "db_admin_iam_users" {
  description = "Google identities (user e-mails) that get an IAM database login with cloudsqlsuperuser, to apply db/schema.sql."
  type        = list(string)
  default     = []
}

# --- producer ----------------------------------------------------------------

variable "orders_invokers" {
  description = "IAM members allowed to call the orders function (e.g. user:dev@example.com, serviceAccount:frontend@…). Nobody else can."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for m in var.orders_invokers : can(regex("^(user|group|serviceAccount|domain):", m))])
    error_message = "orders_invokers must be IAM members such as user:dev@example.com; allUsers is not accepted."
  }
}

variable "orders_max_instances" {
  description = "Upper bound of orders function instances; protects the database connection limit."
  type        = number
  default     = 5
}

variable "relay_image" {
  description = "Image of the relay job for the first deployment. `gcloud run jobs deploy --source src/relay` replaces it; Terraform ignores the change."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/job:latest"
}

variable "relay_schedule" {
  description = "Cron expression (UTC) for the relay job. Cloud Scheduler cannot run more often than once a minute."
  type        = string
  default     = "* * * * *"
}

variable "relay_poll_seconds" {
  description = "How long one relay execution keeps polling the outbox (1 s between empty polls) before it exits. 0 drains once per schedule tick; ~50 with a one-minute schedule gives about one second of latency."
  type        = number
  default     = 0

  validation {
    condition     = var.relay_poll_seconds >= 0 && var.relay_poll_seconds <= 55
    error_message = "relay_poll_seconds must be between 0 and 55 so one execution ends before the next tick."
  }
}

# --- bus and consumers -------------------------------------------------------

variable "topic_retention" {
  description = "How long the topic keeps every message (acknowledged or not), so a subscription can seek back and reprocess. Empty disables topic retention."
  type        = string
  default     = "86400s"
}

variable "max_delivery_attempts" {
  description = "Deliveries of one message to a consumer before it is moved to that consumer's dead-letter topic (5-100)."
  type        = number
  default     = 5

  validation {
    condition     = var.max_delivery_attempts >= 5 && var.max_delivery_attempts <= 100
    error_message = "Pub/Sub accepts 5 to 100 delivery attempts."
  }
}

variable "consumer_max_instances" {
  description = "Upper bound of instances per consumer function. Each consumer scales on its own subscription, so a slow one never holds back the others."
  type        = number
  default     = 5
}

variable "consumer_memory" {
  description = "Memory per consumer function instance."
  type        = string
  default     = "256Mi"
}

variable "email_sender" {
  description = "From address for order notifications through SendGrid. Empty: the notifications consumer only logs what it would send. When set, add the API key as a version of the email secret before applying."
  type        = string
  default     = ""
}

variable "analytics_partition_expiration_days" {
  description = "Days a daily partition of the analytics table is kept. null keeps them forever."
  type        = number
  default     = null
}

# --- operations --------------------------------------------------------------

variable "alert_email" {
  description = "E-mail that receives dead-letter and lag alerts. Empty creates the alert policies without a notification channel."
  type        = string
  default     = ""
}

variable "lag_alert_seconds" {
  description = "Alert when the oldest unacknowledged message of a consumer is older than this."
  type        = number
  default     = 900
}

variable "deletion_protection" {
  description = "Protect the database, the Firestore databases and the analytics table from deletion. Turn on in production."
  type        = bool
  default     = false
}
