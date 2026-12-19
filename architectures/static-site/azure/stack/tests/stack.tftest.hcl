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
    condition     = azurerm_resource_group.this.name == "acme-dev-static-site"
    error_message = "resource group must be <project>-<env>-static-site"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_profile.this.name == "acme-dev-afd"
    error_message = "Front Door profile must be <project>-<env>-afd"
  }
  assert {
    condition     = startswith(azurerm_function_app_flex_consumption.form.name, "acme-dev-form-")
    error_message = "function app must be <project>-<env>-form-<suffix>"
  }
  assert {
    condition = alltrue([
      for n in [azurerm_storage_account.site.name, azurerm_storage_account.function.name] : can(regex("^[a-z0-9]{3,24}$", n))
    ])
    error_message = "storage account names must be 3-24 lowercase letters and digits"
  }
  assert {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$", azurerm_key_vault.this.name)) && !strcontains(azurerm_key_vault.this.name, "--")
    error_message = "key vault name must be a valid 3-24 character vault name"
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
      for n in [azurerm_storage_account.site.name, azurerm_storage_account.function.name] : can(regex("^[a-z0-9]{3,24}$", n))
    ])
    error_message = "storage account names must stay within 24 characters"
  }
  assert {
    condition     = length(azurerm_key_vault.this.name) <= 24
    error_message = "key vault name must stay within 24 characters"
  }
}

run "origin_is_private" {
  command = plan

  assert {
    condition     = azurerm_cdn_frontdoor_profile.this.sku_name == "Premium_AzureFrontDoor"
    error_message = "Private Link origins need Front Door Premium"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_origin.site.private_link[0].target_type == "web" && azurerm_cdn_frontdoor_origin.site.certificate_name_check_enabled
    error_message = "the site origin must be the static website through Private Link, with certificate checks"
  }
  assert {
    condition     = azurerm_storage_account.site.network_rules[0].default_action == "Deny" && azurerm_storage_account.site.allow_nested_items_to_be_public == false
    error_message = "the site storage must deny the internet and allow no public containers"
  }
  assert {
    condition     = azurerm_storage_account.site.shared_access_key_enabled == false && azurerm_storage_account.function.shared_access_key_enabled == false
    error_message = "storage shared keys must be disabled"
  }
}

run "form_only_answers_this_front_door" {
  command = plan

  assert {
    condition     = azurerm_function_app_flex_consumption.form.site_config[0].ip_restriction_default_action == "Deny"
    error_message = "the function must deny by default"
  }
  assert {
    condition = (
      azurerm_function_app_flex_consumption.form.site_config[0].ip_restriction[0].service_tag == "AzureFrontDoor.Backend" &&
      length(azurerm_function_app_flex_consumption.form.site_config[0].ip_restriction[0].headers[0].x_azure_fdid) == 1
    )
    error_message = "only the Front Door service tag carrying this profile's X-Azure-FDID may reach the function"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.form.site_config[0].scm_ip_restriction_default_action == "Deny" && length(azurerm_function_app_flex_consumption.form.site_config[0].scm_ip_restriction) == 0
    error_message = "without deployer_ip_ranges the deployment endpoint must be closed"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.form.https_only && azurerm_function_app_flex_consumption.form.site_config[0].minimum_tls_version == "1.2"
    error_message = "the function must be HTTPS only with TLS 1.2"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_route.form.patterns_to_match == tolist(["/api/*"]) && length(azurerm_cdn_frontdoor_route.form.cache) == 0
    error_message = "the form must be on /api/* of the same endpoint and never cached"
  }
}

run "edge_serves_the_live_release" {
  command = plan

  variables {
    live_release = "a1b2c3d"
  }

  assert {
    condition     = azurerm_cdn_frontdoor_rule.live_release.actions[0].url_rewrite[0].destination_path == "/releases/a1b2c3d/" && azurerm_cdn_frontdoor_rule.live_release.actions[0].url_rewrite[0].preserve_unmatched_path_enabled
    error_message = "pages must be rewritten into the live release"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_rule.assets.conditions[0].request_path[0].values == tolist(["assets/"]) && azurerm_cdn_frontdoor_rule.assets.behaviour_on_match == "Stop"
    error_message = "hashed assets must stay outside the releases"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_rule.directory_redirect.actions[0].url_redirect[0].redirect_type == "Moved"
    error_message = "/dir must redirect to /dir/"
  }
  assert {
    condition     = azurerm_storage_account_static_website.site.error_404_document == "_errors/404.html"
    error_message = "the 404 page must live outside the releases"
  }
}

run "assets_cached_long_html_revalidated" {
  command = plan

  assert {
    condition     = azurerm_cdn_frontdoor_rule.assets.actions[0].route_configuration_override[0].caching[0].duration == "365.00:00:00"
    error_message = "hashed assets must stay a year at the edge"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_rule.assets.actions[0].modify_response_header[0].header_value == "public, max-age=31536000, immutable"
    error_message = "browsers must cache hashed assets for a year, immutable"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_rule.live_release.actions[0].modify_response_header[0].header_value == "no-cache" && azurerm_cdn_frontdoor_rule.live_release.actions[0].route_configuration_override[0].caching[0].duration == "00:05:00"
    error_message = "pages must be revalidated by browsers and kept briefly at the edge"
  }
}

run "tls_and_security_headers" {
  command = plan

  variables {
    custom_domain = "www.example.com"
  }

  override_resource {
    target          = azurerm_cdn_frontdoor_endpoint.this
    override_during = plan
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-static-site/providers/Microsoft.Cdn/profiles/acme-dev-afd/afdEndpoints/acme-dev"
      host_name = "acme-dev-abcdef.z01.azurefd.net"
    }
  }

  assert {
    condition     = azurerm_cdn_frontdoor_custom_domain.this[0].tls[0].minimum_version == "TLS12" && azurerm_cdn_frontdoor_custom_domain.this[0].tls[0].certificate_type == "ManagedCertificate"
    error_message = "the custom domain must use a managed certificate and TLS 1.2 or newer"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_route.pages.https_redirect_enabled && azurerm_cdn_frontdoor_route.pages.forwarding_protocol == "HttpsOnly"
    error_message = "HTTP must be redirected and origins reached over HTTPS"
  }
  assert {
    condition     = contains([for h in azurerm_cdn_frontdoor_rule.security_headers.actions[0].modify_response_header : h.header_name], "Strict-Transport-Security")
    error_message = "HSTS must be sent"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.form.app_settings.ALLOWED_ORIGINS == "https://acme-dev-abcdef.z01.azurefd.net,https://www.example.com"
    error_message = "the form must accept posts from its own host names only"
  }
}

run "secrets_only_at_runtime" {
  command = plan

  assert {
    condition     = azurerm_key_vault_secret.hmac.value_wo_version == 1 && azurerm_key_vault_secret.hmac.value == null
    error_message = "the HMAC key must be written with the write-only argument, never stored in the state"
  }
  assert {
    condition     = !anytrue([for k in keys(azurerm_function_app_flex_consumption.form.app_settings) : can(regex("(?i)(password|connection_?string|account_?key|sas|secret$)", k))])
    error_message = "no key, password or connection string may be passed to the function"
  }
  assert {
    condition     = contains(keys(azurerm_function_app_flex_consumption.form.app_settings), "KEY_VAULT_URI") && azurerm_function_app_flex_consumption.form.app_settings.HMAC_SECRET_NAME == "form-hmac-key"
    error_message = "the function must get the vault and the secret name, and read the value at runtime"
  }
  assert {
    condition     = azurerm_role_assignment.form["hmac-secret"].role_definition_name == "Key Vault Secrets User"
    error_message = "the function identity may only read its secret"
  }
  assert {
    condition     = azurerm_key_vault.this.rbac_authorization_enabled && azurerm_key_vault.this.purge_protection_enabled
    error_message = "key vault must use RBAC and purge protection"
  }
}

run "waf_blocks_and_limits_the_form" {
  command = plan

  assert {
    condition     = azurerm_cdn_frontdoor_firewall_policy.this.mode == "Prevention" && contains([for r in azurerm_cdn_frontdoor_firewall_policy.this.managed_rule : r.type], "Microsoft_BotManagerRuleSet")
    error_message = "the WAF must block, with the bot manager rule set"
  }
  assert {
    condition     = azurerm_cdn_frontdoor_firewall_policy.this.custom_rule[0].rate_limit_threshold == 20
    error_message = "the form must be rate limited per IP"
  }
  assert {
    condition     = azurerm_storage_management_policy.function.rule[0].actions[0].base_blob[0].delete_after_days_since_creation_greater_than == 90
    error_message = "submissions must be deleted after the retention period"
  }
}

run "prod_protections" {
  command = plan

  variables {
    environment           = "prod"
    delete_lock           = true
    site_replication_type = "ZRS"
  }

  assert {
    condition     = length(azurerm_management_lock.this) == 1
    error_message = "prod must lock the resource group"
  }
  assert {
    condition     = azurerm_storage_account.site.account_replication_type == "ZRS"
    error_message = "prod keeps the site zone-redundant"
  }
}

run "dev_has_no_lock" {
  command = plan

  assert {
    condition     = length(azurerm_management_lock.this) == 0
    error_message = "dev must stay deletable"
  }
}

run "rejects_bad_release" {
  command = plan

  variables {
    live_release = "../etc"
  }

  expect_failures = [var.live_release]
}

run "rejects_bad_project_name" {
  command = plan

  variables {
    project = "Acme_Corp"
  }

  expect_failures = [var.project]
}
