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

variable "domain" {
  description = "Public host name (e.g. app.example.com) for the Google-managed certificate. Empty serves plain HTTP on the load balancer IP: trials only."
  type        = string
  default     = ""

  validation {
    condition     = var.domain == "" || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.domain))
    error_message = "domain must be empty or a lowercase host name such as app.example.com."
  }
}

variable "api_image" {
  description = "Container image of the API for the first deployment. CI deploys new images afterwards; Terraform ignores the change."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "api_port" {
  description = "Port the API container listens on (Cloud Run passes it as PORT)."
  type        = number
  default     = 8080
}

variable "api_cpu" {
  description = "vCPU per API instance."
  type        = string
  default     = "1"
}

variable "api_memory" {
  description = "Memory per API instance."
  type        = string
  default     = "512Mi"
}

variable "api_min_instances" {
  description = "Instances kept warm. 0 scales to zero and accepts cold starts."
  type        = number
  default     = 0
}

variable "api_max_instances" {
  description = "Upper bound of API instances; protects the database connection limit and the bill."
  type        = number
  default     = 5
}

variable "subnet_cidrs" {
  description = "Ranges of the VPC: `run` for Cloud Run Direct VPC egress, `psc` for the Memorystore endpoints, `services` for Private Service Access (Cloud SQL)."
  type = object({
    run      = string
    psc      = string
    services = string
  })
  default = {
    run      = "10.10.0.0/24"
    psc      = "10.10.1.0/28"
    services = "10.20.0.0/20"
  }

  validation {
    condition     = alltrue([for c in values(var.subnet_cidrs) : can(cidrhost(c, 0))])
    error_message = "every entry of subnet_cidrs must be a valid CIDR block."
  }
}

variable "db_tier" {
  description = "Cloud SQL machine tier (Enterprise edition)."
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
  description = "Google identities (user e-mails) that get an IAM database login with cloudsqlsuperuser, for migrations and grants."
  type        = list(string)
  default     = []
}

variable "cache_node_type" {
  description = "Memorystore for Valkey node type (SHARED_CORE_NANO, STANDARD_SMALL, HIGHMEM_MEDIUM …)."
  type        = string
  default     = "SHARED_CORE_NANO"
}

variable "cache_replica_count" {
  description = "Read replicas of the cache node, in other zones. 0 means a single node."
  type        = number
  default     = 0
}

variable "rate_limit_per_minute" {
  description = "Requests per minute one client IP may send to /api before Cloud Armor bans it for ten minutes."
  type        = number
  default     = 600
}

variable "deletion_protection" {
  description = "Protect the database, cache, API service and SPA bucket from deletion. Turn on in production."
  type        = bool
  default     = false
}
