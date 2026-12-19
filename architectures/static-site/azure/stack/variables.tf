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

# --- Edge --------------------------------------------------------------------------------------------

variable "custom_domain" {
  description = "Host name served with a Front Door managed certificate (e.g. www.example.com). Empty serves only the *.azurefd.net endpoint."
  type        = string
  default     = ""

  validation {
    condition     = var.custom_domain == "" || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.custom_domain))
    error_message = "custom_domain must be empty or a lowercase host name such as www.example.com."
  }
}

variable "dns_zone_id" {
  description = "Azure DNS zone of custom_domain, so Front Door can validate it there. null when the zone is elsewhere (add the TXT record by hand)."
  type        = string
  default     = null
}

variable "live_release" {
  description = "Release Front Door serves (folder releases/<id>/ in the site storage). CI changes it on deploy; set it back to roll back."
  type        = string
  default     = "initial"

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]{1,64}$", var.live_release))
    error_message = "live_release must be 1-64 letters, digits, dots, hyphens or underscores."
  }
}

variable "assets_path" {
  description = "Path of the hashed (content-addressed) assets the generator emits, e.g. /assets/ or /_astro/. Cached for a year and shared by every release."
  type        = string
  default     = "/assets/"

  validation {
    condition     = can(regex("^/[a-zA-Z0-9_.-]+/$", var.assets_path))
    error_message = "assets_path must be one path segment between slashes, such as /assets/."
  }
}

variable "html_cache_duration" {
  description = "How long Front Door keeps a page (d.hh:mm:ss or hh:mm:ss). Browsers always revalidate; this bounds how long a deploy takes to show."
  type        = string
  default     = "00:05:00"

  validation {
    condition     = can(regex("^([0-9]{1,3}\\.)?[0-9]{2}:[0-5][0-9]:[0-5][0-9]$", var.html_cache_duration))
    error_message = "html_cache_duration must look like 00:05:00 or 1.00:00:00."
  }
}

variable "content_security_policy" {
  description = "Content-Security-Policy sent with every response. The default allows the form widget's web worker."
  type        = string
  default     = "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; script-src 'self'; worker-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
}

variable "waf_mode" {
  description = "Front Door WAF mode: Prevention blocks, Detection only logs."
  type        = string
  default     = "Prevention"

  validation {
    condition     = contains(["Prevention", "Detection"], var.waf_mode)
    error_message = "waf_mode must be Prevention or Detection."
  }
}

variable "form_rate_limit_per_minute" {
  description = "Requests per minute one client IP may send to /api/ before the WAF blocks it."
  type        = number
  default     = 20

  validation {
    condition     = var.form_rate_limit_per_minute >= 10
    error_message = "form_rate_limit_per_minute must be at least 10."
  }
}

variable "site_replication_type" {
  description = "Replication of the site storage account (LRS, ZRS …). The site is rebuilt from Git, so geo-replication buys little."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS", "GRS", "GZRS", "RAGRS", "RAGZRS"], var.site_replication_type)
    error_message = "site_replication_type must be a valid storage replication type."
  }
}

variable "deployer_ip_ranges" {
  description = "Public IPs/CIDRs of whoever uploads releases and publishes the function (site storage firewall, function deployment endpoint). Empty closes both to the internet."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for r in var.deployer_ip_ranges : can(cidrhost(strcontains(r, "/") ? r : "${r}/32", 0))])
    error_message = "deployer_ip_ranges must contain IPv4 addresses or CIDR blocks."
  }
}

variable "grant_deployer_data_access" {
  description = "Grant the identity running Terraform data-plane access to the site storage and the vault. Set false when CI identities get these roles elsewhere."
  type        = bool
  default     = true
}

# --- Form --------------------------------------------------------------------------------------------

variable "function_instance_memory_mb" {
  description = "Memory per Flex Consumption instance. CPU scales with it."
  type        = number
  default     = 512

  validation {
    condition     = contains([512, 2048, 4096], var.function_instance_memory_mb)
    error_message = "function_instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "function_max_instances" {
  description = "Upper bound of instances the form scales out to; protects the bill during a spam wave."
  type        = number
  default     = 10

  validation {
    condition     = var.function_max_instances >= 1 && var.function_max_instances <= 1000
    error_message = "function_max_instances must be between 1 and 1000."
  }
}

variable "challenge_max_number" {
  description = "Difficulty of the proof-of-work bot check: the browser tries on average half this many hashes."
  type        = number
  default     = 100000

  validation {
    condition     = var.challenge_max_number >= 1000 && var.challenge_max_number <= 10000000
    error_message = "challenge_max_number must be between 1000 and 10000000."
  }
}

variable "hmac_secret_version" {
  description = "Increase to generate and store a new HMAC key for the bot check."
  type        = number
  default     = 1
}

variable "submission_retention_days" {
  description = "Days a form submission is kept before it is deleted. It holds personal data: keep only what you need."
  type        = number
  default     = 90

  validation {
    condition     = var.submission_retention_days >= 1
    error_message = "submission_retention_days must be at least 1."
  }
}

variable "function_storage_replication_type" {
  description = "Replication of the function's storage account (code package, host state, submissions)."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS", "GRS", "GZRS", "RAGRS", "RAGZRS"], var.function_storage_replication_type)
    error_message = "function_storage_replication_type must be a valid storage replication type."
  }
}

# --- Operations --------------------------------------------------------------------------------------

variable "log_retention_days" {
  description = "Log Analytics retention (Front Door access and WAF logs, function logs)."
  type        = number
  default     = 30
}

variable "delete_lock" {
  description = "Put a CanNotDelete lock on the resource group. Turn on in production."
  type        = bool
  default     = false
}
