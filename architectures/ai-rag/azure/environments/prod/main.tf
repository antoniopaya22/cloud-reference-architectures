locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project               = var.project
  environment           = local.environment
  location              = var.location
  tags                  = local.tags
  deployer_ip_ranges    = var.deployer_ip_ranges
  container_registry_id = var.container_registry_id
  orchestrator_image    = var.orchestrator_image
  ingest_image          = var.ingest_image

  # Internal load balancer: reachable from the VNet and peered networks only.
  public_ingress = false

  chat_model = {
    deployment = "chat"
    name       = "gpt-4.1-mini"
    version    = "2025-04-14"
    sku        = "DataZoneStandard"
    capacity   = 100
  }
  embedding_model = {
    deployment = "embeddings"
    name       = "text-embedding-3-small"
    version    = "1"
    sku        = "DataZoneStandard"
    capacity   = 150
    dimensions = 1536
  }

  search_sku                = "basic"
  search_replicas           = 2
  top_k                     = 5
  orchestrator_cpu          = 1
  orchestrator_memory       = "2Gi"
  orchestrator_min_replicas = 2
  orchestrator_max_replicas = 10
  ingest_max_executions     = 5
  zone_redundant            = true
  storage_replication_type  = "ZRS"
  document_retention_days   = 30
  log_retention_days        = 365
  log_prompts               = false
  delete_lock               = true
}
