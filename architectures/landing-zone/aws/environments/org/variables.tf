variable "management_account_id" {
  description = "The organization's management account; the default provider refuses any other."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.management_account_id))
    error_message = "management_account_id must be a 12-digit account ID."
  }
}

variable "log_archive_account_id" {
  description = "ID of the log-archive account. Leave empty for the first, targeted apply that creates it."
  type        = string
  default     = ""

  validation {
    condition     = var.log_archive_account_id == "" || can(regex("^[0-9]{12}$", var.log_archive_account_id))
    error_message = "log_archive_account_id must be empty or a 12-digit account ID."
  }
}

variable "security_account_id" {
  description = "ID of the security account. Leave empty for the first, targeted apply that creates it."
  type        = string
  default     = ""

  validation {
    condition     = var.security_account_id == "" || can(regex("^[0-9]{12}$", var.security_account_id))
    error_message = "security_account_id must be empty or a 12-digit account ID."
  }
}

variable "region" {
  description = "Home region: Identity Center, the trail, GuardDuty and Security Hub administration."
  type        = string
  default     = "eu-west-1"
}

variable "allowed_regions" {
  description = "Regions member accounts may use."
  type        = list(string)
  default     = ["eu-west-1"]
}

variable "project" {
  description = "Short company or project name."
  type        = string
  default     = "acme"
}

variable "repository" {
  description = "Repository that owns this stack, recorded in the tags."
  type        = string
  default     = "github.com/acme/landing-zone"
}

variable "accounts" {
  description = "Member accounts: key => { email, ou, monthly_budget_usd }. See terraform.tfvars.example."
  type = map(object({
    email              = string
    ou                 = string
    monthly_budget_usd = number
  }))
}

variable "identity_center_assignments" {
  description = "Identity Center group assignments: label => { group, permission_set, accounts }."
  type = map(object({
    group          = string
    permission_set = string
    accounts       = list(string)
  }))
  default = {}
}

variable "budget_alert_emails" {
  description = "Who receives budget alerts."
  type        = list(string)
}
