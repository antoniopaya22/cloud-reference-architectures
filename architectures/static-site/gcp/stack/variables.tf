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

# --- edge --------------------------------------------------------------------

variable "domain" {
  description = "Public host name (e.g. www.example.com) for the Google-managed certificate. Empty serves plain HTTP on the load balancer IP: trials only."
  type        = string
  default     = ""

  validation {
    condition     = var.domain == "" || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.domain))
    error_message = "domain must be empty or a lowercase host name such as www.example.com."
  }
}

variable "live_release" {
  description = "Release the load balancer serves (releases/<id>/ in the site bucket). CI changes it on deploy; set it back to roll back."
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

variable "html_cache_seconds" {
  description = "How long Cloud CDN keeps a page. Browsers always revalidate; this bounds how long a deploy takes to show."
  type        = number
  default     = 300

  validation {
    condition     = var.html_cache_seconds >= 0 && var.html_cache_seconds <= 86400
    error_message = "html_cache_seconds must be between 0 and 86400."
  }
}

variable "content_security_policy" {
  description = "Content-Security-Policy sent with every response. The default allows the form widget's web worker."
  type        = string
  default     = "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; script-src 'self'; worker-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
}

variable "rate_limit_per_minute" {
  description = "Requests per minute one client IP may send to /api/ before Cloud Armor bans it for ten minutes."
  type        = number
  default     = 20

  validation {
    condition     = var.rate_limit_per_minute >= 1
    error_message = "rate_limit_per_minute must be at least 1."
  }
}

# --- form --------------------------------------------------------------------

variable "function_memory" {
  description = "Memory of the form function (CPU follows it)."
  type        = string
  default     = "256Mi"
}

variable "function_max_instances" {
  description = "Upper bound of form instances; protects the bill during a spam wave."
  type        = number
  default     = 5

  validation {
    condition     = var.function_max_instances >= 1
    error_message = "function_max_instances must be at least 1."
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
  description = "Bump to generate and store a new HMAC key for the bot check (new instances pick it up)."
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

# --- operations --------------------------------------------------------------

variable "deletion_protection" {
  description = "Keep non-empty buckets (site releases, submissions) on destroy. Turn on in production."
  type        = bool
  default     = false
}
