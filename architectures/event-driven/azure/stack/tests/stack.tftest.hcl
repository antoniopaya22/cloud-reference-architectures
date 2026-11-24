# Runs offline: `terraform test` in stack/ needs no Azure subscription.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000000"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-000000000001"
    }
  }
  # Resource IDs in the shape azurerm parses when a mocked run is applied.
  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven"
    }
  }
  mock_resource "azurerm_virtual_network" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Network/virtualNetworks/vnet"
    }
  }
  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Network/virtualNetworks/vnet/subnets/subnet"
    }
  }
  mock_resource "azurerm_network_security_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Network/networkSecurityGroups/nsg"
    }
  }
  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Network/privateDnsZones/zone"
    }
  }
  mock_resource "azurerm_key_vault" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.KeyVault/vaults/kv"
    }
  }
  mock_resource "azurerm_key_vault_key" {
    defaults = {
      id                      = "https://kv.vault.azure.net/keys/key/00000000000000000000000000000000"
      versionless_id          = "https://kv.vault.azure.net/keys/key"
      resource_versionless_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.KeyVault/vaults/kv/keys/key"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ManagedIdentity/userAssignedIdentities/identity"
      principal_id = "00000000-0000-0000-0000-00000000000a"
    }
  }
  mock_resource "azurerm_servicebus_namespace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ServiceBus/namespaces/sb"
    }
  }
  mock_resource "azurerm_servicebus_topic" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ServiceBus/namespaces/sb/topics/orders"
    }
  }
  mock_resource "azurerm_servicebus_subscription" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ServiceBus/namespaces/sb/topics/orders/subscriptions/consumer"
    }
  }
  mock_resource "azurerm_servicebus_queue" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ServiceBus/namespaces/sb/queues/dlq"
    }
  }
  mock_resource "azurerm_storage_account" {
    defaults = {
      id                     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Storage/storageAccounts/account"
      primary_blob_endpoint  = "https://account.blob.core.windows.net/"
      primary_table_endpoint = "https://account.table.core.windows.net/"
    }
  }
  mock_resource "azurerm_storage_container" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Storage/storageAccounts/account/blobServices/default/containers/container"
    }
  }
  mock_resource "azurerm_storage_table" {
    defaults = {
      resource_manager_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Storage/storageAccounts/account/tableServices/default/tables/table"
    }
  }
  mock_resource "azurerm_service_plan" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Web/serverFarms/plan"
    }
  }
  mock_resource "azurerm_container_app_environment" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.App/managedEnvironments/cae"
    }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.OperationalInsights/workspaces/logs"
    }
  }
  mock_resource "azurerm_application_insights" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Insights/components/appi"
    }
  }
  mock_resource "azurerm_postgresql_flexible_server" {
    defaults = {
      id   = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.DBforPostgreSQL/flexibleServers/pg"
      fqdn = "pg.private.postgres.database.azure.com"
    }
  }
  mock_resource "azurerm_function_app_flex_consumption" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Web/sites/function"
    }
  }
  mock_resource "azurerm_monitor_action_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.Insights/actionGroups/alerts"
    }
  }
}

variables {
  project     = "acme"
  environment = "dev"
  location    = "westeurope"
  app_image   = "acmeregistry.azurecr.io/event-driven:1"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = azurerm_resource_group.this.name == "acme-dev-event-driven"
    error_message = "resource group must be <project>-<env>-event-driven"
  }
  assert {
    condition     = azurerm_container_app.orders.name == "acme-dev-orders" && azurerm_container_app_job.relay.name == "acme-dev-relay"
    error_message = "orders service and relay must be <project>-<env>-orders and <project>-<env>-relay"
  }
  assert {
    condition     = alltrue([for k, f in azurerm_function_app_flex_consumption.consumer : can(regex("^acme-dev-${k}-[0-9a-f]{6}$", f.name))])
    error_message = "consumer function apps must be <project>-<env>-<consumer>-<suffix>"
  }
  assert {
    condition = alltrue([
      for a in concat(values(azurerm_storage_account.consumer), [azurerm_storage_account.lake]) : can(regex("^[a-z0-9]{3,24}$", a.name))
    ])
    error_message = "storage account names must be 3-24 lowercase letters and digits"
  }
}

run "long_names_still_fit" {
  command = plan

  variables {
    project     = "acme-payments"
    environment = "production"
  }

  assert {
    condition = alltrue([
      for n in concat([for a in azurerm_storage_account.consumer : a.name], [azurerm_storage_account.lake.name, azurerm_key_vault.stack.name]) : length(n) <= 24
    ])
    error_message = "derived storage account and key vault names must stay within 24 characters"
  }
  assert {
    condition     = length(azurerm_container_app_job.migrate.name) <= 32
    error_message = "container app job names are limited to 32 characters"
  }
}

run "each_consumer_has_its_own_subscription_and_dead_letter_queue" {
  command = plan

  assert {
    condition     = length(azurerm_servicebus_subscription.consumer) == 3 && length(azurerm_servicebus_queue.dead_letters) == 3
    error_message = "billing, notifications and analytics each need a subscription and a dead-letter queue"
  }
  assert {
    condition = alltrue([
      for k, s in azurerm_servicebus_subscription.consumer :
      s.dead_lettering_on_message_expiration && s.dead_lettering_on_filter_evaluation_error && s.max_delivery_count == 10 &&
      s.forward_dead_lettered_messages_to == "${k}-dlq"
    ])
    error_message = "every subscription must dead-letter expired and unfilterable messages after 10 deliveries into its own queue"
  }
  assert {
    condition     = azurerm_servicebus_topic.orders.requires_duplicate_detection
    error_message = "the topic must drop relay resends with the same message ID"
  }
  assert {
    condition     = azurerm_servicebus_subscription_rule.by_type["billing"].name == "$Default" && azurerm_servicebus_subscription_rule.by_type["billing"].correlation_filter[0].label == "order.created" && !contains(keys(azurerm_servicebus_subscription_rule.by_type), "analytics")
    error_message = "billing must replace the catch-all rule with an event-type filter; analytics takes every event"
  }
  assert {
    condition     = length(azurerm_monitor_metric_alert.dead_letters) == 3 && alltrue([for k, a in azurerm_monitor_metric_alert.dead_letters : one(a.criteria[0].dimension[0].values) == "${k}-dlq"])
    error_message = "there must be one alert per consumer dead-letter queue"
  }
}

run "identities_are_least_privilege" {
  command = apply

  # Distinct principals, so a role landing on the wrong identity would show.
  override_resource {
    target = azurerm_user_assigned_identity.consumer["billing"]
    values = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ManagedIdentity/userAssignedIdentities/billing"
      principal_id = "00000000-0000-0000-0000-0000000000b1"
    }
  }
  override_resource {
    target = azurerm_user_assigned_identity.consumer["notifications"]
    values = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ManagedIdentity/userAssignedIdentities/notifications"
      principal_id = "00000000-0000-0000-0000-0000000000b2"
    }
  }
  override_resource {
    target = azurerm_user_assigned_identity.consumer["analytics"]
    values = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ManagedIdentity/userAssignedIdentities/analytics"
      principal_id = "00000000-0000-0000-0000-0000000000b3"
    }
  }
  override_resource {
    target = azurerm_user_assigned_identity.app["migrate"]
    values = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-event-driven/providers/Microsoft.ManagedIdentity/userAssignedIdentities/migrate"
      principal_id = "00000000-0000-0000-0000-0000000000c1"
    }
  }

  assert {
    condition     = azurerm_role_assignment.relay_sender.scope == azurerm_servicebus_topic.orders.id && azurerm_role_assignment.relay_sender.role_definition_name == "Azure Service Bus Data Sender"
    error_message = "the relay may only send, and only to the orders topic"
  }
  assert {
    condition = alltrue([
      for k, r in azurerm_role_assignment.consumer_receiver :
      r.scope == azurerm_servicebus_subscription.consumer[k].id && r.principal_id == azurerm_user_assigned_identity.consumer[k].principal_id &&
      r.role_definition_name == "Azure Service Bus Data Receiver"
    ])
    error_message = "each consumer may only receive from its own subscription"
  }
  assert {
    condition = alltrue([
      for k, r in azurerm_role_assignment.consumer_table : r.scope == azurerm_storage_table.processed[k].resource_manager_id
    ]) && azurerm_role_assignment.analytics_lake.scope == azurerm_storage_container.events.id
    error_message = "consumers write only to their own table or container"
  }
  assert {
    condition     = length(distinct([for i in azurerm_user_assigned_identity.consumer : i.principal_id])) == 3 && length(azurerm_role_assignment.pull) == 0
    error_message = "three distinct consumer identities; no registry role unless a registry is given"
  }
  assert {
    condition     = azurerm_postgresql_flexible_server_active_directory_administrator.migrate.object_id == azurerm_user_assigned_identity.app["migrate"].principal_id
    error_message = "only the migrations identity administers PostgreSQL; orders and relay get restricted roles"
  }
}

run "data_is_encrypted_and_keyless" {
  command = plan

  assert {
    condition     = azurerm_servicebus_namespace.this.local_auth_enabled == false && azurerm_servicebus_namespace.this.minimum_tls_version == "1.2"
    error_message = "Service Bus must accept Entra ID tokens only, over TLS 1.2+"
  }
  assert {
    condition = alltrue([
      for a in concat(values(azurerm_storage_account.consumer), [azurerm_storage_account.lake]) :
      a.shared_access_key_enabled == false && a.infrastructure_encryption_enabled && a.min_tls_version == "TLS1_2" && length(a.customer_managed_key) == 1
    ])
    error_message = "storage accounts must be key-less, double-encrypted with the stack key and TLS 1.2+"
  }
  assert {
    condition     = length(azurerm_postgresql_flexible_server.this.customer_managed_key) == 1 && azurerm_postgresql_flexible_server_configuration.this["ssl_min_protocol_version"].value == "TLSv1.3"
    error_message = "PostgreSQL must use the stack key and TLS 1.3"
  }
  assert {
    condition     = azurerm_key_vault_key.stack.key_type == "RSA-HSM" && azurerm_key_vault_key.stack.rotation_policy[0].automatic[0].time_after_creation == "P365D" && azurerm_key_vault.stack.purge_protection_enabled
    error_message = "the stack key must be HSM-protected, rotate yearly and be purge-protected"
  }
}

run "database_is_private_and_entra_only" {
  command = plan

  assert {
    condition     = azurerm_postgresql_flexible_server.this.public_network_access_enabled == false
    error_message = "PostgreSQL must use private access"
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.this.authentication[0].password_auth_enabled == false && azurerm_postgresql_flexible_server.this.authentication[0].active_directory_auth_enabled
    error_message = "PostgreSQL must accept Entra ID tokens only"
  }
  assert {
    condition     = azurerm_container_app.orders.ingress[0].external_enabled == false
    error_message = "the orders service must stay internal unless allowed IP ranges are given"
  }
  assert {
    condition     = alltrue([for f in azurerm_function_app_flex_consumption.consumer : f.site_config[0].ip_restriction_default_action == "Deny" && f.maximum_instance_count == 10])
    error_message = "consumers take no inbound calls and are capped"
  }
  assert {
    condition     = azurerm_container_app_job.relay.schedule_trigger_config[0].parallelism == 1
    error_message = "one relay replica per run keeps the outbox order"
  }
}

run "production_protections" {
  command = plan

  variables {
    environment                = "prod"
    delete_lock                = true
    postgres_sku               = "GP_Standard_D2ds_v5"
    postgres_high_availability = true
    orders_allowed_ip_ranges   = ["203.0.113.0/24"]
    container_registry_id      = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-shared/providers/Microsoft.ContainerRegistry/registries/acmeregistry"
    alert_email                = "oncall@example.com"
  }

  assert {
    condition     = length(azurerm_management_lock.this) == 1 && length(azurerm_postgresql_flexible_server.this.high_availability) == 1
    error_message = "prod must lock the resource group and run PostgreSQL zone-redundant"
  }
  assert {
    condition     = azurerm_container_app.orders.ingress[0].external_enabled && azurerm_container_app.orders.ingress[0].ip_security_restriction[0].ip_address_range == "203.0.113.0/24"
    error_message = "a public orders endpoint must be restricted to the given ranges"
  }
  assert {
    condition     = length(azurerm_role_assignment.pull) == 1 && azurerm_container_app.orders.registry[0].server == "acmeregistry.azurecr.io"
    error_message = "a private registry is pulled with the dedicated pull identity"
  }
  assert {
    condition     = length(azurerm_monitor_action_group.this.email_receiver) == 1
    error_message = "alert_email must add an e-mail receiver"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project            = "Acme_Corp"
    relay_poll_seconds = 90
    alert_email        = "not-an-address"
  }

  expect_failures = [var.project, var.relay_poll_seconds, var.alert_email]
}
