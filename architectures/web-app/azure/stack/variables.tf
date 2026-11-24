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
  description = "Azure region for every regional resource (Front Door itself is global)."
  type        = string
}

variable "tags" {
  description = "Tags applied to every taggable resource (project, environment, managed-by, repository, case)."
  type        = map(string)
  default     = {}
}

# --- API ---------------------------------------------------------------------------------------------

variable "api_image" {
  description = "Container image of the API. Used on first create only: CI deploys later images (see README)."
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"

  validation {
    condition     = length(trimspace(var.api_image)) > 0
    error_message = "api_image must not be empty."
  }
}

variable "api_port" {
  description = "Port the API container listens on."
  type        = number
  default     = 80

  validation {
    condition     = var.api_port >= 1 && var.api_port <= 65535
    error_message = "api_port must be a valid TCP port."
  }
}

variable "api_health_path" {
  description = "HTTP path answering 200 when the API is healthy (probes and Front Door health checks)."
  type        = string
  default     = "/"
}

variable "api_cpu" {
  description = "vCPU per replica (Consumption profile: 0.25 to 4, paired with api_memory)."
  type        = number
  default     = 0.5
}

variable "api_memory" {
  description = "Memory per replica, twice the vCPU in Gi (e.g. 1Gi for 0.5 vCPU)."
  type        = string
  default     = "1Gi"
}

variable "api_min_replicas" {
  description = "Minimum replicas. 0 scales to zero (cold starts); keep at least 1 in production."
  type        = number
  default     = 0
}

variable "api_max_replicas" {
  description = "Maximum replicas; caps cost and the load on the database."
  type        = number
  default     = 5
}

variable "zone_redundant" {
  description = "Spread the Container Apps environment across availability zones (cannot be changed later)."
  type        = bool
  default     = false
}

# --- Network and access ------------------------------------------------------------------------------

variable "vnet_cidr" {
  description = "Address space of the VNet; must be a /16 to /19 (subnets are carved from it)."
  type        = string
  default     = "10.20.0.0/16"

  validation {
    condition     = can(cidrhost(var.vnet_cidr, 0)) && tonumber(split("/", var.vnet_cidr)[1]) <= 19
    error_message = "vnet_cidr must be a valid CIDR block of /19 or larger."
  }
}

variable "deployer_ip_ranges" {
  description = "Public IPs/CIDRs allowed through the Key Vault and storage firewalls (Terraform writes the secret, CI uploads the SPA). Empty means only from inside the VNet."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for r in var.deployer_ip_ranges : can(cidrhost(strcontains(r, "/") ? r : "${r}/32", 0))])
    error_message = "deployer_ip_ranges must contain IPv4 addresses or CIDR blocks."
  }
}

variable "grant_deployer_data_access" {
  description = "Grant the identity running Terraform data-plane access to the vault and the SPA storage. Set false when CI identities get these roles elsewhere."
  type        = bool
  default     = true
}

# --- Edge --------------------------------------------------------------------------------------------

variable "waf_mode" {
  description = "Front Door WAF mode: Prevention blocks, Detection only logs."
  type        = string
  default     = "Prevention"

  validation {
    condition     = contains(["Prevention", "Detection"], var.waf_mode)
    error_message = "waf_mode must be Prevention or Detection."
  }
}

variable "waf_rate_limit_per_minute" {
  description = "Requests per minute per client IP to /api/* before the WAF blocks."
  type        = number
  default     = 300
}

variable "spa_replication_type" {
  description = "Replication of the SPA storage account (LRS, ZRS …)."
  type        = string
  default     = "LRS"
}

# --- Data --------------------------------------------------------------------------------------------

variable "postgres_version" {
  description = "PostgreSQL major version."
  type        = string
  default     = "17"
}

variable "postgres_sku" {
  description = "Flexible Server SKU (B_ burstable, GP_ general purpose, MO_ memory optimised)."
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

variable "postgres_geo_redundant_backup" {
  description = "Copy backups to the paired region (cannot be changed after creation)."
  type        = bool
  default     = false
}

variable "postgres_high_availability" {
  description = "Zone-redundant standby (not available on burstable SKUs)."
  type        = bool
  default     = false
}

variable "postgres_admin_group" {
  description = "Optional Entra group added as PostgreSQL administrator for people and migrations."
  type = object({
    object_id    = string
    display_name = string
  })
  default = null
}

variable "redis_sku" {
  description = "Azure Managed Redis SKU (Balanced_B0, Balanced_B1, MemoryOptimized_M10 …)."
  type        = string
  default     = "Balanced_B0"
}

variable "redis_high_availability" {
  description = "Replicate the cache across zones. Off saves half the cost in dev."
  type        = bool
  default     = false
}

variable "app_secret_version" {
  description = "Increase to generate and store a new application secret."
  type        = number
  default     = 1
}

# --- Operations --------------------------------------------------------------------------------------

variable "log_retention_days" {
  description = "Log Analytics retention."
  type        = number
  default     = 30
}

variable "delete_lock" {
  description = "Put a CanNotDelete lock on the resource group. Turn on in production."
  type        = bool
  default     = false
}
