# Workspace-based Application Insights: OpenTelemetry traces from the orchestrator and the ingestion job
# (rag.ask > embed, retrieve, llm …) and the platform logs of every service, in one workspace.
# Prompts and answers are only recorded when log_prompts = true.
resource "azurerm_log_analytics_workspace" "this" {
  name                = "${local.name}-ai-rag-logs"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  tags                = var.tags
}

resource "azurerm_application_insights" "this" {
  name                         = "${local.name}-ai-rag-appi"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  workspace_id                 = azurerm_log_analytics_workspace.this.id
  application_type             = "web"
  local_authentication_enabled = false # ingestion only with Entra ID tokens
  tags                         = var.tags
}

locals {
  # Platform logs Application Insights does not collect. Model request logs hold metadata (deployment,
  # tokens, latency, filter results), not prompt text.
  diagnostics = {
    ai        = { target = azurerm_cognitive_account.this.id, group = "allLogs", categories = [] }
    search    = { target = azurerm_search_service.this.id, group = "allLogs", categories = [] }
    key-vault = { target = azurerm_key_vault.stack.id, group = "audit", categories = [] }
    blobs     = { target = "${azurerm_storage_account.docs.id}/blobServices/default", group = null, categories = ["StorageRead", "StorageWrite", "StorageDelete"] }
    queue     = { target = "${azurerm_storage_account.docs.id}/queueServices/default", group = null, categories = ["StorageRead", "StorageWrite", "StorageDelete"] }
  }
}

resource "azurerm_monitor_diagnostic_setting" "this" {
  for_each = local.diagnostics

  name                       = "to-log-analytics"
  target_resource_id         = each.value.target
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  dynamic "enabled_log" {
    for_each = each.value.group == null ? [] : [each.value.group]
    content {
      category_group = enabled_log.value
    }
  }

  dynamic "enabled_log" {
    for_each = toset(each.value.categories)
    content {
      category = enabled_log.value
    }
  }
}
