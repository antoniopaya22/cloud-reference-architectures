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

variable "publisher_name" {
  description = "Organisation shown as the API publisher in API Management."
  type        = string
  default     = "Acme"
}

variable "publisher_email" {
  description = "Address API Management sends service notifications to."
  type        = string
  default     = "api@example.com"

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.publisher_email))
    error_message = "publisher_email must be an e-mail address."
  }
}

variable "function_instance_memory_mb" {
  description = "Memory per Flex Consumption instance. CPU scales with it."
  type        = number
  default     = 2048

  validation {
    condition     = contains([512, 2048, 4096], var.function_instance_memory_mb)
    error_message = "function_instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "function_max_instances" {
  description = "Upper bound of instances the app scales out to; protects Cosmos DB and the bill."
  type        = number
  default     = 20

  validation {
    condition     = var.function_max_instances >= 1 && var.function_max_instances <= 1000
    error_message = "function_max_instances must be between 1 and 1000."
  }
}

variable "function_http_concurrency" {
  description = "Concurrent HTTP requests one instance takes before the platform adds another."
  type        = number
  default     = 16

  validation {
    condition     = var.function_http_concurrency >= 1 && var.function_http_concurrency <= 1000
    error_message = "function_http_concurrency must be between 1 and 1000."
  }
}

variable "rate_limit_calls" {
  description = "Calls each API Management subscription may make per renewal period."
  type        = number
  default     = 3000
}

variable "rate_limit_period_seconds" {
  description = "Renewal period of the rate limit, in seconds."
  type        = number
  default     = 60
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
  description = "Continuous backup (point-in-time restore) window: Continuous7Days or Continuous30Days."
  type        = string
  default     = "Continuous7Days"

  validation {
    condition     = contains(["Continuous7Days", "Continuous30Days"], var.cosmos_backup_tier)
    error_message = "cosmos_backup_tier must be Continuous7Days or Continuous30Days."
  }
}

variable "storage_replication_type" {
  description = "Replication of the storage account that holds the function package and host state."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS"], var.storage_replication_type)
    error_message = "storage_replication_type must be LRS or ZRS."
  }
}

variable "deletion_protection" {
  description = "Put a CanNotDelete lock on the Cosmos DB account. Turn on in production."
  type        = bool
  default     = false
}

variable "key_vault_allowed_ip_ranges" {
  description = "Public IP ranges (CIDR) allowed to reach the Key Vault data plane. Empty leaves the firewall open and relies on Entra ID RBAC."
  type        = list(string)
  default     = []
}

variable "cors_allowed_origins" {
  description = "Origins allowed to call the API from a browser. Empty disables CORS."
  type        = list(string)
  default     = []
}
