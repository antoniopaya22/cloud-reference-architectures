locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  # Always on: a reader in the other AZ for fail-over, and a relay that polls every second
  # (each run polls for 50 s, a new one starts every minute).
  db_min_acu               = 0.5
  db_max_acu               = 8
  db_instances             = 2
  db_backup_retention_days = 14
  relay_schedule           = "rate(1 minute)"
  relay_poll_seconds       = 50

  orders_reserved_concurrency = 50
  consumer_max_concurrency    = 20
  consumer_max_receive_count  = 5
  archive_retention_days      = 365
  analytics_buffer_seconds    = 300

  notification_email = var.notification_email
  alarm_email        = var.alarm_email

  log_retention_days  = 365
  deletion_protection = true
}
