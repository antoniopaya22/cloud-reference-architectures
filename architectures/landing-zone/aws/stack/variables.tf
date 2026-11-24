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

variable "region" {
  description = "Home region, the same as the management-account provider's: trail, GuardDuty and Security Hub administration."
  type        = string
}

variable "tags" {
  description = "Tags for the member-account providers; pass the same map as the root provider's default_tags."
  type        = map(string)
  default     = {}
}

variable "log_archive_account_id" {
  description = "ID of the log-archive account. Empty only for the first, targeted apply that creates the accounts."
  type        = string
  default     = ""

  validation {
    condition     = var.log_archive_account_id == "" || can(regex("^[0-9]{12}$", var.log_archive_account_id))
    error_message = "log_archive_account_id must be empty or a 12-digit account ID."
  }
}

variable "security_account_id" {
  description = "ID of the security account. Empty only for the first, targeted apply that creates the accounts."
  type        = string
  default     = ""

  validation {
    condition     = var.security_account_id == "" || can(regex("^[0-9]{12}$", var.security_account_id))
    error_message = "security_account_id must be empty or a 12-digit account ID."
  }
}

variable "member_role_name" {
  description = "Role created by Organizations in each new account and assumed from the management account."
  type        = string
  default     = "OrganizationAccountAccessRole"
}

variable "accounts" {
  description = <<-EOT
    Member accounts, keyed by a short name (the account is called <project>-<key>).
    ou is one of security, infrastructure, prod, nonprod, sandbox, suspended.
    Each email must be unique across AWS and reach a person: it becomes the account's root address.
  EOT
  type = map(object({
    email              = string
    ou                 = string
    monthly_budget_usd = number
  }))

  validation {
    condition     = alltrue([for k, a in var.accounts : contains(["security", "infrastructure", "prod", "nonprod", "sandbox", "suspended"], a.ou)])
    error_message = "every account ou must be one of security, infrastructure, prod, nonprod, sandbox, suspended."
  }
  validation {
    condition     = alltrue([for k, a in var.accounts : can(regex("^[^@\\s]+@[^@\\s]+\\.[a-z]{2,}$", a.email))])
    error_message = "every account needs a valid email address."
  }
  validation {
    condition     = length(distinct([for a in values(var.accounts) : lower(a.email)])) == length(var.accounts)
    error_message = "account emails must be unique."
  }
  validation {
    condition     = alltrue([for k in keys(var.accounts) : can(regex("^[a-z][a-z0-9-]{1,30}$", k))])
    error_message = "account keys must be lowercase letters, digits or hyphens."
  }
  validation {
    condition     = alltrue([for a in values(var.accounts) : a.monthly_budget_usd > 0])
    error_message = "monthly_budget_usd must be greater than zero."
  }
}

variable "log_archive_account_key" {
  description = "Key in accounts of the account that stores the organization trail."
  type        = string
  default     = "log-archive"

  validation {
    condition     = contains(keys(var.accounts), var.log_archive_account_key)
    error_message = "log_archive_account_key must be a key of accounts."
  }
}

variable "security_account_key" {
  description = "Key in accounts of the delegated administrator for GuardDuty and Security Hub."
  type        = string
  default     = "security"

  validation {
    condition     = contains(keys(var.accounts), var.security_account_key)
    error_message = "security_account_key must be a key of accounts."
  }
}

variable "allowed_regions" {
  description = "Regions member accounts may use. Global services are exempt (see policies.tf)."
  type        = list(string)

  validation {
    condition     = length(var.allowed_regions) > 0 && alltrue([for r in var.allowed_regions : can(regex("^[a-z]{2}(-gov)?-[a-z]+-[0-9]$", r))])
    error_message = "allowed_regions must hold at least one region name such as eu-west-1."
  }
}

variable "scp_exempt_role_names" {
  description = "Roles not bound by the region and security-service guardrails: the role Terraform uses in member accounts."
  type        = list(string)
  default     = ["OrganizationAccountAccessRole"]
}

variable "log_retention_days" {
  description = "Days the organization trail is kept in the log-archive bucket."
  type        = number
  default     = 365

  validation {
    condition     = var.log_retention_days >= 90
    error_message = "keep at least 90 days of audit logs."
  }
}

variable "log_object_lock_days" {
  description = "Object Lock retention for trail objects. 0 disables Object Lock; it can only be turned on when the bucket is created."
  type        = number
  default     = 0

  validation {
    condition     = var.log_object_lock_days >= 0 && var.log_object_lock_days <= var.log_retention_days
    error_message = "log_object_lock_days must be between 0 and log_retention_days."
  }
}

variable "log_object_lock_mode" {
  description = "GOVERNANCE lets principals with s3:BypassGovernanceRetention delete early; COMPLIANCE lets nobody, not even root."
  type        = string
  default     = "GOVERNANCE"

  validation {
    condition     = contains(["GOVERNANCE", "COMPLIANCE"], var.log_object_lock_mode)
    error_message = "log_object_lock_mode must be GOVERNANCE or COMPLIANCE."
  }
}

variable "identity_center_assignments" {
  description = <<-EOT
    Who gets which permission set where, keyed by a free label.
    group is the display name of an IAM Identity Center group (synced from your IdP or created there);
    permission_set is Admin, PowerUser, ReadOnly or Billing; accounts are keys of accounts or "management".
  EOT
  type = map(object({
    group          = string
    permission_set = string
    accounts       = list(string)
  }))
  default = {}

  validation {
    condition     = alltrue([for a in values(var.identity_center_assignments) : contains(["Admin", "PowerUser", "ReadOnly", "Billing"], a.permission_set)])
    error_message = "permission_set must be Admin, PowerUser, ReadOnly or Billing."
  }
  validation {
    condition = alltrue(flatten([
      for a in values(var.identity_center_assignments) : [for acc in a.accounts : acc == "management" || contains(keys(var.accounts), acc)]
    ]))
    error_message = "assignment accounts must be keys of accounts or \"management\"."
  }
}

variable "budget_alert_emails" {
  description = "Addresses notified when an account reaches 80% of its budget or is forecast to exceed it."
  type        = list(string)

  validation {
    condition     = length(var.budget_alert_emails) > 0
    error_message = "at least one budget alert address is required."
  }
}

variable "allowed_environments" {
  description = "Values accepted for the environment tag on resource types listed in tag_policy_enforced_for."
  type        = list(string)
  default     = ["dev", "test", "prod", "org", "sandbox"]
}

variable "tag_policy_enforced_for" {
  description = "Resource types where a non-compliant environment value is rejected instead of only reported."
  type        = list(string)
  default     = ["ec2:ALL_SUPPORTED"]
}
