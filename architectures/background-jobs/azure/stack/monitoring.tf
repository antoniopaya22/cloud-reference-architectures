# Logs of the API, the worker and scheduler executions, Service Bus, Key Vault and storage in one workspace.
resource "azurerm_log_analytics_workspace" "this" {
  name                         = "${local.name}-background-jobs-logs"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  sku                          = "PerGB2018"
  retention_in_days            = var.log_retention_days
  local_authentication_enabled = false # ingestion only through diagnostic settings and Entra ID
  tags                         = var.tags
}

resource "azurerm_monitor_diagnostic_setting" "apps" {
  name                           = "to-log-analytics"
  target_resource_id             = azurerm_container_app_environment.this.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.this.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "ContainerAppConsoleLogs"
  }
  enabled_log {
    category = "ContainerAppSystemLogs"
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

  enabled_metric {
    category = "AllMetrics"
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

resource "azurerm_monitor_diagnostic_setting" "storage" {
  for_each = toset(["blobServices", "tableServices"])

  name                       = "to-log-analytics"
  target_resource_id         = "${azurerm_storage_account.this.id}/${each.key}/default"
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

# Alerts go to this action group; with no alert_email it has no receivers and alerts only show in the portal.
resource "azurerm_monitor_action_group" "this" {
  name                = "${local.name}-background-jobs"
  resource_group_name = azurerm_resource_group.this.name
  short_name          = substr("jobs${local.compact}", 0, 12)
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

# Anything in the dead-letter subqueue needs a person: inspect it, fix the cause, replay or discard it.
resource "azurerm_monitor_metric_alert" "dead_letters" {
  name                = "${local.name}-jobs-dead-letters"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_servicebus_namespace.this.id]
  description         = "Messages in the dead-letter subqueue of ${azurerm_servicebus_queue.jobs.name}: jobs that failed ${var.queue_max_delivery_count} times or expired."
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT5M"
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
      values   = [azurerm_servicebus_queue.jobs.name]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.this.id
  }
}

# Service Bus has no "age of the oldest message" metric: a backlog that stays above the threshold for
# the whole window is the signal that workers are stuck, capped or failing.
resource "azurerm_monitor_metric_alert" "backlog" {
  name                = "${local.name}-jobs-backlog"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_servicebus_namespace.this.id]
  description         = "More than ${var.backlog_alert_threshold} jobs waiting in ${azurerm_servicebus_queue.jobs.name} for 15 minutes."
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
      values   = [azurerm_servicebus_queue.jobs.name]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.this.id
  }
}
