# Workspace-based Application Insights: requests, dependencies (Cosmos DB calls) and traces from the
# gateway and the function end up in one Log Analytics workspace, correlated with W3C trace context.
resource "azurerm_log_analytics_workspace" "this" {
  name                         = "${local.name}-serverless-api-logs"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  sku                          = "PerGB2018"
  retention_in_days            = var.log_retention_days
  local_authentication_enabled = false
  tags                         = var.tags
}

resource "azurerm_application_insights" "this" {
  name                         = "${local.name}-serverless-api-appi"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  workspace_id                 = azurerm_log_analytics_workspace.this.id
  application_type             = "web"
  local_authentication_enabled = false # ingestion only with Entra ID tokens
  internet_query_enabled       = true
  internet_ingestion_enabled   = true
  tags                         = var.tags
}

# Platform logs that Application Insights does not collect.
resource "azurerm_monitor_diagnostic_setting" "cosmos" {
  name                           = "to-log-analytics"
  target_resource_id             = azurerm_cosmosdb_account.this.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.this.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "DataPlaneRequests"
  }
  enabled_log {
    category = "ControlPlaneRequests"
  }
}

resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_key_vault.stack.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "audit"
  }
}

resource "azurerm_monitor_diagnostic_setting" "function" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_function_app_flex_consumption.api.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "FunctionAppLogs"
  }
}

resource "azurerm_monitor_diagnostic_setting" "function_blobs" {
  name                       = "to-log-analytics"
  target_resource_id         = "${azurerm_storage_account.function.id}/blobServices/default"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "StorageRead"
  }
  enabled_log {
    category = "StorageWrite"
  }
  enabled_log {
    category = "StorageDelete"
  }
}
