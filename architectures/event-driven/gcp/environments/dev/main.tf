locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region

  db_admin_iam_users = var.db_admin_iam_users
  orders_invokers    = var.orders_invokers
  relay_image        = var.relay_image
  email_sender       = var.email_sender
  alert_email        = var.alert_email

  db_tier              = "db-custom-1-3840"
  db_high_availability = false
  db_backup_retention  = 7

  orders_max_instances   = 3
  relay_poll_seconds     = 0 # one drain per minute: up to a minute of latency, a few seconds of job time
  consumer_max_instances = 3
  max_delivery_attempts  = 5
  topic_retention        = "86400s" # 1 day of replay

  analytics_partition_expiration_days = 30
  lag_alert_seconds                   = 1800
  deletion_protection                 = false
}
