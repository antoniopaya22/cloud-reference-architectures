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
  description = "CIDR of the VPC. Private subnets take two /20 and public subnets two /24 from it."
  type        = string
  default     = "10.20.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) <= 16
    error_message = "vpc_cidr must be a valid IPv4 CIDR of /16 or larger."
  }
}

variable "nat_gateway" {
  description = "Add one NAT gateway so tasks can reach the internet. Not needed when the API only talks to AWS services that have a VPC endpoint here."
  type        = bool
  default     = false
}

# --- api ---------------------------------------------------------------------

variable "api_image" {
  description = "Container image of the API. CI normally deploys new revisions; this is the image of the first one."
  type        = string
  default     = "public.ecr.aws/nginx/nginx:stable-alpine"
}

variable "ecr_public_cache_prefix" {
  description = "ECR pull-through cache prefix used to pull public.ecr.aws images without NAT. null pulls api_image as given."
  type        = string
  default     = "ecr-public"
}

variable "create_ecr_public_cache_rule" {
  description = "Create the account-wide pull-through cache rule for ECR Public. Set false if the account already has one with the same prefix."
  type        = bool
  default     = true
}

variable "api_port" {
  description = "Port the API container listens on."
  type        = number
  default     = 80
}

variable "api_health_check_path" {
  description = "Path the load balancer probes on the API container."
  type        = string
  default     = "/"
}

variable "api_cpu" {
  description = "Fargate task CPU units (256 = 0.25 vCPU)."
  type        = number
  default     = 256
}

variable "api_memory_mb" {
  description = "Fargate task memory in MiB; must be valid for api_cpu."
  type        = number
  default     = 512
}

variable "api_cpu_architecture" {
  description = "ARM64 (Graviton, cheaper) or X86_64. The image must be built for it."
  type        = string
  default     = "ARM64"

  validation {
    condition     = contains(["ARM64", "X86_64"], var.api_cpu_architecture)
    error_message = "api_cpu_architecture must be ARM64 or X86_64."
  }
}

variable "api_min_tasks" {
  description = "Minimum (and initial) number of API tasks. Use 2 or more to survive the loss of one AZ."
  type        = number
  default     = 1
}

variable "api_max_tasks" {
  description = "Upper bound for CPU-based auto scaling of the API."
  type        = number
  default     = 2
}

variable "app_secret_version" {
  description = "Bump to generate and store a new application secret (SESSION_SECRET)."
  type        = number
  default     = 1
}

# --- edge --------------------------------------------------------------------

variable "aliases" {
  description = "Custom domain names for the CloudFront distribution. Needs cloudfront_certificate_arn."
  type        = list(string)
  default     = []
}

variable "cloudfront_certificate_arn" {
  description = "ACM certificate in us-east-1 for the aliases. null uses the *.cloudfront.net certificate."
  type        = string
  default     = null
}

variable "alb_certificate_arn" {
  description = "ACM certificate (same region) for the ALB. With alb_origin_domain_name it makes CloudFront → ALB use HTTPS."
  type        = string
  default     = null
}

variable "alb_origin_domain_name" {
  description = "DNS name you point at the ALB (e.g. origin.example.com), covered by alb_certificate_arn."
  type        = string
  default     = null
}

variable "origin_verify_rotation" {
  description = "Change this value to generate a new origin-verify header shared by CloudFront and the ALB."
  type        = string
  default     = "1"
}

variable "waf_rate_limit" {
  description = "Requests per 5 minutes allowed from one IP before WAF blocks it."
  type        = number
  default     = 2000
}

variable "price_class" {
  description = "CloudFront price class."
  type        = string
  default     = "PriceClass_100"
}

# --- data --------------------------------------------------------------------

variable "db_engine_version" {
  description = "Aurora PostgreSQL version (aws rds describe-db-engine-versions --engine aurora-postgresql)."
  type        = string
  default     = "17.4"
}

variable "db_min_acu" {
  description = "Minimum Aurora capacity units. 0 lets the cluster pause when idle (dev)."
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
  description = "Days of automated backups (point-in-time recovery window)."
  type        = number
  default     = 7
}

variable "cache_max_storage_gb" {
  description = "Upper bound of the ElastiCache Serverless data storage, a cost guard."
  type        = number
  default     = 1
}

variable "cache_max_ecpu_per_second" {
  description = "Upper bound of ElastiCache Processing Units per second, a cost guard."
  type        = number
  default     = 5000
}

# --- operations --------------------------------------------------------------

variable "log_retention_days" {
  description = "Retention of API, database, flow and WAF logs."
  type        = number
  default     = 30
}

variable "deletion_protection" {
  description = "Protect the database and the load balancer from deletion and keep a final snapshot. Turn on in production."
  type        = bool
  default     = true
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary attached to every role this stack creates. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
