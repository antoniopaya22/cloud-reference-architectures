variable "project" {
  description = "Short project name, used as the first part of every resource name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 lowercase letters, digits or hyphens and start with a letter."
  }
}

variable "environment" {
  description = "Environment name (dev, prod …)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,9}$", var.environment))
    error_message = "environment must be 2-10 lowercase letters or digits."
  }
}

# --- models and guardrails ---------------------------------------------------

variable "chat_model" {
  description = "Vertex AI publisher model that writes the answer (Gemini on Agent Platform), e.g. gemini-2.5-flash. Check its lifecycle page: publisher models are retired on a schedule."
  type        = string
  default     = "gemini-2.5-flash"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.@-]{2,62}$", var.chat_model))
    error_message = "chat_model must be a publisher model id such as gemini-2.5-flash."
  }
}

variable "embedding_model" {
  description = "Vertex AI embedding model used by both ingestion and queries. Changing it means re-indexing the whole corpus."
  type        = string
  default     = "gemini-embedding-001"
}

variable "embedding_dim" {
  description = "Embedding dimensions (output_dimensionality). Must match vector(N) in src/db/schema.sql; pgvector HNSW indexes take at most 2000."
  type        = number
  default     = 768

  validation {
    condition     = var.embedding_dim >= 64 && var.embedding_dim <= 2000
    error_message = "embedding_dim must be between 64 and 2000 (HNSW limit of the vector type)."
  }
}

variable "vertex_location" {
  description = "Vertex AI location for the models (a region or \"global\"). null uses the stack's region."
  type        = string
  default     = null
}

variable "model_armor_location" {
  description = "Location of the Model Armor template. null uses the stack's region; check Model Armor's supported locations."
  type        = string
  default     = null
}

variable "model_armor_confidence" {
  description = "Minimum confidence at which Model Armor's prompt-injection and responsible-AI filters match: LOW_AND_ABOVE, MEDIUM_AND_ABOVE or HIGH."
  type        = string
  default     = "MEDIUM_AND_ABOVE"

  validation {
    condition     = contains(["LOW_AND_ABOVE", "MEDIUM_AND_ABOVE", "HIGH"], var.model_armor_confidence)
    error_message = "model_armor_confidence must be LOW_AND_ABOVE, MEDIUM_AND_ABOVE or HIGH."
  }
}

variable "top_k" {
  description = "Chunks retrieved per question. Retrieved context is input tokens on every call: this is a cost setting."
  type        = number
  default     = 5

  validation {
    condition     = var.top_k >= 1 && var.top_k <= 50
    error_message = "top_k must be between 1 and 50."
  }
}

variable "log_prompts" {
  description = "Record prompt and answer text in traces and Model Armor sanitize logs. Off by default for privacy; turn on only with a legal basis and a retention plan."
  type        = bool
  default     = false
}

# --- orchestrator ------------------------------------------------------------

variable "invoker_members" {
  description = "Principals allowed to call the orchestrator (roles/run.invoker), normally only the service account of the authenticated front end that sets the caller-groups header."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for m in var.invoker_members : can(regex("^(serviceAccount|group|user|principal|principalSet):", m))])
    error_message = "invoker_members must be IAM members such as serviceAccount:chat-frontend@acme-prod.iam.gserviceaccount.com; allUsers and allAuthenticatedUsers are not accepted."
  }
}

variable "caller_groups_header" {
  description = "Request header, set by the trusted front end, that carries the caller's groups (comma-separated)."
  type        = string
  default     = "X-Caller-Groups"
}

variable "orchestrator_ingress" {
  description = "Cloud Run ingress of the orchestrator. INGRESS_TRAFFIC_ALL still requires an IAM identity from invoker_members; use INGRESS_TRAFFIC_INTERNAL_ONLY when the front end runs in this VPC."
  type        = string
  default     = "INGRESS_TRAFFIC_ALL"

  validation {
    condition     = contains(["INGRESS_TRAFFIC_ALL", "INGRESS_TRAFFIC_INTERNAL_ONLY", "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"], var.orchestrator_ingress)
    error_message = "orchestrator_ingress must be a Cloud Run v2 ingress value."
  }
}

variable "orchestrator_image" {
  description = "Orchestrator image for the first deployment (built from src/orchestrator). CI deploys new images afterwards; Terraform ignores the change."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "orchestrator_cpu" {
  description = "vCPU per orchestrator instance."
  type        = string
  default     = "1"
}

variable "orchestrator_memory" {
  description = "Memory per orchestrator instance."
  type        = string
  default     = "512Mi"
}

variable "orchestrator_min_instances" {
  description = "Instances kept warm. 0 scales to zero and accepts cold starts."
  type        = number
  default     = 0
}

variable "orchestrator_max_instances" {
  description = "Upper bound of orchestrator instances: caps database connections, model spend and the bill."
  type        = number
  default     = 3

  validation {
    condition     = var.orchestrator_max_instances >= 1 && var.orchestrator_max_instances <= 100
    error_message = "orchestrator_max_instances must be between 1 and 100."
  }
}

# --- ingestion ---------------------------------------------------------------

variable "ingest_image" {
  description = "Ingestion job image for the first deployment (built from src/ingest). CI deploys new images afterwards; Terraform ignores the change."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/job:latest"
}

variable "ingest_memory" {
  description = "Memory per ingestion task."
  type        = string
  default     = "1Gi"
}

variable "ingest_timeout" {
  description = "Maximum run time of one ingestion task (a full re-index of a large corpus needs more)."
  type        = string
  default     = "1800s"
}

variable "docs_noncurrent_days" {
  description = "Days a replaced or deleted source document version is kept before it is purged."
  type        = number
  default     = 30
}

# --- network and database ----------------------------------------------------

variable "subnet_cidrs" {
  description = "Ranges of the VPC: `run` for Cloud Run Direct VPC egress (service and job), `services` for Private Service Access (Cloud SQL)."
  type = object({
    run      = string
    services = string
  })
  default = {
    run      = "10.30.0.0/24"
    services = "10.40.0.0/20"
  }

  validation {
    condition     = alltrue([for c in values(var.subnet_cidrs) : can(cidrhost(c, 0))])
    error_message = "every entry of subnet_cidrs must be a valid CIDR block."
  }
}

variable "db_tier" {
  description = "Cloud SQL machine tier (Enterprise edition). pgvector HNSW indexes should fit in memory."
  type        = string
  default     = "db-custom-1-3840"
}

variable "db_high_availability" {
  description = "REGIONAL (standby in a second zone, automatic failover) instead of ZONAL."
  type        = bool
  default     = false
}

variable "db_disk_size_gb" {
  description = "Initial SSD size; it grows automatically."
  type        = number
  default     = 10
}

variable "db_backup_retention" {
  description = "Number of daily backups kept."
  type        = number
  default     = 7
}

variable "db_admin_iam_users" {
  description = "Google user e-mails that get an IAM database login with cloudsqlsuperuser, to apply src/db/schema.sql."
  type        = list(string)
  default     = []
}

variable "deletion_protection" {
  description = "Protect the database, the orchestrator, the job and the documents bucket from deletion. Turn on in production."
  type        = bool
  default     = false
}
