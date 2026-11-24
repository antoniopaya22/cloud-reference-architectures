# Who can do what, in one file. Every runtime component has its own user-assigned identity and only the
# roles it uses, each scoped to the single resource it touches. No keys or passwords anywhere.

# orders: writes orders + outbox (PostgreSQL role created by the migrations job, no Azure role needed).
# relay:  reads the outbox (PostgreSQL role) and sends to the topic.
# migrate: Entra administrator of the PostgreSQL server (data.tf).
resource "azurerm_user_assigned_identity" "app" {
  for_each = toset(["orders", "relay", "migrate"])

  name                = "${local.name}-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Pulls the image for the three container workloads and does nothing else (like an execution role):
# the runtime identities above cannot read the registry.
resource "azurerm_user_assigned_identity" "pull" {
  name                = "${local.name}-image-pull"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_role_assignment" "pull" {
  count = var.container_registry_id == null ? 0 : 1

  scope                = var.container_registry_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.pull.principal_id
  principal_type       = "ServicePrincipal"
}

# The relay may send to this topic only: not receive, not manage, not other entities.
resource "azurerm_role_assignment" "relay_sender" {
  scope                = azurerm_servicebus_topic.orders.id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = azurerm_user_assigned_identity.app["relay"].principal_id
  principal_type       = "ServicePrincipal"
}

# --- consumers -----------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "consumer" {
  for_each = local.consumers

  name                = "${local.name}-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Each consumer receives from its own subscription only; it cannot read another consumer's copy.
resource "azurerm_role_assignment" "consumer_receiver" {
  for_each = local.consumers

  scope                = azurerm_servicebus_subscription.consumer[each.key].id
  role_definition_name = "Azure Service Bus Data Receiver"
  principal_id         = azurerm_user_assigned_identity.consumer[each.key].principal_id
  principal_type       = "ServicePrincipal"
}

# The Functions host keeps leases and its deployment package in blobs of the consumer's own account.
resource "azurerm_role_assignment" "consumer_host_storage" {
  for_each = local.consumers

  scope                = azurerm_storage_account.consumer[each.key].id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_user_assigned_identity.consumer[each.key].principal_id
  principal_type       = "ServicePrincipal"
}

# Idempotency tables: billing and notifications write to their own table only.
resource "azurerm_role_assignment" "consumer_table" {
  for_each = azurerm_storage_table.processed

  scope                = each.value.resource_manager_id
  role_definition_name = "Storage Table Data Contributor"
  principal_id         = azurerm_user_assigned_identity.consumer[each.key].principal_id
  principal_type       = "ServicePrincipal"
}

# Analytics writes raw events to the lake's events container only.
resource "azurerm_role_assignment" "analytics_lake" {
  scope                = azurerm_storage_container.events.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.consumer["analytics"].principal_id
  principal_type       = "ServicePrincipal"
}

# E-mail through an existing Communication Services resource, scoped to that resource. Azure has no
# send-only built-in role for e-mail; replace it with a custom role once your tenant has one.
resource "azurerm_role_assignment" "notifications_email" {
  count = var.communication_service == null ? 0 : 1

  scope                = var.communication_service.id
  role_definition_name = "Communication and Email Service Owner"
  principal_id         = azurerm_user_assigned_identity.consumer["notifications"].principal_id
  principal_type       = "ServicePrincipal"
}

# Application Insights has local (key) auth disabled: senders need this role.
resource "azurerm_role_assignment" "telemetry" {
  for_each = local.consumers

  scope                = azurerm_application_insights.this.id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_user_assigned_identity.consumer[each.key].principal_id
  principal_type       = "ServicePrincipal"
}
