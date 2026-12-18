locals {
  environment = "dev"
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
  incoming_retention_days       = 2
  quarantine_retention_days     = 14
  clean_retention_days          = 30
  blob_soft_delete_days         = 7
  malware_scan_cap_gb_per_month = 50
  document_intelligence_sku     = "S0"
  api_instance_memory_mb        = 512
  api_max_instances             = 5
  processor_instance_memory_mb  = 2048
  processor_max_instances       = 2
  storage_replication_type      = "LRS"
  log_retention_days            = 30
  deletion_protection           = false
}
