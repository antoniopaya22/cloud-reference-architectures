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

# --- network -----------------------------------------------------------------

variable "vpc_cidr" {
  description = "CIDR of the VPC. The two private subnets take a /20 each."
  type        = string
  default     = "10.30.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) <= 16
    error_message = "vpc_cidr must be a valid IPv4 CIDR of /16 or larger."
  }
}

# --- caller identity ---------------------------------------------------------

variable "jwt_issuer" {
  description = "OIDC issuer URL of your identity provider (e.g. https://login.example.com/). API Gateway validates every token against it."
  type        = string

  validation {
    condition     = startswith(var.jwt_issuer, "https://")
    error_message = "jwt_issuer must be an https:// URL."
  }
}

variable "jwt_audience" {
  description = "Accepted audiences (client ids) of the access token."
  type        = list(string)

  validation {
    condition     = length(var.jwt_audience) > 0
    error_message = "jwt_audience needs at least one audience."
  }
}

variable "jwt_groups_claim" {
  description = "Token claim that lists the caller's groups. It is the only source of the permission filter."
  type        = string
  default     = "groups"

  validation {
    condition     = can(regex("^[A-Za-z0-9_:/.-]{1,64}$", var.jwt_groups_claim))
    error_message = "jwt_groups_claim must be a plain claim name."
  }
}

# --- models and guardrails ---------------------------------------------------

variable "chat_model_id" {
  description = "Bedrock foundation model that writes the answers (aws bedrock list-foundation-models). Access must be enabled in the account."
  type        = string
  default     = "anthropic.claude-opus-5-5"
}

variable "chat_inference_profile_prefix" {
  description = "Cross-region inference profile prefix (eu, us, apac, global) when the model is only offered through one; null calls the model in this region."
  type        = string
  default     = "eu"

  validation {
    condition     = var.chat_inference_profile_prefix == null || contains(["eu", "us", "apac", "global"], coalesce(var.chat_inference_profile_prefix, "-"))
    error_message = "chat_inference_profile_prefix must be eu, us, apac, global or null."
  }
}

variable "embedding_model_id" {
  description = "Bedrock embedding model used by ingestion and by the orchestrator for the question. Changing it means re-indexing every document."
  type        = string
  default     = "amazon.titan-embed-text-v2:0"
}

variable "embedding_dimensions" {
  description = "Vector size produced by the embedding model; must match vector(N) in src/db/schema.sql."
  type        = number
  default     = 1024

  validation {
    condition     = contains([256, 512, 1024], var.embedding_dimensions)
    error_message = "Titan Text Embeddings V2 supports 256, 512 or 1024 dimensions."
  }
}

variable "top_k" {
  description = "Chunks retrieved per question. Every chunk is input tokens on every question: this is a cost setting."
  type        = number
  default     = 5

  validation {
    condition     = var.top_k >= 1 && var.top_k <= 20
    error_message = "top_k must be between 1 and 20."
  }
}

variable "max_output_tokens" {
  description = "Upper bound of tokens per answer."
  type        = number
  default     = 1024
}

variable "grounding_threshold" {
  description = "Bedrock Guardrails contextual grounding threshold (0-0.99). Answers less grounded in the retrieved chunks are blocked."
  type        = number
  default     = 0.7

  validation {
    condition     = var.grounding_threshold >= 0 && var.grounding_threshold < 1
    error_message = "grounding_threshold must be between 0 and 0.99."
  }
}

variable "relevance_threshold" {
  description = "Bedrock Guardrails relevance threshold (0-0.99). Answers that do not address the question are blocked."
  type        = number
  default     = 0.5

  validation {
    condition     = var.relevance_threshold >= 0 && var.relevance_threshold < 1
    error_message = "relevance_threshold must be between 0 and 0.99."
  }
}

variable "log_prompts" {
  description = "Opt-in: record prompts and answers (orchestrator spans and Bedrock model invocation logging, which is account-wide per region). Off by default for privacy."
  type        = bool
  default     = false
}

# --- workloads ---------------------------------------------------------------

variable "orchestrator_image_tag" {
  description = "Tag of the orchestrator image in this stack's ECR repository (built from src/orchestrator)."
  type        = string
  default     = "0.1.0"
}

variable "ingest_image_tag" {
  description = "Tag of the ingestion image in this stack's ECR repository (built from src/ingest). It must exist before the function is created."
  type        = string
  default     = "0.1.0"
}

variable "otel_collector_image" {
  description = "AWS Distro for OpenTelemetry collector, run as a sidecar that ships the orchestrator's spans to X-Ray. Pulled through the ECR Public cache."
  type        = string
  default     = "public.ecr.aws/aws-observability/aws-otel-collector:v0.51.0"
}

variable "ecr_public_cache_prefix" {
  description = "ECR pull-through cache prefix used to pull public.ecr.aws images without NAT."
  type        = string
  default     = "ecr-public"
}

variable "create_ecr_public_cache_rule" {
  description = "Create the account-wide pull-through cache rule for ECR Public. Set false if the account already has one with the same prefix."
  type        = bool
  default     = true
}

variable "orchestrator_cpu" {
  description = "Fargate task CPU units (256 = 0.25 vCPU) for the orchestrator and its collector."
  type        = number
  default     = 512
}

variable "orchestrator_memory_mb" {
  description = "Fargate task memory in MiB; must be valid for orchestrator_cpu."
  type        = number
  default     = 1024
}

variable "orchestrator_min_tasks" {
  description = "Minimum (and initial) number of orchestrator tasks. Use 2 or more to survive the loss of one AZ."
  type        = number
  default     = 1
}

variable "orchestrator_max_tasks" {
  description = "Upper bound for CPU-based auto scaling of the orchestrator."
  type        = number
  default     = 2
}

variable "ingest_memory_mb" {
  description = "Memory of the ingestion function."
  type        = number
  default     = 1024
}

variable "ingest_reserved_concurrency" {
  description = "Concurrent ingestions; caps database connections and embedding throughput during a bulk upload."
  type        = number
  default     = 5
}

variable "throttle_rate_limit" {
  description = "Steady-state requests per second allowed by the API stage."
  type        = number
  default     = 10
}

variable "throttle_burst_limit" {
  description = "Burst requests allowed by the API stage."
  type        = number
  default     = 20
}

# --- vector store ------------------------------------------------------------

variable "db_engine_version" {
  description = "Aurora PostgreSQL version; 16.6+/17.4+ ship pgvector 0.8 (iterative index scans)."
  type        = string
  default     = "17.4"
}

variable "db_min_acu" {
  description = "Minimum Aurora capacity units. 0 lets the cluster pause when idle (dev); the first query after a pause waits for it to resume."
  type        = number
  default     = 0.5
}

variable "db_max_acu" {
  description = "Maximum Aurora capacity units."
  type        = number
  default     = 4
}

variable "db_instances" {
  description = "Number of Aurora instances. 2 or more adds a reader in another AZ for fail-over."
  type        = number
  default     = 1
}

variable "db_backup_retention_days" {
  description = "Days of automated backups (point-in-time recovery window). The index can be rebuilt from the documents, but that costs embeddings."
  type        = number
  default     = 7
}

# --- operations --------------------------------------------------------------

variable "log_retention_days" {
  description = "Retention of API, orchestrator, ingestion, database and flow logs."
  type        = number
  default     = 30
}

variable "deletion_protection" {
  description = "Protect the database and keep a final snapshot, keep the document bucket and image repositories on destroy. Turn on in production."
  type        = bool
  default     = true
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary attached to every role this stack creates. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
