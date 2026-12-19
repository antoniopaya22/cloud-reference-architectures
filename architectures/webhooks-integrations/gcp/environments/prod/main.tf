locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region

  webhook_providers = var.webhook_providers
  target_url        = var.target_url
  receiver_image    = var.receiver_image
  alert_email       = var.alert_email

  receiver_min_instances  = 1 # no cold start on the first webhook of a burst
  receiver_max_instances  = 20
  processor_max_instances = 10
  max_delivery_attempts   = 10
  inbox_retention_days    = 30
  topic_retention         = "604800s" # 7 days of replay
  lag_alert_seconds       = 600
  deletion_protection     = true
}
