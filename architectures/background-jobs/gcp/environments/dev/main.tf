locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region

  alert_email         = var.alert_email
  api_invoker_members = var.api_invoker_members

  api_max_instances            = 2
  worker_memory                = "512Mi"
  worker_cpu                   = "1"
  worker_min_instances         = 0 # scale to zero when the queue is empty
  worker_max_instances         = 2
  worker_concurrency           = 4
  job_timeout_seconds          = 300
  max_delivery_attempts        = 5
  dead_letter_retention_days   = 7
  results_retention_days       = 7
  oldest_message_alert_seconds = 1800
  deletion_protection          = false
}
