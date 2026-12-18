locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment

  chat_model         = var.chat_model
  invoker_members    = var.invoker_members
  db_admin_iam_users = var.db_admin_iam_users
  log_prompts        = var.log_prompts

  # Minimum tier: everything scales to zero except a small zonal database.
  orchestrator_min_instances = 0
  orchestrator_max_instances = 3
  orchestrator_memory        = "512Mi"
  ingest_memory              = "1Gi"
  top_k                      = 5
  db_tier                    = "db-custom-1-3840"
  db_high_availability       = false
  db_backup_retention        = 7
  docs_noncurrent_days       = 7
  deletion_protection        = false
}
