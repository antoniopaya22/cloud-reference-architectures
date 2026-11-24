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

variable "location" {
  description = "Azure region for every resource of the stack. It must offer the chosen models and deployment type."
  type        = string
  default     = "swedencentral"
}

variable "tags" {
  description = "Tags applied to every taggable resource (project, environment, managed-by, repository, case)."
  type        = map(string)
  default     = {}
}

# --- network -----------------------------------------------------------------

variable "vnet_cidr" {
  description = "Address space of the VNet. The Container Apps environment takes a /23 and private endpoints a /24 from it."
  type        = string
  default     = "10.40.0.0/16"

  validation {
    condition     = can(cidrhost(var.vnet_cidr, 0)) && tonumber(split("/", var.vnet_cidr)[1]) <= 20
    error_message = "vnet_cidr must be a valid IPv4 CIDR of /20 or larger."
  }
}

variable "public_ingress" {
  description = "Expose the orchestrator on a public endpoint (still requires an Entra ID token). false puts the Container Apps environment on an internal load balancer reachable only from the VNet and networks peered with it."
  type        = bool
  default     = false
}

variable "deployer_ip_ranges" {
  description = "Public IP ranges (CIDR) of the people or runners that apply this stack and upload documents. Key Vault and the documents storage account deny everything else."
  type        = list(string)
  default     = []
}

# --- models ------------------------------------------------------------------

variable "chat_model" {
  description = "Chat model deployment: deployment name, model name and version, deployment type (GlobalStandard, DataZoneStandard, Standard …) and capacity in thousands of tokens per minute."
  type = object({
    deployment = string
    name       = string
    version    = string
    sku        = string
    capacity   = number
  })
  default = {
    deployment = "chat"
    name       = "gpt-4.1-mini"
    version    = "2025-04-14"
    sku        = "DataZoneStandard"
    capacity   = 10
  }

  validation {
    condition     = contains(["Standard", "DataZoneStandard", "GlobalStandard", "ProvisionedManaged", "DataZoneProvisionedManaged", "GlobalProvisionedManaged"], var.chat_model.sku)
    error_message = "chat_model.sku must be a Foundry deployment type such as Standard, DataZoneStandard or GlobalStandard."
  }
}

variable "embedding_model" {
  description = "Embedding model deployment, with the vector dimensions the index is created with. Changing the model means re-indexing every document."
  type = object({
    deployment = string
    name       = string
    version    = string
    sku        = string
    capacity   = number
    dimensions = number
  })
  default = {
    deployment = "embeddings"
    name       = "text-embedding-3-small"
    version    = "1"
    sku        = "DataZoneStandard"
    capacity   = 50
    dimensions = 1536
  }

  validation {
    condition     = var.embedding_model.dimensions >= 256 && var.embedding_model.dimensions <= 3072
    error_message = "embedding_model.dimensions must be between 256 and 3072."
  }
}

variable "content_filter_threshold" {
  description = "Severity at which the hate, sexual, violence and self-harm filters block, on prompts and completions: Low blocks the most, High the least."
  type        = string
  default     = "Medium"

  validation {
    condition     = contains(["Low", "Medium", "High"], var.content_filter_threshold)
    error_message = "content_filter_threshold must be Low, Medium or High."
  }
}

# --- retrieval ---------------------------------------------------------------

variable "search_sku" {
  description = "Azure AI Search tier. basic is the smallest one with private endpoints; move to standard for larger indexes."
  type        = string
  default     = "basic"

  validation {
    condition     = contains(["basic", "standard", "standard2", "standard3"], var.search_sku)
    error_message = "search_sku must be basic or a standard tier (free has no private endpoints)."
  }
}

variable "search_replicas" {
  description = "Search replicas. 2 give a query SLA, 3 a query and indexing SLA; each one is billed as a search unit."
  type        = number
  default     = 1

  validation {
    condition     = var.search_replicas >= 1 && var.search_replicas <= 12
    error_message = "search_replicas must be between 1 and 12."
  }
}

variable "top_k" {
  description = "Chunks retrieved per question. Retrieved text is input tokens on every call: this is a cost setting."
  type        = number
  default     = 5

  validation {
    condition     = var.top_k >= 1 && var.top_k <= 20
    error_message = "top_k must be between 1 and 20."
  }
}

# --- compute -----------------------------------------------------------------

variable "orchestrator_image" {
  description = "Image of the orchestrator (src/orchestrator). CI deploys new revisions; this is the image of the first one."
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"
}

variable "ingest_image" {
  description = "Image of the ingestion job (src/ingest)."
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"
}

variable "container_registry_id" {
  description = "Azure Container Registry holding the images. When set, the orchestrator and job identities get AcrPull on it and pull with their identity. null pulls public images anonymously."
  type        = string
  default     = null
}

variable "orchestrator_cpu" {
  description = "vCPU per orchestrator replica (0.25-4, in 0.25 steps)."
  type        = number
  default     = 0.5
}

variable "orchestrator_memory" {
  description = "Memory per orchestrator replica; must match orchestrator_cpu (0.5 vCPU = 1Gi)."
  type        = string
  default     = "1Gi"
}

variable "orchestrator_min_replicas" {
  description = "Minimum orchestrator replicas. 0 scales to zero when idle (cold start on the first question)."
  type        = number
  default     = 0
}

variable "orchestrator_max_replicas" {
  description = "Upper bound of orchestrator replicas; caps token spend and the load on AI Search."
  type        = number
  default     = 3
}

variable "ingest_max_executions" {
  description = "Concurrent ingestion job executions; bounds embedding throughput and indexing load."
  type        = number
  default     = 2
}

variable "zone_redundant" {
  description = "Spread the Container Apps environment across availability zones."
  type        = bool
  default     = false
}

# --- operations --------------------------------------------------------------

variable "log_prompts" {
  description = "Record prompts, retrieved context and answers in Application Insights. Off by default: they contain personal and confidential data."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  description = "Retention of the Log Analytics workspace behind Application Insights (30-730)."
  type        = number
  default     = 30

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "log_retention_days must be between 30 and 730."
  }
}

variable "storage_replication_type" {
  description = "Replication of the documents storage account."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS", "GRS", "GZRS"], var.storage_replication_type)
    error_message = "storage_replication_type must be LRS, ZRS, GRS or GZRS."
  }
}

variable "document_retention_days" {
  description = "Soft-delete and version retention of source documents."
  type        = number
  default     = 7
}

variable "delete_lock" {
  description = "Put a CanNotDelete lock on the resource group. Turn on in production."
  type        = bool
  default     = false
}

variable "preauthorized_client_ids" {
  description = "Client applications allowed to request tokens for the orchestrator without user consent. The default is the Azure CLI, handy to try the API."
  type        = list(string)
  default     = ["04b07795-8ddb-461a-bbee-02f9e1bf7b46"]
}

variable "grant_deployer_data_access" {
  description = "Give the identity running Terraform Storage Blob Data Contributor on the documents container, to upload documents by hand. In CI, grant it from iam-keyless-ci and set false."
  type        = bool
  default     = true
}
