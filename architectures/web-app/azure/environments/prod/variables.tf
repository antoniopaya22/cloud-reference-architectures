variable "subscription_id" {
  description = "The only subscription this root may touch; protects against applying to the wrong one."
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
  default     = "github.com/acme/web-app"
}

variable "api_image" {
  description = "API container image used when the container app is first created; CI deploys later ones."
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"
}

variable "deployer_ip_ranges" {
  description = "Public IPs/CIDRs of whoever runs Terraform and uploads the SPA (Key Vault and storage firewalls)."
  type        = list(string)
  default     = []
}
