# One Log Analytics workspace for the functions (through workspace-based Application Insights) and the
# platform logs. Webhook bodies are never logged: they are in the inbox.
resource "azurerm_log_analytics_workspace" "this" {
  name                         = "${local.name}-webhooks-logs"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  sku                          = "PerGB2018"
  retention_in_days            = var.log_retention_days
  local_authentication_enabled = false # ingestion only through diagnostic settings and Entra ID
  tags                         = var.tags
}

resource "azurerm_application_insights" "this" {
  name                         = "${local.name}-webhooks-appi"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  workspace_id                 = azurerm_log_analytics_workspace.this.id
  application_type             = "web"
  local_authentication_enabled = false # ingestion only with Entra ID tokens
  tags                         = var.tags
}

# --- platform logs -------------------------------------------------------------------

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

# Audit of every signing secret read (who, when): the regulated scenario of the case asks for it.
resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_key_vault.stack.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "audit"
  }
}

resource "azurerm_monitor_diagnostic_setting" "servicebus" {
  name                           = "to-log-analytics"
  target_resource_id             = azurerm_servicebus_namespace.this.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.this.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "OperationalLogs"
  }
}

resource "azurerm_monitor_diagnostic_setting" "function" {
  for_each = local.apps

  name                       = "to-log-analytics"
  target_resource_id         = azurerm_function_app_flex_consumption.app[each.key].id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "FunctionAppLogs"
  }
}

resource "azurerm_monitor_diagnostic_setting" "blobs" {
  for_each = local.apps

  name                       = "to-log-analytics"
  target_resource_id         = "${azurerm_storage_account.app[each.key].id}/blobServices/default"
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
# With no alert_email the action group has no receivers and alerts only show in the portal.

resource "azurerm_monitor_action_group" "this" {
  name                = "${local.name}-webhooks-alerts"
  resource_group_name = azurerm_resource_group.this.name
  short_name          = substr("wh${local.compact}", 0, 12)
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

# One dead-lettered event needs a person: inspect it, fix the cause, replay it (README).
resource "azurerm_monitor_metric_alert" "dead_letters" {
  name                = "${local.name}-webhooks-dead-letters"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_servicebus_namespace.this.id]
  description         = "Events in the dead-letter subqueue of ${azurerm_servicebus_queue.webhooks.name}: processing failed ${var.max_delivery_count} times or the message expired."
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT5M"
  auto_mitigate       = true
  tags                = var.tags

  criteria {
    metric_namespace = "Microsoft.ServiceBus/namespaces"
    metric_name      = "DeadletteredMessages"
    aggregation      = "Maximum"
    operator         = "GreaterThan"
    threshold        = 0

    dimension {
      name     = "EntityName"
      operator = "Include"
      values   = [azurerm_servicebus_queue.webhooks.name]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.this.id
  }
}

# Service Bus has no "age of the oldest message" metric: a backlog that stays above the threshold for the
# whole window means the processor is stuck, capped too low or the third party is down.
resource "azurerm_monitor_metric_alert" "backlog" {
  name                = "${local.name}-webhooks-backlog"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_servicebus_namespace.this.id]
  description         = "More than ${var.backlog_alert_threshold} events waiting in ${azurerm_servicebus_queue.webhooks.name} for 15 minutes."
  severity            = 3
  frequency           = "PT5M"
  window_size         = "PT15M"
  tags                = var.tags

  criteria {
    metric_namespace = "Microsoft.ServiceBus/namespaces"
    metric_name      = "ActiveMessages"
    aggregation      = "Minimum" # above the threshold during the whole window, not one spike
    operator         = "GreaterThan"
    threshold        = var.backlog_alert_threshold

    dimension {
      name     = "EntityName"
      operator = "Include"
      values   = [azurerm_servicebus_queue.webhooks.name]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.this.id
  }
}
