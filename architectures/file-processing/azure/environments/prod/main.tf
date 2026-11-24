locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  location    = var.location
  tags        = local.tags

  cors_allowed_origins = var.cors_allowed_origins
  api_auth_client_id   = var.api_auth_client_id
  alert_email          = var.alert_email

  max_upload_mb                 = 20
  upload_url_ttl_seconds        = 300
  incoming_retention_days       = 3
  quarantine_retention_days     = 90
  clean_retention_days          = 365
  blob_soft_delete_days         = 30
  malware_scan_cap_gb_per_month = 1000
  document_intelligence_sku     = "S0"
  api_instance_memory_mb        = 2048
  api_max_instances             = 40
  processor_instance_memory_mb  = 4096
  processor_max_instances       = 10
  storage_replication_type      = "ZRS"
  log_retention_days            = 365
  deletion_protection           = true
}
