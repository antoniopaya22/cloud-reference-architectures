# Workspace-based Application Insights: requests and traces of both apps, plus the platform logs of the
# storage accounts, the topic, Document Intelligence and Key Vault, in one Log Analytics workspace.
resource "azurerm_log_analytics_workspace" "this" {
  name                         = "${local.name}-file-processing-logs"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  sku                          = "PerGB2018"
  retention_in_days            = var.log_retention_days
  local_authentication_enabled = false
  tags                         = var.tags
}

resource "azurerm_application_insights" "this" {
  name                         = "${local.name}-file-processing-appi"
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
locals {
  diagnostics = {
    uploads-blobs = "${azurerm_storage_account.uploads.id}/blobServices/default"
    files-blobs   = "${azurerm_storage_account.files.id}/blobServices/default"
    files-queues  = "${azurerm_storage_account.files.id}/queueServices/default"
    files-tables  = "${azurerm_storage_account.files.id}/tableServices/default"
    topic         = azurerm_eventgrid_topic.scan_results.id
    docintel      = azurerm_cognitive_account.docintel.id
    key-vault     = azurerm_key_vault.stack.id
  }
}

resource "azurerm_monitor_diagnostic_setting" "platform" {
  for_each = local.diagnostics

  name                       = "to-log-analytics"
  target_resource_id         = each.value
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = each.key == "key-vault" ? "audit" : "allLogs"
  }
}

resource "azurerm_monitor_diagnostic_setting" "functions" {
  for_each = {
    api       = azurerm_function_app_flex_consumption.api.id
    processor = azurerm_function_app_flex_consumption.processor.id
  }

  name                       = "to-log-analytics"
  target_resource_id         = each.value
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "FunctionAppLogs"
  }
}

# --- Alerts --------------------------------------------------------------------------------------

resource "azurerm_monitor_action_group" "alerts" {
  name                = "${local.name}-file-processing-alerts"
  resource_group_name = azurerm_resource_group.this.name
  short_name          = "fileproc"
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

# Scan verdicts that never reach the queue: the processor would never see those files.
resource "azurerm_monitor_metric_alert" "events" {
  for_each = {
    dead-lettered    = { metric = "DeadLetteredCount", severity = 1 }
    dropped          = { metric = "DroppedEventCount", severity = 1 }
    delivery-retries = { metric = "DeliveryAttemptFailCount", severity = 3 }
  }

  name                = "${local.name}-scan-results-${each.key}"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_eventgrid_topic.scan_results.id]
  description         = "Event Grid could not deliver scan results to the processor queue (${each.value.metric})."
  severity            = each.value.severity
  frequency           = "PT5M"
  window_size         = "PT15M"
  tags                = var.tags

  criteria {
    metric_namespace = "Microsoft.EventGrid/topics"
    metric_name      = each.value.metric
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 0
  }

  action {
    action_group_id = azurerm_monitor_action_group.alerts.id
  }
}

# Log alerts run with their own identity, which may only read the workspace.
resource "azurerm_user_assigned_identity" "alerts" {
  name                = "${local.name}-alerts"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_role_assignment" "alerts_read_logs" {
  scope                = azurerm_log_analytics_workspace.this.id
  role_definition_name = "Log Analytics Reader"
  principal_id         = azurerm_user_assigned_identity.alerts.principal_id
  principal_type       = "ServicePrincipal"
}

locals {
  log_alerts = {
    function-failures = {
      severity    = 2
      description = "A function invocation failed (API error or processor exception that will be retried)."
      query       = "AppRequests | where Success == false"
    }
    malware-found = {
      severity    = 1
      description = "Defender for Storage found malware in an upload; the file was quarantined."
      query       = "AppTraces | where Message startswith \"malware verdict\""
    }
    poison-messages = {
      severity    = 1
      description = "A scan result failed every retry and went to the poison queue; the file is stuck."
      query       = "AppTraces | where Message has \"MaxDequeueCount\""
    }
  }
}

resource "azurerm_monitor_scheduled_query_rules_alert_v2" "logs" {
  for_each = local.log_alerts

  name                 = "${local.name}-${each.key}"
  location             = azurerm_resource_group.this.location
  resource_group_name  = azurerm_resource_group.this.name
  description          = each.value.description
  severity             = each.value.severity
  scopes               = [azurerm_log_analytics_workspace.this.id]
  evaluation_frequency = "PT5M"
  window_duration      = "PT15M"
  tags                 = var.tags

  criteria {
    query                   = each.value.query
    time_aggregation_method = "Count"
    operator                = "GreaterThan"
    threshold               = 0
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.alerts.id]
  }

  action {
    action_groups = [azurerm_monitor_action_group.alerts.id]
  }

  depends_on = [azurerm_role_assignment.alerts_read_logs]
}
