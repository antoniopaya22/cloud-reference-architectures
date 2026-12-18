locals {
  environment = "dev"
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

  # Public endpoint so you can try it with a token from your laptop; Entra ID still guards every call.
  public_ingress = true

  chat_model = {
    deployment = "chat"
    name       = "gpt-4.1-mini"
    version    = "2025-04-14"
    sku        = "DataZoneStandard"
    capacity   = 10
  }
  embedding_model = {
    deployment = "embeddings"
    name       = "text-embedding-3-small"
    version    = "1"
    sku        = "DataZoneStandard"
    capacity   = 50
    dimensions = 1536
  }

  search_sku                = "basic"
  search_replicas           = 1
  top_k                     = 5
  orchestrator_cpu          = 0.5
  orchestrator_memory       = "1Gi"
  orchestrator_min_replicas = 0
  orchestrator_max_replicas = 2
  ingest_max_executions     = 2
  zone_redundant            = false
  storage_replication_type  = "LRS"
  document_retention_days   = 7
  log_retention_days        = 30
  log_prompts               = false
  delete_lock               = false
}
