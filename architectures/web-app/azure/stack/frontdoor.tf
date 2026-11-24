# Front Door Premium is the only public entry point. Premium (not Standard) because it is the tier
# with managed WAF rule sets and Private Link origins: neither the storage account nor the Container
# Apps environment accepts traffic from the internet.
resource "azurerm_cdn_frontdoor_profile" "this" {
  name                     = "${local.name}-afd"
  resource_group_name      = azurerm_resource_group.this.name
  sku_name                 = "Premium_AzureFrontDoor"
  response_timeout_seconds = 60
  tags                     = var.tags
}

resource "azurerm_cdn_frontdoor_endpoint" "this" {
  name                     = local.name # Front Door appends its own hash to the host name
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
  tags                     = var.tags
}

# --- SPA: storage static website through Private Link ---------------------------------------------

resource "azurerm_cdn_frontdoor_origin_group" "spa" {
  name                     = "spa"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id

  load_balancing {}

  health_probe {
    protocol            = "Https"
    request_type        = "HEAD"
    path                = "/"
    interval_in_seconds = 120
  }
}

resource "azurerm_cdn_frontdoor_origin" "spa" {
  name                           = "static-website"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.spa.id
  host_name                      = azurerm_storage_account.spa.primary_web_host
  origin_host_header             = azurerm_storage_account.spa.primary_web_host
  certificate_name_check_enabled = true

  # Creates a private endpoint connection on the storage account that must be approved once (README).
  private_link {
    target_type            = "web"
    private_link_target_id = azurerm_storage_account.spa.id
    location               = azurerm_resource_group.this.location
    request_message        = "Front Door ${local.name}"
  }
}

resource "azurerm_cdn_frontdoor_route" "spa" {
  name                          = "spa"
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.this.id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.spa.id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.spa.id]
  patterns_to_match             = ["/*"]
  supported_protocols           = ["Http", "Https"]
  https_redirect_enabled        = true
  forwarding_protocol           = "HttpsOnly"
  link_to_default_domain        = true

  cache {
    query_string_caching_behavior = "IgnoreQueryString"
    compression_enabled           = true
    content_types_to_compress     = ["text/html", "text/css", "application/javascript", "application/json", "image/svg+xml"]
  }
}

# --- API: Container Apps environment through Private Link -----------------------------------------

resource "azurerm_cdn_frontdoor_origin_group" "api" {
  name                     = "api"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id

  load_balancing {}

  health_probe {
    protocol            = "Https"
    request_type        = "GET"
    path                = var.api_health_path
    interval_in_seconds = 60
  }
}

resource "azurerm_cdn_frontdoor_origin" "api" {
  name                           = "container-app"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.api.id
  host_name                      = azurerm_container_app.api.ingress[0].fqdn
  origin_host_header             = azurerm_container_app.api.ingress[0].fqdn
  certificate_name_check_enabled = true

  # Creates a private endpoint connection on the environment that must be approved once (README).
  private_link {
    target_type            = "managedEnvironments"
    private_link_target_id = azurerm_container_app_environment.this.id
    location               = azurerm_resource_group.this.location
    request_message        = "Front Door ${local.name}"
  }
}

resource "azurerm_cdn_frontdoor_route" "api" {
  name                          = "api"
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.this.id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.api.id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.api.id]
  patterns_to_match             = ["/api/*"]
  supported_protocols           = ["Https"]
  https_redirect_enabled        = false
  forwarding_protocol           = "HttpsOnly"
  link_to_default_domain        = true
  # no cache block: API responses are never cached at the edge
}

# --- WAF --------------------------------------------------------------------------------------------

resource "azurerm_cdn_frontdoor_firewall_policy" "this" {
  name                       = local.waf_name
  resource_group_name        = azurerm_resource_group.this.name
  sku_name                   = azurerm_cdn_frontdoor_profile.this.sku_name
  enabled                    = true
  mode                       = var.waf_mode
  request_body_check_enabled = true
  tags                       = var.tags

  managed_rule {
    type    = "Microsoft_DefaultRuleSet"
    version = "2.1"
    action  = "Block"
  }

  managed_rule {
    type    = "Microsoft_BotManagerRuleSet"
    version = "1.1"
    action  = "Block"
  }

  # Per client IP: requests per minute to the API before Front Door answers 429/403.
  custom_rule {
    name                           = "RateLimitApi"
    type                           = "RateLimitRule"
    priority                       = 100
    action                         = "Block"
    rate_limit_duration_in_minutes = 1
    rate_limit_threshold           = var.waf_rate_limit_per_minute

    match_condition {
      match_variable = "RequestUri"
      operator       = "Contains"
      match_values   = ["/api/"]
    }
  }
}

resource "azurerm_cdn_frontdoor_security_policy" "this" {
  name                     = "${local.name}-waf"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id

  security_policies {
    firewall {
      cdn_frontdoor_firewall_policy_id = azurerm_cdn_frontdoor_firewall_policy.this.id

      association {
        patterns_to_match = ["/*"]
        domain {
          cdn_frontdoor_domain_id = azurerm_cdn_frontdoor_endpoint.this.id
        }
      }
    }
  }
}

resource "azurerm_monitor_diagnostic_setting" "front_door" {
  name                       = "access-and-waf"
  target_resource_id         = azurerm_cdn_frontdoor_profile.this.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "allLogs"
  }
}
