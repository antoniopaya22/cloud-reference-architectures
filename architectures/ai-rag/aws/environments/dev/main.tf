locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  jwt_issuer                    = var.jwt_issuer
  jwt_audience                  = var.jwt_audience
  jwt_groups_claim              = var.jwt_groups_claim
  chat_model_id                 = var.chat_model_id
  chat_inference_profile_prefix = var.chat_inference_profile_prefix
  orchestrator_image_tag        = var.orchestrator_image_tag
  ingest_image_tag              = var.ingest_image_tag
  create_ecr_public_cache_rule  = var.create_ecr_public_cache_rule
  log_prompts                   = var.log_prompts

  # Minimum tier: one task, the database pauses when idle, small limits.
  vpc_cidr                    = "10.30.0.0/16"
  orchestrator_cpu            = 512
  orchestrator_memory_mb      = 1024
  orchestrator_min_tasks      = 1
  orchestrator_max_tasks      = 2
  ingest_reserved_concurrency = 2
  throttle_rate_limit         = 5
  throttle_burst_limit        = 10
  db_min_acu                  = 0
  db_max_acu                  = 2
  db_instances                = 1
  db_backup_retention_days    = 1
  log_retention_days          = 14
  deletion_protection         = false
}
