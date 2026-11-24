# PostgreSQL Flexible Server holding the orders and the outbox, in the same database so that one
# transaction writes both. Private access (delegated subnet, private DNS zone, no public endpoint),
# Entra ID authentication only (no password anywhere, not even in state), encrypted with the stack key.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # prevent_destroy cannot vary per environment; prod uses the resource group delete lock (delete_lock) and PITR backups.
resource "azurerm_postgresql_flexible_server" "this" {
  name                = "${local.name}-pg-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  version             = var.postgres_version
  sku_name            = var.postgres_sku
  storage_mb          = var.postgres_storage_mb
  auto_grow_enabled   = true
  zone                = "1"

  delegated_subnet_id           = azurerm_subnet.this["postgres"].id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id
  public_network_access_enabled = false

  authentication {
    active_directory_auth_enabled = true
    password_auth_enabled         = false
    tenant_id                     = data.azurerm_client_config.current.tenant_id
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.encryption.id]
  }

  customer_managed_key {
    key_vault_key_id                  = azurerm_key_vault_key.stack.versionless_id
    primary_user_assigned_identity_id = azurerm_user_assigned_identity.encryption.id
  }

  backup_retention_days = var.postgres_backup_retention_days

  # Geo-redundant backups with a customer-managed key need a second key and identity in the paired region.
  geo_redundant_backup_enabled = false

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

  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgres, azurerm_role_assignment.encryption_key]

  # checkov:skip=CKV2_AZURE_57:Private access (VNet injection into a delegated subnet) is used instead; a server cannot have both.
  # checkov:skip=CKV_AZURE_136:Geo-redundant backup with a customer-managed key needs a key vault and identity in the paired region; add geo_backup_key_vault_key_id when you need it.
}

# TLS 1.3 only, connections logged, and a hard stop on idle transactions that would hold outbox row locks.
resource "azurerm_postgresql_flexible_server_configuration" "this" {
  for_each = {
    ssl_min_protocol_version            = "TLSv1.3"
    require_secure_transport            = "on"
    log_connections                     = "on"
    log_disconnections                  = "on"
    connection_throttling               = "on"
    idle_in_transaction_session_timeout = "60000" # ms
  }

  name      = each.key
  server_id = azurerm_postgresql_flexible_server.this.id
  value     = each.value
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # covered by the server: delete lock in prod and PITR backups.
resource "azurerm_postgresql_flexible_server_database" "orders" {
  name      = "orders"
  server_id = azurerm_postgresql_flexible_server.this.id
  charset   = "UTF8"
  collation = "en_US.utf8"
}

# The migrations job is the Entra administrator: it creates the tables and one restricted role per
# component (orders, relay) mapped to their identities. Neither the orders service nor the relay is an admin.
resource "azurerm_postgresql_flexible_server_active_directory_administrator" "migrate" {
  server_name         = azurerm_postgresql_flexible_server.this.name
  resource_group_name = azurerm_resource_group.this.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = azurerm_user_assigned_identity.app["migrate"].principal_id
  principal_name      = azurerm_user_assigned_identity.app["migrate"].name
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
