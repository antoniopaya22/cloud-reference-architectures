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

variable "location" {
  description = "Region of the central workspace and of the policy assignments' managed identities."
  type        = string
}

variable "tags" {
  description = "Tags applied to every taggable resource (project, environment, managed-by, repository, case)."
  type        = map(string)
  default     = {}
}

variable "parent_management_group_id" {
  description = "Parent of the landing zone's top management group. Null means the tenant root group."
  type        = string
  default     = null
}

variable "subscriptions" {
  description = <<-EOT
    Subscriptions of the landing zone, keyed by a short name.
    subscription_id: an existing subscription to move into the hierarchy; leave it out to create one
    through a subscription alias (requires billing_scope_id). management_group is one of management,
    connectivity, identity, corp, online, sandbox, decommissioned.
  EOT
  type = map(object({
    subscription_id  = optional(string)
    management_group = string
    monthly_budget   = number
    workload         = optional(string, "Production")
  }))

  validation {
    condition     = alltrue([for s in values(var.subscriptions) : contains(["management", "connectivity", "identity", "corp", "online", "sandbox", "decommissioned"], s.management_group)])
    error_message = "management_group must be one of management, connectivity, identity, corp, online, sandbox, decommissioned."
  }
  validation {
    condition     = alltrue([for s in values(var.subscriptions) : s.subscription_id == null || can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", s.subscription_id))])
    error_message = "subscription_id must be a subscription GUID (without /subscriptions/)."
  }
  validation {
    condition     = alltrue([for s in values(var.subscriptions) : contains(["Production", "DevTest"], s.workload)])
    error_message = "workload must be Production or DevTest."
  }
  validation {
    condition     = alltrue([for s in values(var.subscriptions) : s.monthly_budget > 0])
    error_message = "monthly_budget must be greater than zero."
  }
}

variable "billing_scope_id" {
  description = <<-EOT
    Billing scope used to create subscriptions that have no subscription_id, e.g. an EA enrollment account
    (/providers/Microsoft.Billing/billingAccounts/<id>/enrollmentAccounts/<id>) or an MCA invoice section.
    Null disables subscription creation.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.billing_scope_id != null || alltrue([for s in values(var.subscriptions) : s.subscription_id != null])
    error_message = "every subscription without subscription_id needs billing_scope_id to be created."
  }
}

variable "allowed_locations" {
  description = "Regions where resources and resource groups may be created."
  type        = list(string)

  validation {
    condition     = length(var.allowed_locations) > 0
    error_message = "allow at least one location."
  }
}

variable "required_tags" {
  description = "Tag keys every resource group must carry."
  type        = list(string)
  default     = ["project", "environment", "managed-by", "repository", "case"]

  validation {
    condition     = alltrue([for k in var.required_tags : length(k) <= 12])
    error_message = "tag keys longer than 12 characters do not fit the 24-character assignment name require-tag-<key>."
  }
}

variable "defender_plans" {
  description = "Microsoft Defender for Cloud plans enabled on every subscription: arm, keyvaults, storage, servers, sql, containers."
  type        = list(string)
  default     = ["arm", "keyvaults", "storage"]

  validation {
    condition     = alltrue([for p in var.defender_plans : contains(["arm", "keyvaults", "storage", "servers", "sql", "containers"], p)])
    error_message = "defender_plans may contain arm, keyvaults, storage, servers, sql, containers."
  }
}

variable "log_retention_days" {
  description = "Retention of the central Log Analytics workspace."
  type        = number
  default     = 90

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "log_retention_days must be between 30 and 730."
  }
}

variable "log_daily_quota_gb" {
  description = "Daily ingestion cap of the workspace in GB; -1 for none. A cap protects the bill but drops data once reached."
  type        = number
  default     = -1
}

variable "budget_alert_emails" {
  description = "Addresses notified at 80% of a subscription's budget and when it is forecast to exceed it."
  type        = list(string)

  validation {
    condition     = length(var.budget_alert_emails) > 0
    error_message = "at least one budget alert address is required."
  }
}

variable "group_role_assignments" {
  description = <<-EOT
    Entra ID group role assignments on management groups, keyed by a free label.
    principal_id is the group's object ID; role a built-in or custom role name; management_group one of
    root, platform, management, connectivity, identity, landingzones, corp, online, sandbox, decommissioned.
  EOT
  type = map(object({
    principal_id     = string
    role             = string
    management_group = string
  }))
  default = {}

  validation {
    condition     = alltrue([for a in values(var.group_role_assignments) : can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", a.principal_id))])
    error_message = "principal_id must be the object ID (GUID) of an Entra ID group."
  }
  validation {
    condition = alltrue([for a in values(var.group_role_assignments) : contains(
      ["root", "platform", "management", "connectivity", "identity", "landingzones", "corp", "online", "sandbox", "decommissioned"], a.management_group
    )])
    error_message = "management_group must name a management group of this landing zone."
  }
}
