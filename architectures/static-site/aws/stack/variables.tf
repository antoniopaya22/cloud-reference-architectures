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

variable "aliases" {
  description = "Custom domain names for the distribution. Needs cloudfront_certificate_arn."
  type        = list(string)
  default     = []
}

variable "cloudfront_certificate_arn" {
  description = "ACM certificate in us-east-1 covering aliases. null uses the *.cloudfront.net certificate."
  type        = string
  default     = null

  validation {
    condition     = var.cloudfront_certificate_arn == null || can(regex("^arn:aws:acm:us-east-1:", var.cloudfront_certificate_arn))
    error_message = "CloudFront only accepts ACM certificates from us-east-1."
  }
}

variable "price_class" {
  description = "CloudFront price class (which edge locations serve the site)."
  type        = string
  default     = "PriceClass_100"

  validation {
    condition     = contains(["PriceClass_100", "PriceClass_200", "PriceClass_All"], var.price_class)
    error_message = "price_class must be PriceClass_100, PriceClass_200 or PriceClass_All."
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

variable "initial_release" {
  description = "Release the edge serves until CI publishes the first one. CI owns the value afterwards (see README)."
  type        = string
  default     = "initial"

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]{1,64}$", var.initial_release))
    error_message = "initial_release must be 1-64 letters, digits, dots, hyphens or underscores."
  }
}

variable "html_edge_ttl_seconds" {
  description = "How long the edge keeps a page of one release. Each release has its own cache keys, so this never delays a deploy; browsers always revalidate."
  type        = number
  default     = 3600

  validation {
    condition     = var.html_edge_ttl_seconds >= 0 && var.html_edge_ttl_seconds <= 31536000
    error_message = "html_edge_ttl_seconds must be between 0 and 31536000."
  }
}

variable "content_security_policy" {
  description = "Content-Security-Policy sent with every page. The default allows the form widget's web worker."
  type        = string
  default     = "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; script-src 'self'; worker-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
}

variable "waf_rate_limit" {
  description = "Requests per 5 minutes allowed from one IP to the whole site before WAF blocks it."
  type        = number
  default     = 2000

  validation {
    condition     = var.waf_rate_limit >= 10
    error_message = "AWS WAF rate-based rules need a limit of at least 10."
  }
}

variable "form_rate_limit" {
  description = "Requests per 5 minutes allowed from one IP to /api/ before WAF blocks it."
  type        = number
  default     = 50

  validation {
    condition     = var.form_rate_limit >= 10
    error_message = "AWS WAF rate-based rules need a limit of at least 10."
  }
}

# --- form --------------------------------------------------------------------

variable "lambda_memory_mb" {
  description = "Memory for the form function. CPU scales with it."
  type        = number
  default     = 256
}

variable "lambda_reserved_concurrency" {
  description = "Upper bound of concurrent executions of the form function; protects the bill during a spam wave."
  type        = number
  default     = 5

  validation {
    condition     = var.lambda_reserved_concurrency >= 1
    error_message = "lambda_reserved_concurrency must be at least 1 (0 would disable the form)."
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
  description = "Bump to generate and store a new HMAC key for the bot check (challenges issued before stop verifying)."
  type        = number
  default     = 1
}

variable "submission_retention_days" {
  description = "Days a form submission is kept before it expires. It holds personal data: keep only what you need."
  type        = number
  default     = 90

  validation {
    condition     = var.submission_retention_days >= 1
    error_message = "submission_retention_days must be at least 1."
  }
}

# --- operations --------------------------------------------------------------

variable "log_retention_days" {
  description = "Retention of function and WAF logs."
  type        = number
  default     = 30
}

variable "force_destroy" {
  description = "Let terraform destroy delete non-empty buckets (site releases and submissions). Keep false in production."
  type        = bool
  default     = false
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary attached to every role this stack creates. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
