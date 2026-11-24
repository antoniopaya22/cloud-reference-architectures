# Runs offline: `terraform test` in stack/ needs no Azure subscription or Entra ID tenant.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000000"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-000000000000"
      client_id       = "00000000-0000-0000-0000-000000000000"
    }
  }
}

mock_provider "azuread" {}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = azurerm_resource_group.this.name == "acme-dev-serverless-api"
    error_message = "resource group must be <project>-<env>-serverless-api"
  }
  assert {
    condition     = can(regex("^acme-dev-api-[0-9a-f]{6}$", azurerm_function_app_flex_consumption.api.name))
    error_message = "function app must be <project>-<env>-api-<suffix>"
  }
  assert {
    condition     = can(regex("^[a-z0-9]{3,24}$", azurerm_storage_account.function.name))
    error_message = "storage account name must be 3-24 lowercase letters and digits"
  }
  assert {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$", azurerm_key_vault.stack.name))
    error_message = "key vault name must be 3-24 characters"
  }
}

run "long_names_still_fit" {
  command = plan

  variables {
    project     = "acme-payments-platfrm"
    environment = "production"
  }

  assert {
    condition     = length(azurerm_storage_account.function.name) <= 24 && length(azurerm_key_vault.stack.name) <= 24
    error_message = "derived storage account and key vault names must stay within 24 characters"
  }
}

run "cosmos_is_serverless_keyless_and_recoverable" {
  command = plan

  assert {
    condition     = contains([for c in azurerm_cosmosdb_account.this.capabilities : c.name], "EnableServerless")
    error_message = "Cosmos DB must use serverless capacity mode"
  }
  assert {
    condition     = azurerm_cosmosdb_account.this.local_authentication_enabled == false
    error_message = "Cosmos DB keys must be disabled; access is Entra ID RBAC only"
  }
  assert {
    condition     = azurerm_cosmosdb_account.this.backup[0].type == "Continuous"
    error_message = "continuous backup (point-in-time restore) must be on"
  }
  assert {
    condition     = length(azurerm_management_lock.cosmos) == 0
    error_message = "no delete lock unless deletion_protection is set"
  }
}

run "function_is_bounded_and_keyless" {
  command = plan

  assert {
    condition     = azurerm_function_app_flex_consumption.api.maximum_instance_count == 20
    error_message = "maximum instance count must cap the function by default"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.api.storage_authentication_type == "UserAssignedIdentity"
    error_message = "the function must reach its storage with its identity"
  }
  assert {
    condition     = azurerm_storage_account.function.shared_access_key_enabled == false
    error_message = "shared keys must be disabled on the function storage account"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.api.auth_settings_v2[0].require_authentication
    error_message = "the function app must only accept Entra ID tokens"
  }
}

run "api_is_rate_limited_and_traced" {
  command = plan

  assert {
    condition     = azurerm_api_management.this.sku_name == "Consumption_0"
    error_message = "API Management must use the Consumption tier"
  }
  assert {
    condition     = azurerm_api_management_api.items.subscription_required
    error_message = "the API must require a subscription key, rate-limit counts per subscription"
  }
  assert {
    condition     = length(azurerm_api_management_api_operation.items) == 3
    error_message = "expected three operations"
  }
  assert {
    condition     = azurerm_api_management_api_diagnostic.items.http_correlation_protocol == "W3C"
    error_message = "gateway and function traces must correlate with W3C trace context"
  }
  assert {
    condition     = azurerm_application_insights.this.local_authentication_enabled == false
    error_message = "Application Insights must only accept Entra ID authenticated telemetry"
  }
}

run "data_uses_the_stack_key" {
  command = plan

  assert {
    condition     = azurerm_key_vault.stack.purge_protection_enabled
    error_message = "purge protection is required for customer-managed keys"
  }
  assert {
    condition     = azurerm_key_vault_key.stack.key_type == "RSA-HSM"
    error_message = "the stack key must be HSM-protected"
  }
  assert {
    condition     = azurerm_key_vault_key.stack.rotation_policy[0].automatic[0].time_after_creation == "P365D"
    error_message = "the stack key must rotate yearly"
  }
}

run "production_protections" {
  command = plan

  variables {
    environment         = "prod"
    deletion_protection = true
    cosmos_backup_tier  = "Continuous30Days"
  }

  assert {
    condition     = length(azurerm_management_lock.cosmos) == 1
    error_message = "deletion_protection must lock the Cosmos DB account"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project                     = "Acme_Corp"
    function_instance_memory_mb = 1024
  }

  expect_failures = [var.project, var.function_instance_memory_mb]
}
