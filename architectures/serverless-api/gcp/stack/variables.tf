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
  description = "Region of the function, the Firestore database, the key ring and the buckets (they must match for CMEK)."
  type        = string
  default     = "europe-west1"
}

variable "function_memory" {
  description = "Memory per function instance (Cloud Run format, e.g. 512Mi, 1Gi)."
  type        = string
  default     = "512Mi"
}

variable "function_cpu" {
  description = "vCPUs per instance. At least 1 is needed to serve more than one request at a time."
  type        = string
  default     = "1"
}

variable "function_max_instances" {
  description = "Upper bound of instances; with the per-instance concurrency it caps load on Firestore and the bill."
  type        = number
  default     = 5

  validation {
    condition     = var.function_max_instances >= 1 && var.function_max_instances <= 1000
    error_message = "function_max_instances must be between 1 and 1000."
  }
}

variable "function_concurrency" {
  description = "Requests one instance serves at the same time."
  type        = number
  default     = 10

  validation {
    condition     = var.function_concurrency >= 1 && var.function_concurrency <= 1000
    error_message = "function_concurrency must be between 1 and 1000."
  }
}

variable "deletion_protection" {
  description = "Protect the Firestore database from deletion. Turn on in production."
  type        = bool
  default     = false
}

variable "cors_allowed_origins" {
  description = "Origins allowed to call the API from a browser. Empty disables CORS."
  type        = list(string)
  default     = []
}
