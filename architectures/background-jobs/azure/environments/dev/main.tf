locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  location    = var.location
  tags        = local.tags
  app_image   = var.app_image
  acr_id      = var.acr_id
  alert_email = var.alert_email

  api_min_replicas              = 0
  api_max_replicas              = 2
  worker_max_executions         = 5
  worker_messages_per_execution = 5
  worker_cpu                    = 0.25
  worker_memory                 = "0.5Gi"
  queue_max_delivery_count      = 5
  results_retention_days        = 7
  log_retention_days            = 30
  storage_replication_type      = "LRS"
  deletion_protection           = false
}
