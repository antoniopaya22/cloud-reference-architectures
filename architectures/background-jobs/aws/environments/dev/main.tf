locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment
  alarm_email = var.alarm_email

  # Minimum tier: no compute while the queue is empty, small caps.
  worker_memory_mb              = 256
  worker_timeout_seconds        = 60
  worker_batch_size             = 5
  worker_max_concurrency        = 2
  producer_reserved_concurrency = 5
  max_receive_count             = 5
  results_retention_days        = 7
  status_retention_days         = 7
  oldest_message_alarm_seconds  = 1800
  log_retention_days            = 14
  deletion_protection           = false
}
