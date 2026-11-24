variable "subscription_id" {
  description = "The management subscription: the provider runs here and the central workspace is created here."
  type        = string
}

variable "location" {
  description = "Azure region of the central workspace."
  type        = string
  default     = "westeurope"
}

variable "allowed_locations" {
  description = "Regions where resources may be created."
  type        = list(string)
  default     = ["westeurope", "northeurope"]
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

variable "subscriptions" {
  description = "Subscriptions: key => { subscription_id (optional), management_group, monthly_budget, workload (optional) }."
  type = map(object({
    subscription_id  = optional(string)
    management_group = string
    monthly_budget   = number
    workload         = optional(string, "Production")
  }))
}

variable "billing_scope_id" {
  description = "EA enrollment account or MCA invoice section used to create subscriptions; null to only adopt existing ones."
  type        = string
  default     = null
}

variable "group_role_assignments" {
  description = "Entra ID group role assignments: label => { principal_id, role, management_group }."
  type = map(object({
    principal_id     = string
    role             = string
    management_group = string
  }))
  default = {}
}

variable "budget_alert_emails" {
  description = "Who receives budget alerts."
  type        = list(string)
}
