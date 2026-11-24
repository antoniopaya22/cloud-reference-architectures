variable "gcp_project_id" {
  description = "Seed project in the bootstrap folder that Terraform runs from (APIs enabled, quota and billing for API calls)."
  type        = string
}

variable "region" {
  description = "Default region."
  type        = string
  default     = "europe-west1"
}

variable "org_id" {
  description = "Numeric organization ID (gcloud organizations list)."
  type        = string
}

variable "billing_account" {
  description = "Billing account ID linked to every project."
  type        = string
}

variable "allowed_customer_ids" {
  description = "Directory customer IDs allowed in IAM policies (gcloud organizations describe <org> → owner.directoryCustomerId)."
  type        = list(string)
}

variable "allowed_locations" {
  description = "Allowed resource locations."
  type        = list(string)
  default     = ["in:eu-locations"]
}

variable "project" {
  description = "Short company or project name."
  type        = string
  default     = "acme"
}

variable "repository_label" {
  description = "Repository that owns this stack, as a label value (lowercase, no dots or slashes)."
  type        = string
  default     = "github-com-acme-landing-zone"
}

variable "projects" {
  description = "Projects: key => { folder, monthly_budget, services (optional), project_id (optional) }."
  type = map(object({
    folder         = string
    monthly_budget = number
    services       = optional(list(string), [])
    project_id     = optional(string)
  }))
}

variable "folder_iam" {
  description = "Group bindings on folders: label => { group, folder, roles }."
  type = map(object({
    group  = string
    folder = string
    roles  = list(string)
  }))
  default = {}
}

variable "budget_alert_emails" {
  description = "Who receives budget alerts."
  type        = list(string)
}

variable "budget_currency" {
  description = "Currency of the billing account."
  type        = string
  default     = "EUR"
}
