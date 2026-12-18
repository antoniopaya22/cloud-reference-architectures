variable "subscription_id" {
  description = "The only subscription this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "location" {
  description = "Azure region (Defender for Storage malware scanning must be available there)."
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
  default     = "github.com/acme/file-processing"
}

variable "cors_allowed_origins" {
  description = "Browser origins allowed to call the API and upload to the incoming container."
  type        = list(string)
  default     = []
}

variable "api_auth_client_id" {
  description = "Client ID of the Entra ID app registration callers get tokens for. Null leaves the API open (uploads under public/)."
  type        = string
  default     = null
}

variable "alert_email" {
  description = "Address the alerts are sent to. Null leaves the action group without receivers."
  type        = string
  default     = null
}
