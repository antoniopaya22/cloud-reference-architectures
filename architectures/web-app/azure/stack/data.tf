# PostgreSQL Flexible Server with private access: injected into a delegated subnet, resolved through a
# private DNS zone linked to the VNet, no public endpoint. Entra ID authentication only: there is no
# administrator password anywhere, not even in state.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # prevent_destroy cannot vary per environment; prod uses the resource group delete lock (delete_lock) and PITR backups.
resource "azurerm_postgresql_flexible_server" "this" {
  name                = "${local.name}-pg"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  version             = var.postgres_version
  sku_name            = var.postgres_sku
  storage_mb          = var.postgres_storage_mb
  auto_grow_enabled   = true
  zone                = "1"

  delegated_subnet_id           = azurerm_subnet.this["postgres"].id
  private_dns_zone_id           = azurerm_private_dns_zone.this["postgres"].id
  public_network_access_enabled = false

  authentication {
    active_directory_auth_enabled = true
    password_auth_enabled         = false
    tenant_id                     = data.azurerm_client_config.current.tenant_id
  }

  backup_retention_days        = var.postgres_backup_retention_days
  geo_redundant_backup_enabled = var.postgres_geo_redundant_backup

  dynamic "high_availability" {
    for_each = var.postgres_high_availability ? [1] : []
    content {
      mode                      = "ZoneRedundant"
      standby_availability_zone = "2"
    }
  }

  maintenance_window {
    day_of_week  = 0
    start_hour   = 3
    start_minute = 0
  }

  tags = var.tags

  depends_on = [azurerm_private_dns_zone_virtual_network_link.this]

  # checkov:skip=CKV2_AZURE_57:Private access (VNet injection into a delegated subnet) is used instead; a server cannot have both.
  # checkov:skip=CKV_AZURE_136:Geo-redundant backup is set per environment (postgres_geo_redundant_backup); on in prod.
}

# TLS 1.3 only; secure transport is already required by default.
resource "azurerm_postgresql_flexible_server_configuration" "this" {
  for_each = {
    ssl_min_protocol_version = "TLSv1.3"
    require_secure_transport = "on"
    log_connections          = "on"
    log_disconnections       = "on"
    connection_throttling    = "on"
  }

  name      = each.key
  server_id = azurerm_postgresql_flexible_server.this.id
  value     = each.value
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # covered by the server: delete lock in prod and PITR backups.
resource "azurerm_postgresql_flexible_server_database" "app" {
  name      = "app"
  server_id = azurerm_postgresql_flexible_server.this.id
  charset   = "UTF8"
  collation = "en_US.utf8"
}

# The API identity is an Entra administrator so the stack works without running SQL.
# For least privilege, add a human/CI group as administrator (postgres_admin_group), create a
# restricted role for the API with pgaadauth_create_principal, then remove this one (see README).
resource "azurerm_postgresql_flexible_server_active_directory_administrator" "api" {
  server_name         = azurerm_postgresql_flexible_server.this.name
  resource_group_name = azurerm_resource_group.this.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = azurerm_user_assigned_identity.api.principal_id
  principal_name      = azurerm_user_assigned_identity.api.name
  principal_type      = "ServicePrincipal"
}

resource "azurerm_postgresql_flexible_server_active_directory_administrator" "group" {
  count = var.postgres_admin_group == null ? 0 : 1

  server_name         = azurerm_postgresql_flexible_server.this.name
  resource_group_name = azurerm_resource_group.this.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = var.postgres_admin_group.object_id
  principal_name      = var.postgres_admin_group.display_name
  principal_type      = "Group"
}

# Azure Managed Redis (Redis Enterprise based): TLS only, access keys disabled (Entra ID tokens),
# no public network access; reached through a private endpoint.
resource "azurerm_managed_redis" "this" {
  name                      = "${local.name}-redis"
  location                  = azurerm_resource_group.this.location
  resource_group_name       = azurerm_resource_group.this.name
  sku_name                  = var.redis_sku
  high_availability_enabled = var.redis_high_availability
  public_network_access     = "Disabled"
  tags                      = var.tags

  default_database {
    access_keys_authentication_enabled = false
    client_protocol                    = "Encrypted"
    clustering_policy                  = "EnterpriseCluster" # single endpoint, works with any client
    eviction_policy                    = "VolatileLRU"
  }
}

resource "azurerm_private_endpoint" "redis" {
  name                = "${local.name}-redis-pe"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.this["private-endpoints"].id
  tags                = var.tags

  private_service_connection {
    name                           = "redis"
    private_connection_resource_id = azurerm_managed_redis.this.id
    subresource_names              = ["redisEnterprise"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "redis"
    private_dns_zone_ids = [azurerm_private_dns_zone.this["redis"].id]
  }
}
