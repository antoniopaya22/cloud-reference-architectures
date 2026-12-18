# Container Apps environment on workload profiles, injected in the VNet. By default its load balancer is
# internal: the orchestrator is reachable only from the VNet and networks peered with it.
resource "azurerm_container_app_environment" "this" {
  name                           = "${local.name}-cae"
  location                       = azurerm_resource_group.this.location
  resource_group_name            = azurerm_resource_group.this.name
  infrastructure_subnet_id       = azurerm_subnet.this["apps"].id
  internal_load_balancer_enabled = !var.public_ingress
  public_network_access          = var.public_ingress ? "Enabled" : "Disabled"
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.this.id
  logs_destination               = "log-analytics"
  zone_redundancy_enabled        = var.zone_redundant
  mutual_tls_enabled             = true
  tags                           = var.tags

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

locals {
  registry_server = var.container_registry_id == null ? null : "${element(split("/", var.container_registry_id), 8)}.azurecr.io"

  # Settings shared by the orchestrator and the jobs. No keys: endpoints only, tokens come from the identity.
  common_env = {
    AI_ENDPOINT                           = "https://${local.ai_name}.openai.azure.com/"
    OPENAI_API_VERSION                    = "2024-10-21"
    SEARCH_ENDPOINT                       = "https://${azurerm_search_service.this.name}.search.windows.net"
    SEARCH_INDEX                          = local.search_index
    EMBEDDING_MODEL                       = azurerm_cognitive_deployment.embeddings.name
    EMBEDDING_DIM                         = tostring(var.embedding_model.dimensions)
    APPLICATIONINSIGHTS_CONNECTION_STRING = azurerm_application_insights.this.connection_string
  }

  orchestrator_env = merge(local.common_env, {
    AZURE_CLIENT_ID = azurerm_user_assigned_identity.orchestrator.client_id # selects the identity for DefaultAzureCredential
    CHAT_MODEL      = azurerm_cognitive_deployment.chat.name
    TOP_K           = tostring(var.top_k)
    LOG_PROMPTS     = tostring(var.log_prompts)
    AUTH_TENANT_ID  = data.azurerm_client_config.current.tenant_id
    AUTH_AUDIENCE   = azuread_application.rag.client_id
  })

  ingest_env = merge(local.common_env, {
    AZURE_CLIENT_ID = azurerm_user_assigned_identity.ingest.client_id
    QUEUE_URL       = "${azurerm_storage_account.docs.primary_queue_endpoint}${azurerm_storage_queue.ingest.name}"
  })

  index_admin_env = merge(local.common_env, {
    AZURE_CLIENT_ID = azurerm_user_assigned_identity.index_admin.client_id
  })
}

# --- orchestrator ------------------------------------------------------------

resource "azurerm_container_app" "orchestrator" {
  name                         = "${local.name}-rag-api"
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.orchestrator.id]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [local.registry_server]
    content {
      server   = registry.value
      identity = azurerm_user_assigned_identity.orchestrator.id
    }
  }

  # "External" means reachable from outside the environment: the VNet (internal load balancer) or the
  # internet when public_ingress = true. Every request still needs a valid Entra ID token for the app.
  ingress {
    external_enabled           = true
    target_port                = 8000
    transport                  = "http"
    allow_insecure_connections = false

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = var.orchestrator_min_replicas
    max_replicas = var.orchestrator_max_replicas

    container {
      name   = "orchestrator"
      image  = var.orchestrator_image
      cpu    = var.orchestrator_cpu
      memory = var.orchestrator_memory

      dynamic "env" {
        for_each = local.orchestrator_env
        content {
          name  = env.key
          value = env.value
        }
      }

      readiness_probe {
        transport = "HTTP"
        port      = 8000
        path      = "/healthz"
      }
      liveness_probe {
        transport = "HTTP"
        port      = 8000
        path      = "/healthz"
      }
    }

    http_scale_rule {
      name                = "http"
      concurrent_requests = "20"
    }
  }

  depends_on = [azurerm_role_assignment.runtime, azurerm_role_assignment.acr_pull]

  lifecycle {
    # CI deploys new images (az containerapp update --image); Terraform must not roll them back.
    ignore_changes = [template[0].container[0].image]
  }
}

# --- ingestion ---------------------------------------------------------------
# One execution per batch of queued blob events, scaled by queue length (KEDA azure-queue scaler,
# authenticated with the job's identity). Re-indexing the corpus is just re-uploading or re-queueing.

resource "azurerm_container_app_job" "ingest" {
  name                         = "${local.name}-rag-ingest"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = 1800
  replica_retry_limit          = 1
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.ingest.id]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [local.registry_server]
    content {
      server   = registry.value
      identity = azurerm_user_assigned_identity.ingest.id
    }
  }

  event_trigger_config {
    parallelism              = 1
    replica_completion_count = 1

    scale {
      min_executions              = 0
      max_executions              = var.ingest_max_executions
      polling_interval_in_seconds = 30

      rules {
        name             = "ingest-queue"
        custom_rule_type = "azure-queue"
        identity_id      = azurerm_user_assigned_identity.ingest.id
        metadata = {
          accountName = azurerm_storage_account.docs.name
          queueName   = azurerm_storage_queue.ingest.name
          queueLength = "10"
        }
      }
    }
  }

  template {
    container {
      name   = "ingest"
      image  = var.ingest_image
      cpu    = 0.5
      memory = "1Gi"
      args   = ["run"]

      dynamic "env" {
        for_each = local.ingest_env
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  depends_on = [azurerm_role_assignment.runtime, azurerm_role_assignment.acr_pull]

  lifecycle {
    ignore_changes = [template[0].container[0].image]
  }
}

# Run once after the first deploy (and after changing the embedding model or the index schema):
#   az containerapp job start -g <rg> -n <name>-rag-index
resource "azurerm_container_app_job" "index_setup" {
  name                         = "${local.name}-rag-index"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = 300
  replica_retry_limit          = 0
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.index_admin.id]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [local.registry_server]
    content {
      server   = registry.value
      identity = azurerm_user_assigned_identity.index_admin.id
    }
  }

  manual_trigger_config {
    parallelism              = 1
    replica_completion_count = 1
  }

  template {
    container {
      name   = "index-setup"
      image  = var.ingest_image
      cpu    = 0.25
      memory = "0.5Gi"
      args   = ["create-index"]

      dynamic "env" {
        for_each = local.index_admin_env
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  depends_on = [azurerm_role_assignment.runtime, azurerm_role_assignment.acr_pull]

  lifecycle {
    ignore_changes = [template[0].container[0].image]
  }
}
