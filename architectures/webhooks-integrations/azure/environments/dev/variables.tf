variable "subscription_id" {
  description = "The only subscription this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "westeurope"
}

variable "project" {
  description = "Short project name."
  type        = string
  default     = "acme"
}

variable "repository" {
  description = "Repository that owns this stack, recorded in the tags."
  type        = string
  default     = "github.com/acme/webhooks-integrations"
}

variable "webhook_providers" {
  description = "Providers that may send webhooks; each gets POST /webhooks/<provider> and its own signing secret."
  type        = set(string)
  default     = ["example"]
}

variable "target_url" {
  description = "Third-party HTTPS endpoint the processor forwards each event to. Null only logs the event."
  type        = string
  default     = null
}

variable "alert_email" {
  description = "Address that receives dead-letter and backlog alerts."
  type        = string
  default     = null
}

variable "grant_deployer_secrets_officer" {
  description = "Grant the identity running Terraform Key Vault Secrets Officer on the vault (to write the initial signing secrets). Set false in CI when the role comes from elsewhere."
  type        = bool
  default     = true
}
