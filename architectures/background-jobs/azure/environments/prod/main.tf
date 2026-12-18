locals {
  environment = "prod"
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

  api_min_replicas              = 1
  api_max_replicas              = 10
  worker_max_executions         = 50
  worker_messages_per_execution = 10
  worker_cpu                    = 0.5
  worker_memory                 = "1Gi"
  queue_max_delivery_count      = 5
  results_retention_days        = 90
  log_retention_days            = 365
  storage_replication_type      = "ZRS"
  deletion_protection           = true
}
