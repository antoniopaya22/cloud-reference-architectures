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
  description = "Region of the buckets, functions, scanner, Firestore database and stack key (they must match for CMEK and Eventarc)."
  type        = string
  default     = "europe-west1"
}

variable "documentai_location" {
  description = "Document AI multi-region for the OCR processor: eu or us. Pick the one that contains region."
  type        = string
  default     = "eu"

  validation {
    condition     = contains(["eu", "us"], var.documentai_location)
    error_message = "documentai_location must be eu or us."
  }
}

variable "scanner_image" {
  description = "Image of the ClamAV malware scanner built from GoogleCloudPlatform/docker-clamav-malware-scanner (see README), e.g. europe-west1-docker.pkg.dev/<project>/<repo>/malware-scanner@sha256:…"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9.-]+-docker\\.pkg\\.dev/[^\\s]+$", var.scanner_image))
    error_message = "scanner_image must be an Artifact Registry image (<region>-docker.pkg.dev/…)."
  }
}

variable "scanner_min_instances" {
  description = "Warm scanner instances. clamd needs minutes to load signatures, so 0 makes the first scan after idle wait and Pub/Sub redeliver."
  type        = number
  default     = 1

  validation {
    condition     = var.scanner_min_instances >= 0 && var.scanner_min_instances <= 10
    error_message = "scanner_min_instances must be between 0 and 10."
  }
}

variable "scanner_max_instances" {
  description = "Upper bound of scanner instances (each scans up to 20 files at a time)."
  type        = number
  default     = 3

  validation {
    condition     = var.scanner_max_instances >= 1 && var.scanner_max_instances <= 100
    error_message = "scanner_max_instances must be between 1 and 100."
  }
}

variable "scanner_memory" {
  description = "Memory per scanner instance; ClamAV signatures need at least 4Gi."
  type        = string
  default     = "4Gi"
}

variable "api_max_instances" {
  description = "Upper bound of API instances."
  type        = number
  default     = 5

  validation {
    condition     = var.api_max_instances >= 1 && var.api_max_instances <= 1000
    error_message = "api_max_instances must be between 1 and 1000."
  }
}

variable "processor_max_instances" {
  description = "Upper bound of processor instances (one file each); keeps Document AI under its quota and caps the bill."
  type        = number
  default     = 5

  validation {
    condition     = var.processor_max_instances >= 1 && var.processor_max_instances <= 1000
    error_message = "processor_max_instances must be between 1 and 1000."
  }
}

variable "processor_memory" {
  description = "Memory per processor instance (Cloud Run format). The whole file is held in memory."
  type        = string
  default     = "512Mi"
}

variable "max_upload_mb" {
  description = "Largest file the signed URL accepts (x-goog-content-length-range). Document AI online processing takes up to 20 MB."
  type        = number
  default     = 20

  validation {
    condition     = var.max_upload_mb >= 1 && var.max_upload_mb <= 20
    error_message = "max_upload_mb must be between 1 and 20 (Document AI online request limit)."
  }
}

variable "upload_url_ttl_seconds" {
  description = "Lifetime of a signed upload URL."
  type        = number
  default     = 300

  validation {
    condition     = var.upload_url_ttl_seconds >= 60 && var.upload_url_ttl_seconds <= 3600
    error_message = "upload_url_ttl_seconds must be between 60 and 3600."
  }
}

variable "pending_ttl_hours" {
  description = "Records of uploads that never arrive are deleted by Firestore TTL after this many hours."
  type        = number
  default     = 24
}

variable "incoming_retention_days" {
  description = "Objects still in the incoming bucket after this many days were never scanned and are deleted."
  type        = number
  default     = 2

  validation {
    condition     = var.incoming_retention_days >= 1
    error_message = "incoming_retention_days must be at least 1."
  }
}

variable "clean_retention_days" {
  description = "Days the original of a clean file is kept after upload."
  type        = number
  default     = 30
}

variable "quarantine_retention_days" {
  description = "Days an infected file is kept for investigation before deletion."
  type        = number
  default     = 30
}

variable "allow_unauthenticated" {
  description = "Let anyone call the API (demo only). Uploads then share the tenant prefix \"public\"."
  type        = bool
  default     = false
}

variable "api_invokers" {
  description = "Principals allowed to call the API (roles/run.invoker), e.g. group:uploaders@example.com or a client service account."
  type        = list(string)
  default     = []
}

variable "cors_allowed_origins" {
  description = "Origins allowed to call the API and upload to the incoming bucket from a browser. Empty disables CORS."
  type        = list(string)
  default     = []
}

variable "alert_email" {
  description = "Address that receives alert notifications. Null creates the alert policies without a channel."
  type        = string
  default     = null
}

variable "event_age_alert_seconds" {
  description = "Alert when an Eventarc event has waited this long for delivery."
  type        = number
  default     = 900
}

variable "deletion_protection" {
  description = "Protect the Firestore database and the scanner service from deletion and keep bucket contents on destroy. Turn on in production."
  type        = bool
  default     = false
}
