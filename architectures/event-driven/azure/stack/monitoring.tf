# One Log Analytics workspace for the container workloads, the platform logs and, through workspace-based
# Application Insights, the consumers' traces.
resource "azurerm_log_analytics_workspace" "this" {
  name                = "${local.name}-event-driven-logs"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  tags                = var.tags
}

resource "azurerm_application_insights" "this" {
  name                         = "${local.name}-event-driven-appi"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  workspace_id                 = azurerm_log_analytics_workspace.this.id
  application_type             = "other"
  local_authentication_enabled = false # ingestion only with Entra ID tokens
  tags                         = var.tags
}

# --- platform logs -------------------------------------------------------------------

resource "azurerm_monitor_diagnostic_setting" "servicebus" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_servicebus_namespace.this.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "allLogs"
  }
}

resource "azurerm_monitor_diagnostic_setting" "postgres" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_postgresql_flexible_server.this.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "allLogs"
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

resource "azurerm_monitor_diagnostic_setting" "consumer" {
  for_each = local.consumers

  name                       = "to-log-analytics"
  target_resource_id         = azurerm_function_app_flex_consumption.consumer[each.key].id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "FunctionAppLogs"
  }
}

resource "azurerm_monitor_diagnostic_setting" "blobs" {
  for_each = merge(
    { for k, a in azurerm_storage_account.consumer : k => a.id },
    { lake = azurerm_storage_account.lake.id },
  )

  name                       = "to-log-analytics"
  target_resource_id         = "${each.value}/blobServices/default"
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

resource "azurerm_monitor_diagnostic_setting" "tables" {
  for_each = azurerm_storage_table.processed

  name                       = "to-log-analytics"
  target_resource_id         = "${azurerm_storage_account.consumer[each.key].id}/tableServices/default"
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

# --- alerts --------------------------------------------------------------------------
# A message in a consumer's dead-letter queue means an event that consumer gave up on: page someone.

resource "azurerm_monitor_action_group" "this" {
  name                = "${local.name}-event-driven-alerts"
  resource_group_name = azurerm_resource_group.this.name
  short_name          = substr(local.compact, 0, 12)
  tags                = var.tags

  dynamic "email_receiver" {
    for_each = var.alert_email == null ? [] : [var.alert_email]
    content {
      name                    = "on-call"
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }
}

resource "azurerm_monitor_metric_alert" "dead_letters" {
  for_each = local.consumers

  name                = "${local.name}-${each.key}-dead-letters"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_servicebus_namespace.this.id]
  description         = "Events the ${each.key} consumer could not process (max deliveries, expiry or filter error) are waiting in ${azurerm_servicebus_queue.dead_letters[each.key].name}."
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT5M"
  auto_mitigate       = true
  tags                = var.tags

  criteria {
    metric_namespace = "Microsoft.ServiceBus/namespaces"
    metric_name      = "ActiveMessages"
    aggregation      = "Maximum"
    operator         = "GreaterThan"
    threshold        = 0

    dimension {
      name     = "EntityName"
      operator = "Include"
      values   = [azurerm_servicebus_queue.dead_letters[each.key].name]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.this.id
  }
}
