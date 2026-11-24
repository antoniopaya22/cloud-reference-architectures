locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region

  alert_email         = var.alert_email
  api_invoker_members = var.api_invoker_members

  api_max_instances            = 10
  worker_memory                = "1Gi"
  worker_cpu                   = "1"
  worker_min_instances         = 0 # still scales to zero: jobs tolerate a cold start
  worker_max_instances         = 20
  worker_concurrency           = 8
  job_timeout_seconds          = 600
  max_delivery_attempts        = 10
  dead_letter_retention_days   = 14
  results_retention_days       = 90
  oldest_message_alert_seconds = 900
  deletion_protection          = true
}
