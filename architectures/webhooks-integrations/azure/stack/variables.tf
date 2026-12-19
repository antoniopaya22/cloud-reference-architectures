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

variable "location" {
  description = "Azure region for every resource of the stack."
  type        = string
  default     = "westeurope"
}

variable "tags" {
  description = "Tags applied to every taggable resource (project, environment, managed-by, repository, case)."
  type        = map(string)
  default     = {}
}

# --- webhooks --------------------------------------------------------------------

variable "webhook_providers" {
  description = "Providers that may send webhooks: each gets POST /webhooks/<provider> and its own signing secret in Key Vault."
  type        = set(string)
  default     = ["example"]

  validation {
    condition     = length(var.webhook_providers) > 0 && alltrue([for p in var.webhook_providers : can(regex("^[a-z][a-z0-9-]{1,30}$", p))])
    error_message = "webhook_providers needs at least one name of 2-31 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "signing_secret_version" {
  description = "Bump to generate new initial signing secrets. Normally the provider issues the secret and you write it into Key Vault yourself (see README)."
  type        = number
  default     = 1
}

variable "signature_tolerance_seconds" {
  description = "How far the webhook-timestamp may be from now, in either direction, before a correctly signed event is rejected as a replay."
  type        = number
  default     = 300

  validation {
    condition     = var.signature_tolerance_seconds >= 30 && var.signature_tolerance_seconds <= 3600
    error_message = "signature_tolerance_seconds must be between 30 and 3600."
  }
}

variable "inbox_retention_days" {
  description = "Days a received event stays in the inbox (Cosmos DB container TTL). It must outlast every provider retry and your replay window."
  type        = number
  default     = 7

  validation {
    condition     = var.inbox_retention_days >= 1 && var.inbox_retention_days <= 365
    error_message = "inbox_retention_days must be between 1 and 365."
  }
}

# --- receiver (Flex Consumption, HTTP) --------------------------------------------

variable "receiver_instance_memory_mb" {
  description = "Memory per Flex Consumption instance of the receiver."
  type        = number
  default     = 512

  validation {
    condition     = contains([512, 2048, 4096], var.receiver_instance_memory_mb)
    error_message = "receiver_instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "receiver_max_instances" {
  description = "Upper bound of receiver instances; with receiver_http_concurrency it caps concurrent requests, which protects Cosmos DB and the bill."
  type        = number
  default     = 10

  validation {
    condition     = var.receiver_max_instances >= 1 && var.receiver_max_instances <= 1000
    error_message = "receiver_max_instances must be between 1 and 1000."
  }
}

variable "receiver_http_concurrency" {
  description = "Concurrent HTTP requests one receiver instance takes before the platform adds another."
  type        = number
  default     = 16

  validation {
    condition     = var.receiver_http_concurrency >= 1 && var.receiver_http_concurrency <= 1000
    error_message = "receiver_http_concurrency must be between 1 and 1000."
  }
}

# --- processor (Flex Consumption, Service Bus trigger) ----------------------------

variable "processor_instance_memory_mb" {
  description = "Memory per Flex Consumption instance of the processor."
  type        = number
  default     = 512

  validation {
    condition     = contains([512, 2048, 4096], var.processor_instance_memory_mb)
    error_message = "processor_instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "processor_max_instances" {
  description = "Upper bound of processor instances. Times maxConcurrentCalls in src/processor/host.json (4), it is the most calls in flight to the third-party API."
  type        = number
  default     = 2

  validation {
    condition     = var.processor_max_instances >= 1 && var.processor_max_instances <= 1000
    error_message = "processor_max_instances must be between 1 and 1000."
  }
}

variable "target_url" {
  description = "Third-party endpoint the processor forwards each event to (HTTPS). Null only logs the event: the sample effect."
  type        = string
  default     = null

  validation {
    condition     = var.target_url == null || can(regex("^https://", var.target_url))
    error_message = "target_url must be an https:// URL."
  }
}

variable "target_timeout_seconds" {
  description = "Timeout of one outbound call."
  type        = number
  default     = 5
}

variable "target_max_attempts" {
  description = "Outbound attempts per delivery, with exponential back-off and full jitter between them."
  type        = number
  default     = 3

  validation {
    condition     = var.target_max_attempts >= 1 && var.target_max_attempts <= 10
    error_message = "target_max_attempts must be between 1 and 10."
  }
}

# --- Service Bus ------------------------------------------------------------------

variable "max_delivery_count" {
  description = "Deliveries of one message to the processor before Service Bus moves it to the dead-letter subqueue."
  type        = number
  default     = 5

  validation {
    condition     = var.max_delivery_count >= 1 && var.max_delivery_count <= 2000
    error_message = "max_delivery_count must be between 1 and 2000."
  }
}

variable "lock_duration" {
  description = "Peek-lock duration (ISO 8601, at most PT5M). Must cover one processing run including outbound retries."
  type        = string
  default     = "PT1M"
}

variable "message_ttl" {
  description = "How long an unprocessed message waits in the queue (ISO 8601). Expired messages are dead-lettered, not dropped."
  type        = string
  default     = "P7D"
}

variable "duplicate_detection_window" {
  description = "Window in which the queue drops a second message with the same MessageId (<provider>:<event_id>). Fixed at creation."
  type        = string
  default     = "PT10M"
}

variable "backlog_alert_threshold" {
  description = "Alert when more than this many messages wait in the queue for 15 minutes."
  type        = number
  default     = 100
}

# --- operations -------------------------------------------------------------------

variable "alert_email" {
  description = "Address that receives dead-letter and backlog alerts. Null creates the action group without receivers."
  type        = string
  default     = null

  validation {
    condition     = var.alert_email == null || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be an e-mail address."
  }
}

variable "log_retention_days" {
  description = "Retention of the Log Analytics workspace behind Application Insights (30-730)."
  type        = number
  default     = 30

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "log_retention_days must be between 30 and 730."
  }
}

variable "cosmos_backup_tier" {
  description = "Continuous backup (point-in-time restore) window of the inbox: Continuous7Days or Continuous30Days."
  type        = string
  default     = "Continuous7Days"

  validation {
    condition     = contains(["Continuous7Days", "Continuous30Days"], var.cosmos_backup_tier)
    error_message = "cosmos_backup_tier must be Continuous7Days or Continuous30Days."
  }
}

variable "storage_replication_type" {
  description = "Replication of the storage accounts that hold the function packages and host state."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS"], var.storage_replication_type)
    error_message = "storage_replication_type must be LRS or ZRS."
  }
}

variable "deletion_protection" {
  description = "Put CanNotDelete locks on the Cosmos DB account and the Service Bus namespace. Turn on in production."
  type        = bool
  default     = false
}

variable "grant_deployer_secrets_officer" {
  description = "Grant the identity running Terraform Key Vault Secrets Officer on the vault, so it can write the initial signing secrets. Set false when CI identities get that role elsewhere."
  type        = bool
  default     = true
}
