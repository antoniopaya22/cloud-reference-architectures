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
  default     = "github.com/acme/background-jobs"
}

variable "app_image" {
  description = "Image built from src/ (tag or digest). CI updates the running image afterwards; Terraform ignores later changes."
  type        = string
}

variable "acr_id" {
  description = "Resource ID of the Azure Container Registry holding app_image; null for a public image."
  type        = string
  default     = null
}

variable "alert_email" {
  description = "Address that receives the dead-letter and backlog alerts; null for none."
  type        = string
  default     = null
}
