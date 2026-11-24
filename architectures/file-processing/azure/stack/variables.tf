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
  description = "Azure region for every resource of the stack. Defender for Storage malware scanning must be available there."
  type        = string
  default     = "westeurope"
}

variable "tags" {
  description = "Tags applied to every taggable resource (project, environment, managed-by, repository, case)."
  type        = map(string)
  default     = {}
}

# --- Uploads -------------------------------------------------------------------------------------

variable "max_upload_mb" {
  description = "Largest file the API accepts and the processor handles. A SAS cannot cap size: the processor sends bigger blobs to review."
  type        = number
  default     = 20

  validation {
    condition     = var.max_upload_mb >= 1 && var.max_upload_mb <= 500
    error_message = "max_upload_mb must be between 1 and 500 (Document Intelligence accepts up to 500 MB on S0)."
  }
}

variable "upload_url_ttl_seconds" {
  description = "Lifetime of each upload SAS."
  type        = number
  default     = 300

  validation {
    condition     = var.upload_url_ttl_seconds >= 60 && var.upload_url_ttl_seconds <= 3600
    error_message = "upload_url_ttl_seconds must be between 60 and 3600."
  }
}

variable "cors_allowed_origins" {
  description = "Browser origins allowed to call the API and to PUT uploads straight into the incoming container. Empty disables CORS."
  type        = list(string)
  default     = []
}

variable "api_auth_client_id" {
  description = "Client ID of an Entra ID app registration callers must get tokens for. Set it to turn on App Service authentication; the caller's object ID becomes the tenant prefix. Null leaves the API open and every upload lands under \"public/\"."
  type        = string
  default     = null

  validation {
    condition     = var.api_auth_client_id == null || can(regex("^[0-9a-f-]{36}$", var.api_auth_client_id))
    error_message = "api_auth_client_id must be a GUID."
  }
}

# --- Retention -----------------------------------------------------------------------------------

variable "incoming_retention_days" {
  description = "Days after which anything still in the incoming container is deleted: uploads never scanned, not scanned (Not Scanned/Error) or sent to review."
  type        = number
  default     = 2

  validation {
    condition     = var.incoming_retention_days >= 1 && var.incoming_retention_days <= 30
    error_message = "incoming_retention_days must be between 1 and 30."
  }
}

variable "quarantine_retention_days" {
  description = "Days malicious files stay in the quarantine container for investigation."
  type        = number
  default     = 30

  validation {
    condition     = var.quarantine_retention_days >= 1
    error_message = "quarantine_retention_days must be at least 1."
  }
}

variable "clean_retention_days" {
  description = "Days clean originals are kept after processing (the extracted text stays in the table)."
  type        = number
  default     = 30

  validation {
    condition     = var.clean_retention_days >= 1
    error_message = "clean_retention_days must be at least 1."
  }
}

variable "blob_soft_delete_days" {
  description = "Soft-delete window for blobs and containers in both data accounts."
  type        = number
  default     = 7

  validation {
    condition     = var.blob_soft_delete_days >= 1 && var.blob_soft_delete_days <= 365
    error_message = "blob_soft_delete_days must be between 1 and 365."
  }
}

# --- Scanning and OCR ------------------------------------------------------------------------------

variable "malware_scan_cap_gb_per_month" {
  description = "Monthly cap on GB scanned by Defender for Storage on the uploads account; scanning stops above it and files go to review. -1 means no cap."
  type        = number
  default     = 100

  validation {
    condition     = var.malware_scan_cap_gb_per_month == -1 || var.malware_scan_cap_gb_per_month >= 1
    error_message = "malware_scan_cap_gb_per_month must be -1 (no cap) or at least 1."
  }
}

variable "event_grid_local_auth_enabled" {
  description = "Keep key (SAS) publishing enabled on the scan-results topic. Microsoft documents Defender publishing with its own identity but still shows the topic key in its setup steps; turn it off once you have seen scan results arrive with it disabled."
  type        = bool
  default     = true
}

variable "document_intelligence_sku" {
  description = "Document Intelligence pricing tier. F0 (free, one per subscription) only reads the first two pages of each document."
  type        = string
  default     = "S0"

  validation {
    condition     = contains(["F0", "S0"], var.document_intelligence_sku)
    error_message = "document_intelligence_sku must be F0 or S0."
  }
}

# --- Compute -------------------------------------------------------------------------------------

variable "api_instance_memory_mb" {
  description = "Memory per Flex Consumption instance of the API app."
  type        = number
  default     = 512

  validation {
    condition     = contains([512, 2048, 4096], var.api_instance_memory_mb)
    error_message = "api_instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "api_max_instances" {
  description = "Upper bound of API instances; protects the table and the bill."
  type        = number
  default     = 10

  validation {
    condition     = var.api_max_instances >= 1 && var.api_max_instances <= 1000
    error_message = "api_max_instances must be between 1 and 1000."
  }
}

variable "processor_instance_memory_mb" {
  description = "Memory per Flex Consumption instance of the processor; it holds one file in memory per message."
  type        = number
  default     = 2048

  validation {
    condition     = contains([512, 2048, 4096], var.processor_instance_memory_mb)
    error_message = "processor_instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "processor_max_instances" {
  description = "Upper bound of processor instances. With the queue batch size it caps concurrent calls to Document Intelligence (S0 allows 15 analyze requests per second by default)."
  type        = number
  default     = 4

  validation {
    condition     = var.processor_max_instances >= 1 && var.processor_max_instances <= 1000
    error_message = "processor_max_instances must be between 1 and 1000."
  }
}

# --- Operations ----------------------------------------------------------------------------------

variable "storage_replication_type" {
  description = "Replication of the four storage accounts."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS"], var.storage_replication_type)
    error_message = "storage_replication_type must be LRS or ZRS."
  }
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

variable "alert_email" {
  description = "Address the alerts are sent to. Null creates the action group without receivers (attach your own)."
  type        = string
  default     = null

  validation {
    condition     = var.alert_email == null || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be an e-mail address."
  }
}

variable "deletion_protection" {
  description = "Put a CanNotDelete lock on the files account (results table, clean originals, quarantine). Turn on in production."
  type        = bool
  default     = false
}

variable "key_vault_allowed_ip_ranges" {
  description = "Public IP ranges (CIDR) allowed to reach the Key Vault data plane. Empty leaves the firewall open and relies on Entra ID RBAC."
  type        = list(string)
  default     = []
}
