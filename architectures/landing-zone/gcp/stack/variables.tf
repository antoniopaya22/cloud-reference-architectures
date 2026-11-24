variable "project" {
  description = "Short project or company name, used as the first part of every resource name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 lowercase letters, digits or hyphens and start with a letter."
  }
}

variable "environment" {
  description = "Environment name of the root applying the stack; the landing zone has a single root called org."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,9}$", var.environment))
    error_message = "environment must be 2-10 lowercase letters or digits."
  }
}

variable "org_id" {
  description = "Numeric ID of the Google Cloud organization."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{6,20}$", var.org_id))
    error_message = "org_id must be the numeric organization ID."
  }
}

variable "billing_account" {
  description = "Billing account ID (XXXXXX-XXXXXX-XXXXXX) linked to every project and scoping the budgets."
  type        = string

  validation {
    condition     = can(regex("^[0-9A-F]{6}-[0-9A-F]{6}-[0-9A-F]{6}$", var.billing_account))
    error_message = "billing_account must look like 012345-6789AB-CDEF01."
  }
}

variable "allowed_customer_ids" {
  description = "Cloud Identity / Workspace customer IDs (C0xxxxxxx) whose principals may be granted IAM roles."
  type        = list(string)

  validation {
    condition     = length(var.allowed_customer_ids) > 0 && alltrue([for c in var.allowed_customer_ids : can(regex("^C[0-9a-z]{7,}$", c))])
    error_message = "allowed_customer_ids must hold customer IDs such as C01abc23d."
  }
}

variable "allowed_locations" {
  description = "Value groups or locations allowed by gcp.resourceLocations, e.g. in:eu-locations."
  type        = list(string)
  default     = ["in:eu-locations"]
}

variable "projects" {
  description = <<-EOT
    Projects of the landing zone, keyed by a short name. folder is one of bootstrap, common, production,
    non-production, sandbox. project_id defaults to <project>-<key> and must be globally unique.
  EOT
  type = map(object({
    folder         = string
    monthly_budget = number
    services       = optional(list(string), [])
    project_id     = optional(string)
  }))

  validation {
    condition     = alltrue([for p in values(var.projects) : contains(["bootstrap", "common", "production", "non-production", "sandbox"], p.folder)])
    error_message = "folder must be one of bootstrap, common, production, non-production, sandbox."
  }
  validation {
    condition     = alltrue([for k, p in var.projects : can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", coalesce(p.project_id, "${var.project}-${k}")))])
    error_message = "project IDs (<project>-<key> unless project_id is set) must be 6-30 lowercase letters, digits or hyphens."
  }
  validation {
    condition     = alltrue([for p in values(var.projects) : p.monthly_budget > 0])
    error_message = "monthly_budget must be greater than zero."
  }
}

variable "logging_project_key" {
  description = "Key in projects of the project that holds the organization log bucket and the alert channels."
  type        = string
  default     = "logging"

  validation {
    condition     = contains(keys(var.projects), var.logging_project_key)
    error_message = "logging_project_key must be a key of projects."
  }
}

variable "log_bucket_location" {
  description = "Location of the organization log bucket (global, eu, us or a region)."
  type        = string
  default     = "eu"
}

variable "log_retention_days" {
  description = "Retention of the organization log bucket."
  type        = number
  default     = 365

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 3650
    error_message = "log_retention_days must be between 30 and 3650."
  }
}

variable "lock_log_bucket" {
  description = "Lock the log bucket's retention. Irreversible: nobody can shorten it or delete the bucket afterwards."
  type        = bool
  default     = false
}

variable "log_sink_filter" {
  description = "Which organization logs reach the central bucket. Default: every Cloud Audit Logs stream."
  type        = string
  default     = "log_id(\"cloudaudit.googleapis.com/activity\") OR log_id(\"cloudaudit.googleapis.com/system_event\") OR log_id(\"cloudaudit.googleapis.com/policy\") OR log_id(\"cloudaudit.googleapis.com/data_access\") OR log_id(\"cloudaudit.googleapis.com/access_transparency\")"
}

variable "folder_iam" {
  description = "Group role bindings on folders, keyed by a free label: { group (email), folder, roles }."
  type = map(object({
    group  = string
    folder = string
    roles  = list(string)
  }))
  default = {}

  validation {
    condition     = alltrue([for b in values(var.folder_iam) : contains(["bootstrap", "common", "production", "non-production", "sandbox"], b.folder)])
    error_message = "folder must be one of bootstrap, common, production, non-production, sandbox."
  }
  validation {
    condition     = alltrue([for b in values(var.folder_iam) : can(regex("^[^@\\s]+@[^@\\s]+\\.[a-z]{2,}$", b.group))])
    error_message = "group must be a group email address."
  }
}

variable "budget_currency" {
  description = "Currency of the billing account (budgets must use it)."
  type        = string
  default     = "EUR"
}

variable "budget_alert_emails" {
  description = "Addresses notified at 80% of a project's budget and when it is forecast to exceed it."
  type        = list(string)

  validation {
    condition     = length(var.budget_alert_emails) > 0
    error_message = "at least one budget alert address is required."
  }
}

variable "data_access_log_types" {
  description = "Data Access audit log types enabled organization-wide for all services: ADMIN_READ, DATA_READ, DATA_WRITE."
  type        = list(string)
  default     = ["ADMIN_READ"]

  validation {
    condition     = length(var.data_access_log_types) > 0 && alltrue([for t in var.data_access_log_types : contains(["ADMIN_READ", "DATA_READ", "DATA_WRITE"], t)])
    error_message = "data_access_log_types must contain ADMIN_READ, DATA_READ and/or DATA_WRITE."
  }
}
