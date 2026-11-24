# Runs offline: `terraform test` in stack/ needs no Azure subscription.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000000"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-000000000001"
    }
  }
}

mock_provider "random" {}

variables {
  project     = "acme"
  environment = "dev"
  location    = "westeurope"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = azurerm_container_app.api.name == "acme-dev-api"
    error_message = "container app name must be <project>-<env>-api"
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.this.name == "acme-dev-pg"
    error_message = "server name must be <project>-<env>-pg"
  }
  assert {
    condition     = can(regex("^[a-z0-9]{3,24}$", azurerm_storage_account.spa.name))
    error_message = "storage account name must be 3-24 lowercase letters and digits"
  }
  assert {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$", azurerm_key_vault.this.name)) && !strcontains(azurerm_key_vault.this.name, "--")
    error_message = "key vault name must be a valid 3-24 character vault name"
  }
}

run "only_front_door_is_public" {
  command = plan

  assert {
    condition     = azurerm_container_app_environment.this.public_network_access == "Disabled"
    error_message = "the Container Apps environment must only be reachable through Private Link"
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.this.public_network_access_enabled == false
    error_message = "PostgreSQL must use private access"
  }
  assert {
    condition     = azurerm_managed_redis.this.public_network_access == "Disabled"
    error_message = "Redis must not be publicly reachable"
  }
  assert {
    condition     = azurerm_storage_account.spa.network_rules[0].default_action == "Deny" && azurerm_key_vault.this.network_acls[0].default_action == "Deny"
    error_message = "storage and key vault firewalls must deny by default"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_origin.api.private_link[0].target_type == "managedEnvironments" && azurerm_cdn_frontdoor_origin.spa.private_link[0].target_type == "web"
    error_message = "both Front Door origins must use Private Link"
  }
}

run "no_passwords_or_keys" {
  command = plan

  assert {
    condition     = azurerm_postgresql_flexible_server.this.authentication[0].password_auth_enabled == false && azurerm_postgresql_flexible_server.this.authentication[0].active_directory_auth_enabled
    error_message = "PostgreSQL must use Entra ID authentication only"
  }
  assert {
    condition     = azurerm_managed_redis.this.default_database[0].access_keys_authentication_enabled == false && azurerm_managed_redis.this.default_database[0].client_protocol == "Encrypted"
    error_message = "Redis must use Entra ID over TLS, with access keys disabled"
  }
  assert {
    condition     = azurerm_storage_account.spa.shared_access_key_enabled == false
    error_message = "storage shared keys must be disabled"
  }
  assert {
    condition     = azurerm_key_vault.this.rbac_authorization_enabled && azurerm_key_vault.this.purge_protection_enabled
    error_message = "key vault must use RBAC and purge protection"
  }
  assert {
    condition     = azurerm_postgresql_flexible_server_configuration.this["ssl_min_protocol_version"].value == "TLSv1.3"
    error_message = "PostgreSQL must require TLS 1.3"
  }
}

run "api_runs_as_its_own_identity" {
  command = plan

  assert {
    condition     = azurerm_container_app.api.identity[0].type == "UserAssigned"
    error_message = "the API must run with its user-assigned identity"
  }
  assert {
    condition     = azurerm_role_assignment.api_key_vault.role_definition_name == "Key Vault Secrets User"
    error_message = "the API identity may only read secrets"
  }
  assert {
    condition     = azurerm_container_app.api.ingress[0].allow_insecure_connections == false
    error_message = "ingress must be HTTPS only"
  }
  assert {
    condition     = azurerm_container_app.api.template[0].container[0].image == "mcr.microsoft.com/k8se/quickstart:latest"
    error_message = "the placeholder image is the default"
  }
}

run "waf_blocks_with_managed_rules" {
  command = plan

  assert {
    condition     = azurerm_cdn_frontdoor_profile.this.sku_name == "Premium_AzureFrontDoor" && azurerm_cdn_frontdoor_firewall_policy.this.mode == "Prevention"
    error_message = "Front Door must be Premium with the WAF in Prevention mode"
  }
  assert {
    condition     = contains([for r in azurerm_cdn_frontdoor_firewall_policy.this.managed_rule : r.type], "Microsoft_DefaultRuleSet")
    error_message = "the default managed rule set must be enabled"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_firewall_policy.this.custom_rule[0].type == "RateLimitRule"
    error_message = "the API must be rate limited"
  }
}

run "prod_protections" {
  command = plan

  variables {
    environment                   = "prod"
    delete_lock                   = true
    postgres_sku                  = "GP_Standard_D2ds_v5"
    postgres_high_availability    = true
    postgres_geo_redundant_backup = true
  }

  assert {
    condition     = length(azurerm_management_lock.this) == 1
    error_message = "prod must lock the resource group"
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.this.high_availability[0].mode == "ZoneRedundant"
    error_message = "prod must have a zone-redundant standby"
  }
}

run "rejects_names_too_long_for_container_apps" {
  command = plan

  variables {
    project     = "acme-customer-portal"
    environment = "staging01"
  }

  expect_failures = [azurerm_resource_group.this]
}

run "rejects_bad_project_name" {
  command = plan

  variables {
    project = "Acme_Corp"
  }

  expect_failures = [var.project]
}
