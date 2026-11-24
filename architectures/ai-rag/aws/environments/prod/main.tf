locals {
  environment = "prod"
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

  # Production tier: two tasks in two AZs, a reader for fail-over, the database never pauses.
  vpc_cidr                    = "10.31.0.0/16"
  orchestrator_cpu            = 1024
  orchestrator_memory_mb      = 2048
  orchestrator_min_tasks      = 2
  orchestrator_max_tasks      = 6
  ingest_reserved_concurrency = 10
  throttle_rate_limit         = 50
  throttle_burst_limit        = 100
  db_min_acu                  = 0.5
  db_max_acu                  = 16
  db_instances                = 2
  db_backup_retention_days    = 14
  log_retention_days          = 365
  deletion_protection         = true
}
