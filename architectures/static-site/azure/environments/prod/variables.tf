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
  default     = "github.com/acme/static-site"
}

variable "live_release" {
  description = "Release Front Door serves (releases/<id>/ in the site storage). CI passes it on every deploy: -var live_release=<id>."
  type        = string
  default     = "initial"
}

variable "assets_path" {
  description = "Path of the content-hashed assets your generator emits (/assets/, /_astro/ …)."
  type        = string
  default     = "/assets/"
}

variable "deployer_ip_ranges" {
  description = "Public IPs/CIDRs of whoever uploads releases and publishes the function (storage firewall, function deployment endpoint)."
  type        = list(string)
  default     = []
}

variable "dns_zone_id" {
  description = "Azure DNS zone of the custom domain, so Front Door validates it there. null if the zone is elsewhere."
  type        = string
  default     = null
}

variable "custom_domain" {
  description = "Host name served with a Front Door managed certificate. Required in production."
  type        = string

  validation {
    condition     = var.custom_domain != ""
    error_message = "prod serves the site on its own domain."
  }
}
