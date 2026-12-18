locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment

  chat_model         = var.chat_model
  invoker_members    = var.invoker_members
  db_admin_iam_users = var.db_admin_iam_users
  log_prompts        = var.log_prompts

  # Production tier: one warm instance, a regional (HA) database with more memory for the HNSW index,
  # longer backup and document-version retention, and deletion protection.
  orchestrator_min_instances = 1
  orchestrator_max_instances = 20
  orchestrator_memory        = "1Gi"
  ingest_memory              = "2Gi"
  top_k                      = 5
  db_tier                    = "db-custom-2-7680"
  db_high_availability       = true
  db_backup_retention        = 30
  docs_noncurrent_days       = 90
  deletion_protection        = true
}
