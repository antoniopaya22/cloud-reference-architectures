variable "gcp_project_id" {
  description = "Google Cloud project this root deploys into."
  type        = string
}

variable "region" {
  description = "Region for Cloud Run, Cloud SQL, the documents bucket and the key ring."
  type        = string
  default     = "europe-west1"
}

variable "project" {
  description = "Short project name."
  type        = string
  default     = "acme"
}

variable "repository" {
  description = "Repository that owns this stack, recorded in the labels (lowercase, no dots or slashes)."
  type        = string
  default     = "github-com-acme-ai-rag"

  validation {
    condition     = can(regex("^[a-z0-9_-]{0,63}$", var.repository))
    error_message = "repository must be a valid label value: lowercase letters, digits, hyphens or underscores."
  }
}

variable "chat_model" {
  description = "Vertex AI publisher model that writes the answers."
  type        = string
  default     = "gemini-2.5-flash"
}

variable "invoker_members" {
  description = "Principals allowed to call the orchestrator: the service account of the authenticated front end."
  type        = list(string)
  default     = []
}

variable "db_admin_iam_users" {
  description = "Google user e-mails that get an IAM database login with cloudsqlsuperuser, to apply src/db/schema.sql."
  type        = list(string)
  default     = []
}

variable "log_prompts" {
  description = "Record prompt and answer text (traces, Model Armor sanitize logs). Keep false unless you have a legal basis and a retention plan."
  type        = bool
  default     = false
}
