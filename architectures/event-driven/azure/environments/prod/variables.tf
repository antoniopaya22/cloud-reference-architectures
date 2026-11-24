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
  default     = "github.com/acme/event-driven"
}

variable "app_image" {
  description = "Image built from src/app (orders service, relay, migrations)."
  type        = string
}

variable "container_registry_id" {
  description = "Azure Container Registry holding app_image; null if the image is public."
  type        = string
  default     = null
}

variable "orders_allowed_ip_ranges" {
  description = "Public CIDRs allowed to call the orders service. Empty keeps it internal."
  type        = list(string)
  default     = []
}

variable "postgres_admin_group" {
  description = "Entra ID group of people allowed to administer PostgreSQL."
  type = object({
    object_id    = string
    display_name = string
  })
  default = null
}

variable "communication_service" {
  description = "Existing Communication Services resource and verified sender for notification e-mails; null only logs them."
  type = object({
    id       = string
    endpoint = string
    sender   = string
  })
  default = null
}

variable "alert_email" {
  description = "Address that receives dead-letter alerts."
  type        = string
  default     = null
}

variable "key_vault_allowed_ip_ranges" {
  description = "Public IP ranges allowed to reach the Key Vault data plane (your runners' egress)."
  type        = list(string)
  default     = []
}
