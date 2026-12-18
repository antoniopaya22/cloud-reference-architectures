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

variable "vnet_cidr" {
  description = "Address space of the VNet (Container Apps environment and PostgreSQL)."
  type        = string
  default     = "10.40.0.0/16"

  validation {
    condition     = can(cidrhost(var.vnet_cidr, 0)) && tonumber(split("/", var.vnet_cidr)[1]) <= 22
    error_message = "vnet_cidr must be a valid CIDR block of /22 or larger."
  }
}

# --- orders service, relay and migrations (Container Apps) --------------------

variable "app_image" {
  description = "Image built from src/app (orders service, outbox relay and migrations), e.g. myregistry.azurecr.io/event-driven:1."
  type        = string
}

variable "container_registry_id" {
  description = "Azure Container Registry holding app_image. When set, a pull-only identity gets AcrPull on it; null means app_image is public."
  type        = string
  default     = null
}

variable "orders_allowed_ip_ranges" {
  description = "Public CIDRs allowed to call the orders service. Empty keeps its ingress internal to the environment."
  type        = list(string)
  default     = []
}

variable "orders_min_replicas" {
  description = "Minimum replicas of the orders service; 0 scales it to zero when idle."
  type        = number
  default     = 0
}

variable "orders_max_replicas" {
  description = "Maximum replicas of the orders service."
  type        = number
  default     = 3
}

variable "zone_redundant" {
  description = "Spread the Container Apps environment across availability zones (fixed at creation)."
  type        = bool
  default     = false
}

variable "relay_cron" {
  description = "Schedule of the outbox relay job (UTC cron, one-minute granularity)."
  type        = string
  default     = "*/1 * * * *"
}

variable "relay_poll_seconds" {
  description = "How long one relay execution keeps polling the outbox (once per second). 0 drains it once per run; 50 gives about one second of latency with a one-minute schedule."
  type        = number
  default     = 0

  validation {
    condition     = var.relay_poll_seconds >= 0 && var.relay_poll_seconds <= 55
    error_message = "relay_poll_seconds must be between 0 and 55 so one execution ends before the next one starts."
  }
}

variable "relay_batch_size" {
  description = "Outbox rows the relay locks, publishes and marks per transaction."
  type        = number
  default     = 50
}

# --- PostgreSQL ----------------------------------------------------------------

variable "postgres_version" {
  description = "PostgreSQL major version."
  type        = string
  default     = "17"
}

variable "postgres_sku" {
  description = "Flexible Server SKU: B_Standard_B1ms (burstable) for dev, GP_Standard_D2ds_v5 or larger for prod."
  type        = string
  default     = "B_Standard_B1ms"
}

variable "postgres_storage_mb" {
  description = "Initial storage; auto-grow is on."
  type        = number
  default     = 32768
}

variable "postgres_backup_retention_days" {
  description = "Point-in-time restore window (7-35 days)."
  type        = number
  default     = 7

  validation {
    condition     = var.postgres_backup_retention_days >= 7 && var.postgres_backup_retention_days <= 35
    error_message = "postgres_backup_retention_days must be between 7 and 35."
  }
}

variable "postgres_high_availability" {
  description = "Zone-redundant standby. Needs a General Purpose or Memory Optimized SKU."
  type        = bool
  default     = false
}

variable "postgres_admin_group" {
  description = "Entra ID group of people allowed to administer PostgreSQL (break-glass, manual migrations). The migrations job is always an administrator."
  type = object({
    object_id    = string
    display_name = string
  })
  default = null
}

# --- Service Bus ---------------------------------------------------------------

variable "max_delivery_count" {
  description = "Deliveries of one message to a consumer before Service Bus dead-letters it."
  type        = number
  default     = 10

  validation {
    condition     = var.max_delivery_count >= 1 && var.max_delivery_count <= 2000
    error_message = "max_delivery_count must be between 1 and 2000."
  }
}

variable "message_ttl" {
  description = "How long an unconsumed event waits in a subscription (ISO 8601). Expired events are dead-lettered, not dropped."
  type        = string
  default     = "P14D"
}

variable "duplicate_detection_window" {
  description = "Window in which the topic drops a resend with the same message ID (the event ID). Fixed at creation."
  type        = string
  default     = "PT10M"
}

# --- consumers (Flex Consumption) ----------------------------------------------

variable "function_instance_memory_mb" {
  description = "Memory per Flex Consumption instance of each consumer."
  type        = number
  default     = 512

  validation {
    condition     = contains([512, 2048, 4096], var.function_instance_memory_mb)
    error_message = "function_instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "consumer_max_instances" {
  description = "Upper bound of instances per consumer; protects what each consumer writes to and the bill."
  type        = number
  default     = 10

  validation {
    condition     = var.consumer_max_instances >= 1 && var.consumer_max_instances <= 1000
    error_message = "consumer_max_instances must be between 1 and 1000."
  }
}

variable "storage_replication_type" {
  description = "Replication of the consumers' storage accounts and the analytics lake."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS"], var.storage_replication_type)
    error_message = "storage_replication_type must be LRS or ZRS."
  }
}

variable "communication_service" {
  description = "Existing Azure Communication Services resource and verified sender the notifications consumer e-mails through. null logs the e-mail instead of sending it."
  type = object({
    id       = string
    endpoint = string
    sender   = string
  })
  default = null
}

# --- operations ----------------------------------------------------------------

variable "alert_email" {
  description = "Address that receives dead-letter alerts. null creates the alerts with no e-mail receiver."
  type        = string
  default     = null

  validation {
    condition     = var.alert_email == null || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be an e-mail address."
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

variable "key_vault_allowed_ip_ranges" {
  description = "Public IP ranges (CIDR) allowed to reach the Key Vault data plane. Empty leaves the firewall open and relies on Entra ID RBAC."
  type        = list(string)
  default     = []
}

variable "delete_lock" {
  description = "Put a CanNotDelete lock on the resource group. Turn on in production."
  type        = bool
  default     = false
}
