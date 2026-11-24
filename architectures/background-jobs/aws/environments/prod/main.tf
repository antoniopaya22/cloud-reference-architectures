locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment
  alarm_email = var.alarm_email

  worker_memory_mb              = 1024
  worker_timeout_seconds        = 300
  worker_batch_size             = 10
  worker_batch_window_seconds   = 5
  worker_max_concurrency        = 50
  producer_reserved_concurrency = 50
  max_receive_count             = 5
  results_retention_days        = 90
  status_retention_days         = 90
  oldest_message_alarm_seconds  = 900
  log_retention_days            = 365
  deletion_protection           = true
}
