# Container Apps environment on workload profiles (needed for private endpoints), integrated in the
# VNet, with public network access disabled: Front Door reaches it through Private Link only.
resource "azurerm_container_app_environment" "this" {
  name                       = "${local.name}-cae"
  location                   = azurerm_resource_group.this.location
  resource_group_name        = azurerm_resource_group.this.name
  infrastructure_subnet_id   = azurerm_subnet.this["apps"].id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id
  logs_destination           = "log-analytics"
  zone_redundancy_enabled    = var.zone_redundant
  public_network_access      = "Disabled"
  mutual_tls_enabled         = true
  tags                       = var.tags

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

resource "azurerm_container_app" "api" {
  name                         = "${local.name}-api"
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.api.id]
  }

  # "External" ingress means "reachable from outside the environment"; with the environment's
  # public network access disabled that is only the Front Door private endpoint.
  ingress {
    external_enabled           = true
    target_port                = var.api_port
    transport                  = "http"
    allow_insecure_connections = false

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  # Resolved by the platform with the app identity; the value is never in Terraform state.
  secret {
    name                = "app-secret-key"
    key_vault_secret_id = azurerm_key_vault_secret.app_secret.versionless_id
    identity            = azurerm_user_assigned_identity.api.id
  }

  template {
    min_replicas = var.api_min_replicas
    max_replicas = var.api_max_replicas

    container {
      name   = "api"
      image  = var.api_image
      cpu    = var.api_cpu
      memory = var.api_memory

      env {
        name  = "AZURE_CLIENT_ID" # selects the user-assigned identity for DefaultAzureCredential
        value = azurerm_user_assigned_identity.api.client_id
      }
      env {
        name  = "PGHOST"
        value = azurerm_postgresql_flexible_server.this.fqdn
      }
      env {
        name  = "PGDATABASE"
        value = azurerm_postgresql_flexible_server_database.app.name
      }
      env {
        name  = "PGUSER" # Entra principal name; the password is an access token fetched at runtime
        value = azurerm_user_assigned_identity.api.name
      }
      env {
        name  = "PGSSLMODE"
        value = "verify-full"
      }
      env {
        name  = "REDIS_HOST"
        value = azurerm_managed_redis.this.hostname
      }
      env {
        name  = "REDIS_USERNAME" # Entra auth: the identity's object ID, password = token for https://redis.azure.com
        value = azurerm_user_assigned_identity.api.principal_id
      }
      env {
        name  = "REDIS_PORT"
        value = "10000"
      }
      env {
        name        = "APP_SECRET_KEY"
        secret_name = "app-secret-key"
      }

      readiness_probe {
        transport = "HTTP"
        port      = var.api_port
        path      = var.api_health_path
      }
      liveness_probe {
        transport = "HTTP"
        port      = var.api_port
        path      = var.api_health_path
      }
    }

    http_scale_rule {
      name                = "http"
      concurrent_requests = "50"
    }
  }

  depends_on = [
    azurerm_role_assignment.api_key_vault,
    azurerm_postgresql_flexible_server_active_directory_administrator.api,
    azurerm_managed_redis_access_policy_assignment.api,
  ]

  lifecycle {
    # CI deploys new images (az containerapp update --image); Terraform must not roll them back.
    ignore_changes = [template[0].container[0].image]
  }
}
