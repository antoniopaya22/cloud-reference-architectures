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
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks"
    }
  }
  mock_resource "azurerm_key_vault" {
    defaults = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.KeyVault/vaults/kv"
      vault_uri = "https://kv.vault.azure.net/"
    }
  }
  mock_resource "azurerm_key_vault_key" {
    defaults = {
      id                      = "https://kv.vault.azure.net/keys/key/00000000000000000000000000000000"
      versionless_id          = "https://kv.vault.azure.net/keys/key"
      resource_versionless_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.KeyVault/vaults/kv/keys/key"
    }
  }
  mock_resource "azurerm_key_vault_secret" {
    defaults = {
      id                      = "https://kv.vault.azure.net/secrets/secret/00000000000000000000000000000000"
      resource_versionless_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.KeyVault/vaults/kv/secrets/secret"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.ManagedIdentity/userAssignedIdentities/identity"
      principal_id = "00000000-0000-0000-0000-00000000000a"
      client_id    = "00000000-0000-0000-0000-00000000000b"
    }
  }
  mock_resource "azurerm_cosmosdb_account" {
    defaults = {
      id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.DocumentDB/databaseAccounts/cosmos"
      endpoint = "https://cosmos.documents.azure.com:443/"
    }
  }
  mock_resource "azurerm_cosmosdb_sql_role_definition" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.DocumentDB/databaseAccounts/cosmos/sqlRoleDefinitions/00000000-0000-0000-0000-000000000000"
    }
  }
  mock_resource "azurerm_servicebus_namespace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.ServiceBus/namespaces/sb"
    }
  }
  mock_resource "azurerm_servicebus_queue" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.ServiceBus/namespaces/sb/queues/webhooks"
    }
  }
  mock_resource "azurerm_storage_account" {
    defaults = {
      id                    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.Storage/storageAccounts/account"
      primary_blob_endpoint = "https://account.blob.core.windows.net/"
    }
  }
  mock_resource "azurerm_storage_container" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.Storage/storageAccounts/account/blobServices/default/containers/app-package"
    }
  }
  mock_resource "azurerm_service_plan" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.Web/serverFarms/plan"
    }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.OperationalInsights/workspaces/logs"
    }
  }
  mock_resource "azurerm_application_insights" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.Insights/components/appi"
    }
  }
  mock_resource "azurerm_function_app_flex_consumption" {
    defaults = {
      id               = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.Web/sites/function"
      default_hostname = "function.azurewebsites.net"
    }
  }
  mock_resource "azurerm_monitor_action_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.Insights/actionGroups/alerts"
    }
  }
}

mock_provider "random" {}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = azurerm_resource_group.this.name == "acme-dev-webhooks"
    error_message = "resource group must be <project>-<env>-webhooks"
  }
  assert {
    condition     = alltrue([for k, f in azurerm_function_app_flex_consumption.app : can(regex("^acme-dev-${k}-[0-9a-f]{6}$", f.name))])
    error_message = "function apps must be <project>-<env>-<receiver|processor>-<suffix>"
  }
  assert {
    condition     = can(regex("^acme-dev-inbox-[0-9a-f]{6}$", azurerm_cosmosdb_account.this.name)) && can(regex("^acme-dev-sb-[0-9a-f]{6}$", azurerm_servicebus_namespace.this.name))
    error_message = "inbox and namespace must be <project>-<env>-inbox-<suffix> and <project>-<env>-sb-<suffix>"
  }
  assert {
    condition     = alltrue([for a in values(azurerm_storage_account.app) : can(regex("^[a-z0-9]{3,24}$", a.name))])
    error_message = "storage account names must be 3-24 lowercase letters and digits"
  }
  assert {
    condition     = azurerm_key_vault_secret.signing["example"].name == "webhook-example"
    error_message = "each provider's signing secret must be webhook-<provider>"
  }
}

run "long_names_still_fit" {
  command = plan

  variables {
    project     = "acme-payments-platfrm"
    environment = "production"
  }

  assert {
    condition = alltrue([
      for n in concat([for a in azurerm_storage_account.app : a.name], [azurerm_key_vault.stack.name]) : length(n) <= 24
    ])
    error_message = "derived storage account and key vault names must stay within 24 characters"
  }
  assert {
    condition     = length(azurerm_cosmosdb_account.this.name) <= 44 && length(azurerm_servicebus_namespace.this.name) <= 50
    error_message = "Cosmos DB accounts are limited to 44 characters and Service Bus namespaces to 50"
  }
}

run "queue_dead_letters_and_deduplicates" {
  command = plan

  assert {
    condition     = azurerm_servicebus_queue.webhooks.max_delivery_count == 5 && azurerm_servicebus_queue.webhooks.dead_lettering_on_message_expiration
    error_message = "after five deliveries, or on expiry, a message must move to the dead-letter subqueue"
  }
  assert {
    condition     = azurerm_servicebus_queue.webhooks.requires_duplicate_detection && azurerm_servicebus_queue.webhooks.duplicate_detection_history_time_window == "PT10M"
    error_message = "the queue must drop a second message with the same MessageId"
  }
  assert {
    condition = (
      azurerm_monitor_metric_alert.dead_letters.criteria[0].metric_name == "DeadletteredMessages" &&
      azurerm_monitor_metric_alert.dead_letters.criteria[0].threshold == 0 &&
      one(azurerm_monitor_metric_alert.dead_letters.criteria[0].dimension[0].values) == "webhooks"
    )
    error_message = "a single dead-lettered message in the webhooks queue must raise the alert"
  }
}

run "inbox_is_serverless_partitioned_and_expires" {
  command = plan

  assert {
    condition     = contains([for c in azurerm_cosmosdb_account.this.capabilities : c.name], "EnableServerless") && azurerm_cosmosdb_account.this.backup[0].type == "Continuous"
    error_message = "the inbox must be serverless Cosmos DB with continuous backup"
  }
  assert {
    condition     = azurerm_cosmosdb_sql_container.inbox.partition_key_paths == tolist(["/provider"])
    error_message = "the inbox is partitioned by provider, so (provider, event ID) is unique"
  }
  assert {
    condition     = azurerm_cosmosdb_sql_container.inbox.default_ttl == 7 * 86400
    error_message = "the inbox TTL must follow inbox_retention_days"
  }
}

run "nothing_accepts_keys" {
  command = plan

  assert {
    condition     = azurerm_servicebus_namespace.this.local_auth_enabled == false && azurerm_servicebus_namespace.this.sku == "Standard"
    error_message = "Service Bus must be Standard and accept Entra ID tokens only"
  }
  assert {
    condition     = azurerm_cosmosdb_account.this.local_authentication_enabled == false
    error_message = "Cosmos DB keys must be disabled"
  }
  assert {
    condition     = alltrue([for a in values(azurerm_storage_account.app) : a.shared_access_key_enabled == false && length(a.customer_managed_key) == 1])
    error_message = "function storage must be key-less and encrypted with the stack key"
  }
  assert {
    condition     = azurerm_application_insights.this.local_authentication_enabled == false && azurerm_key_vault.stack.rbac_authorization_enabled
    error_message = "telemetry needs Entra ID and the vault uses RBAC, not access policies"
  }
}

run "identities_are_least_privilege" {
  command = apply

  variables {
    webhook_providers = ["github", "stripe"]
  }

  # Distinct principals, so a role landing on the wrong identity would show.
  override_resource {
    target = azurerm_user_assigned_identity.app["receiver"]
    values = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.ManagedIdentity/userAssignedIdentities/receiver"
      principal_id = "00000000-0000-0000-0000-0000000000a1"
      client_id    = "00000000-0000-0000-0000-0000000000c1"
    }
  }
  override_resource {
    target = azurerm_user_assigned_identity.app["processor"]
    values = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.ManagedIdentity/userAssignedIdentities/processor"
      principal_id = "00000000-0000-0000-0000-0000000000a2"
      client_id    = "00000000-0000-0000-0000-0000000000c2"
    }
  }
  override_resource {
    target = azurerm_key_vault_secret.signing["github"]
    values = {
      resource_versionless_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.KeyVault/vaults/kv/secrets/webhook-github"
    }
  }
  override_resource {
    target = azurerm_key_vault_secret.signing["stripe"]
    values = {
      resource_versionless_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-webhooks/providers/Microsoft.KeyVault/vaults/kv/secrets/webhook-stripe"
    }
  }

  assert {
    condition = length(azurerm_role_assignment.signing_secret) == 2 && alltrue([
      for p, r in azurerm_role_assignment.signing_secret :
      r.scope == azurerm_key_vault_secret.signing[p].resource_versionless_id && r.role_definition_name == "Key Vault Secrets User" &&
      r.principal_id == azurerm_user_assigned_identity.app["receiver"].principal_id
    ])
    error_message = "the receiver reads each signing secret through a role scoped to that secret, never the vault"
  }
  assert {
    condition = !anytrue([
      for r in concat(values(azurerm_role_assignment.signing_secret), values(azurerm_role_assignment.queue)) :
      r.principal_id == azurerm_user_assigned_identity.app["processor"].principal_id && strcontains(r.role_definition_name, "Key Vault")
    ]) && !contains(keys(azurerm_function_app_flex_consumption.app["processor"].app_settings), "KEY_VAULT_URI")
    error_message = "the processor must have no access to any secret"
  }
  assert {
    condition = (
      azurerm_role_assignment.queue["receiver"].role_definition_name == "Azure Service Bus Data Sender" &&
      azurerm_role_assignment.queue["processor"].role_definition_name == "Azure Service Bus Data Receiver" &&
      alltrue([for k, r in azurerm_role_assignment.queue : r.scope == azurerm_servicebus_queue.webhooks.id && r.principal_id == azurerm_user_assigned_identity.app[k].principal_id])
    )
    error_message = "the receiver may only send to the queue and the processor only receive from it"
  }
  assert {
    condition = (
      !anytrue([for a in one(azurerm_cosmosdb_sql_role_definition.inbox["processor"].permissions).data_actions : endswith(a, "/items/create")]) &&
      !anytrue(flatten([for d in values(azurerm_cosmosdb_sql_role_definition.inbox) : [for a in one(d.permissions).data_actions : endswith(a, "/items/delete") || endswith(a, "/*")]])) &&
      alltrue([for r in values(azurerm_cosmosdb_sql_role_assignment.inbox) : endswith(r.scope, "/dbs/webhooks/colls/inbox")])
    )
    error_message = "inbox roles are scoped to the container; only the receiver creates items and nobody deletes them"
  }
  assert {
    condition     = jsondecode(azurerm_function_app_flex_consumption.app["receiver"].app_settings["SIGNING_SECRETS"]) == { github = "webhook-github", stripe = "webhook-stripe" }
    error_message = "the receiver must know one secret name per provider"
  }
}

run "receiver_is_the_only_entry_point" {
  command = plan

  assert {
    condition     = azurerm_function_app_flex_consumption.app["processor"].site_config[0].ip_restriction_default_action == "Deny" && azurerm_function_app_flex_consumption.app["receiver"].site_config[0].ip_restriction_default_action == "Allow"
    error_message = "the processor takes no inbound calls; the receiver is the public webhook endpoint"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.app["processor"].maximum_instance_count == 2 && azurerm_function_app_flex_consumption.app["receiver"].maximum_instance_count == 10
    error_message = "both apps must be capped; the processor cap is the outbound rate limit"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.app["processor"].app_settings["TARGET_URL"] == "" && azurerm_function_app_flex_consumption.app["receiver"].app_settings["SIGNATURE_TOLERANCE_SECONDS"] == "300"
    error_message = "defaults: no outbound target, five-minute timestamp window"
  }
  assert {
    condition     = length(azurerm_management_lock.data) == 0 && length(azurerm_role_assignment.deployer_secrets) == 1
    error_message = "dev has no delete locks; the deployer may write the initial secrets"
  }
}

run "data_uses_the_stack_key" {
  command = plan

  assert {
    condition     = azurerm_key_vault.stack.purge_protection_enabled && azurerm_key_vault_key.stack.key_type == "RSA-HSM"
    error_message = "the stack key must be HSM-protected in a purge-protected vault"
  }
  assert {
    condition     = azurerm_key_vault_key.stack.rotation_policy[0].automatic[0].time_after_creation == "P365D"
    error_message = "the stack key must rotate yearly"
  }
}

run "production_protections" {
  command = plan

  variables {
    environment                    = "prod"
    deletion_protection            = true
    inbox_retention_days           = 30
    cosmos_backup_tier             = "Continuous30Days"
    target_url                     = "https://erp.example.com/hooks"
    alert_email                    = "oncall@example.com"
    grant_deployer_secrets_officer = false
  }

  assert {
    condition     = toset(keys(azurerm_management_lock.data)) == toset(["cosmos", "servicebus"])
    error_message = "deletion_protection must lock the inbox and the namespace"
  }
  assert {
    condition     = azurerm_cosmosdb_sql_container.inbox.default_ttl == 30 * 86400 && azurerm_cosmosdb_account.this.backup[0].tier == "Continuous30Days"
    error_message = "prod keeps events longer and has a longer restore window"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.app["processor"].app_settings["TARGET_URL"] == "https://erp.example.com/hooks" && length(azurerm_monitor_action_group.this.email_receiver) == 1
    error_message = "target_url reaches the processor and alert_email adds a receiver"
  }
  assert {
    condition     = length(azurerm_role_assignment.deployer_secrets) == 0
    error_message = "no deployer data role when CI gets it elsewhere"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project           = "Acme_Corp"
    webhook_providers = ["Stripe_Live"]
    target_url        = "http://erp.example.com"
    alert_email       = "not-an-address"
  }

  expect_failures = [var.project, var.webhook_providers, var.target_url, var.alert_email]
}
