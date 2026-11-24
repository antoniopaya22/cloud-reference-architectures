variable "subscription_id" {
  description = "The only subscription this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "location" {
  description = "Azure region; it must offer the chosen models with the chosen deployment type."
  type        = string
  default     = "swedencentral"
}

variable "project" {
  description = "Short project name."
  type        = string
  default     = "acme"
}

variable "repository" {
  description = "Repository that owns this stack, recorded in the tags."
  type        = string
  default     = "github.com/acme/ai-rag"
}

variable "deployer_ip_ranges" {
  description = "Public IP ranges (CIDR) of the people or runners that apply the stack and upload documents."
  type        = list(string)
  default     = []
}

variable "container_registry_id" {
  description = "Azure Container Registry with the orchestrator and ingest images; null uses the placeholder image."
  type        = string
  default     = null
}

variable "orchestrator_image" {
  description = "Orchestrator image for the first revision (CI deploys later ones)."
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"
}

variable "ingest_image" {
  description = "Ingestion and index setup image."
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"
}
