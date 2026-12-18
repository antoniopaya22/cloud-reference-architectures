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

variable "app_image" {
  description = "Container image built from src/ (API, worker and scheduler run the same image with different arguments)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+(:[A-Za-z0-9._-]+|@sha256:[0-9a-f]{64})$", var.app_image))
    error_message = "app_image must be a full image reference with a tag or digest, e.g. acmejobs.azurecr.io/background-jobs:0.1.0."
  }
}

variable "acr_id" {
  description = "Resource ID of the Azure Container Registry holding app_image. When set, the API, worker and scheduler identities get AcrPull on it and pull with their identity. Null for a public image."
  type        = string
  default     = null

  validation {
    condition     = var.acr_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.ContainerRegistry/registries/[A-Za-z0-9]{5,50}$", var.acr_id))
    error_message = "acr_id must be the resource ID of a container registry."
  }
}

variable "queue_max_delivery_count" {
  description = "Deliveries of a message (failed attempts or expired locks) before it moves to the dead-letter subqueue."
  type        = number
  default     = 5

  validation {
    condition     = var.queue_max_delivery_count >= 1 && var.queue_max_delivery_count <= 100
    error_message = "queue_max_delivery_count must be between 1 and 100."
  }
}

variable "queue_lock_duration" {
  description = "Peek-lock duration (ISO 8601, at most PT5M). Also the delay before a failed job is retried; the worker renews the lock for longer jobs."
  type        = string
  default     = "PT1M"

  validation {
    condition     = can(regex("^PT([1-9][0-9]?S|[1-4]M([1-5]?[0-9]S)?|5M)$", var.queue_lock_duration))
    error_message = "queue_lock_duration must be an ISO 8601 duration between PT1S and PT5M (e.g. PT30S, PT1M, PT5M)."
  }
}

variable "queue_message_ttl" {
  description = "How long a job may wait in the queue before it expires into the dead-letter subqueue (ISO 8601)."
  type        = string
  default     = "P7D"
}

variable "queue_duplicate_detection_window" {
  description = "Window in which a second message with the same MessageId (job_id) is dropped (ISO 8601, at most P7D)."
  type        = string
  default     = "P1D"
}

variable "api_min_replicas" {
  description = "Minimum API replicas. 0 scales to zero (the first request after idle waits for a cold start)."
  type        = number
  default     = 0

  validation {
    condition     = var.api_min_replicas >= 0 && var.api_min_replicas <= 10
    error_message = "api_min_replicas must be between 0 and 10."
  }
}

variable "api_max_replicas" {
  description = "Maximum API replicas."
  type        = number
  default     = 3

  validation {
    condition     = var.api_max_replicas >= 1 && var.api_max_replicas <= 100
    error_message = "api_max_replicas must be between 1 and 100."
  }
}

variable "api_allowed_ip_ranges" {
  description = "CIDR ranges allowed to call the API. Empty leaves it open to the internet (add authentication before real data)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for r in var.api_allowed_ip_ranges : can(cidrhost(r, 0))])
    error_message = "api_allowed_ip_ranges must be CIDR ranges."
  }
}

variable "worker_max_executions" {
  description = "Upper bound of concurrent worker executions: the fuse that protects downstream services and the bill."
  type        = number
  default     = 10

  validation {
    condition     = var.worker_max_executions >= 1 && var.worker_max_executions <= 1000
    error_message = "worker_max_executions must be between 1 and 1000."
  }
}

variable "worker_messages_per_execution" {
  description = "Queued messages per worker execution: KEDA starts one execution per this many messages, and each execution processes at most this many."
  type        = number
  default     = 5

  validation {
    condition     = var.worker_messages_per_execution >= 1 && var.worker_messages_per_execution <= 100
    error_message = "worker_messages_per_execution must be between 1 and 100."
  }
}

variable "worker_polling_interval_seconds" {
  description = "How often KEDA checks the queue length."
  type        = number
  default     = 30
}

variable "worker_timeout_seconds" {
  description = "Maximum run time of one worker execution; must cover worker_messages_per_execution jobs."
  type        = number
  default     = 900
}

variable "worker_cpu" {
  description = "vCPUs per worker execution (Consumption profile: 0.25 steps up to 4)."
  type        = number
  default     = 0.5
}

variable "worker_memory" {
  description = "Memory per worker execution; Consumption requires 2 GiB per vCPU (e.g. 0.5 → 1Gi)."
  type        = string
  default     = "1Gi"
}

variable "schedule_cron" {
  description = "Cron expression (UTC) of the periodic job the scheduler enqueues."
  type        = string
  default     = "0 2 * * *"

  validation {
    condition     = length(split(" ", trimspace(var.schedule_cron))) == 5
    error_message = "schedule_cron must be a five-field cron expression (minute hour day month weekday), evaluated in UTC."
  }
}

variable "results_retention_days" {
  description = "Days a result blob is kept after it was last written."
  type        = number
  default     = 30

  validation {
    condition     = var.results_retention_days >= 1
    error_message = "results_retention_days must be at least 1."
  }
}

variable "log_retention_days" {
  description = "Retention of the Log Analytics workspace (30-730)."
  type        = number
  default     = 30

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "log_retention_days must be between 30 and 730."
  }
}

variable "storage_replication_type" {
  description = "Replication of the storage account holding results and job status."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS"], var.storage_replication_type)
    error_message = "storage_replication_type must be LRS or ZRS."
  }
}

variable "deletion_protection" {
  description = "Put CanNotDelete locks on the Service Bus namespace and the storage account. Turn on in production."
  type        = bool
  default     = false
}

variable "alert_email" {
  description = "Address that receives the dead-letter and backlog alerts. Null creates the action group with no receivers."
  type        = string
  default     = null

  validation {
    condition     = var.alert_email == null || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be an e-mail address."
  }
}

variable "backlog_alert_threshold" {
  description = "Active messages that, if never cleared during 15 minutes, raise the backlog alert."
  type        = number
  default     = 100
}

variable "key_vault_allowed_ip_ranges" {
  description = "Public IP ranges (CIDR) allowed to reach the Key Vault data plane. Empty leaves the firewall open and relies on Entra ID RBAC."
  type        = list(string)
  default     = []
}
