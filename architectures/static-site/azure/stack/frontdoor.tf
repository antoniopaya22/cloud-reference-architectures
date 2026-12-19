# Front Door Premium is the only public entry point. Premium (not Standard) because it is the tier with
# Private Link origins: the storage account behind it accepts no traffic from the internet, and the
# storage firewall cannot admit Front Door by service tag. It also brings the managed WAF rule sets.
#
#   /assets/*  → $web/assets/…                 cached a year, immutable
#   /api/*     → Function App "form"           never cached
#   /dir       → 301 /dir/
#   everything → $web/releases/<live_release>/… (index.html from the static website)
resource "azurerm_cdn_frontdoor_profile" "this" {
  name                     = "${local.name}-afd"
  resource_group_name      = azurerm_resource_group.this.name
  sku_name                 = "Premium_AzureFrontDoor"
  response_timeout_seconds = 30
  tags                     = var.tags
}

resource "azurerm_cdn_frontdoor_endpoint" "this" {
  name                     = local.name # Front Door appends its own hash to the host name
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
  tags                     = var.tags
}

# --- custom domain (optional) -----------------------------------------------------------------------

# Front Door issues and renews the certificate. With dns_zone_id it validates the domain in that Azure
# DNS zone; otherwise publish the TXT record _dnsauth.<domain> = validation token (output) yourself.
resource "azurerm_cdn_frontdoor_custom_domain" "this" {
  count = var.custom_domain == "" ? 0 : 1

  name                     = replace(var.custom_domain, ".", "-")
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
  host_name                = var.custom_domain
  dns_zone_id              = var.dns_zone_id

  tls {
    certificate_type = "ManagedCertificate"
    minimum_version  = "TLS12"
  }
}

resource "azurerm_cdn_frontdoor_custom_domain_association" "this" {
  count = var.custom_domain == "" ? 0 : 1

  cdn_frontdoor_custom_domain_id = azurerm_cdn_frontdoor_custom_domain.this[0].id
  cdn_frontdoor_route_ids        = [azurerm_cdn_frontdoor_route.pages.id, azurerm_cdn_frontdoor_route.form.id]
}

# --- origins ----------------------------------------------------------------------------------------

# One origin per group: health probes would only add requests (Front Door ignores them for a single origin).
resource "azurerm_cdn_frontdoor_origin_group" "site" {
  name                     = "site"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id

  load_balancing {}
}

resource "azurerm_cdn_frontdoor_origin" "site" {
  name                           = "static-website"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.site.id
  host_name                      = azurerm_storage_account.site.primary_web_host
  origin_host_header             = azurerm_storage_account.site.primary_web_host
  certificate_name_check_enabled = true

  # Creates a private endpoint connection on the storage account that must be approved once (README).
  private_link {
    target_type            = "web"
    private_link_target_id = azurerm_storage_account.site.id
    location               = azurerm_resource_group.this.location
    request_message        = "Front Door ${local.name}"
  }
}

resource "azurerm_cdn_frontdoor_origin_group" "form" {
  name                     = "form"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id

  load_balancing {}
}

# The function app is reached on its public host name, but its access restrictions admit only the
# AzureFrontDoor.Backend service tag carrying this profile's X-Azure-FDID (form.tf). See README for why
# this origin does not use Private Link.
resource "azurerm_cdn_frontdoor_origin" "form" {
  name                           = "function-app"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.form.id
  host_name                      = azurerm_function_app_flex_consumption.form.default_hostname
  origin_host_header             = azurerm_function_app_flex_consumption.form.default_hostname
  certificate_name_check_enabled = true
}

# --- routes -----------------------------------------------------------------------------------------

resource "azurerm_cdn_frontdoor_route" "pages" {
  name                            = "pages"
  cdn_frontdoor_endpoint_id       = azurerm_cdn_frontdoor_endpoint.this.id
  cdn_frontdoor_custom_domain_ids = azurerm_cdn_frontdoor_custom_domain.this[*].id
  cdn_frontdoor_origin_group_id   = azurerm_cdn_frontdoor_origin_group.site.id
  cdn_frontdoor_origin_ids        = [azurerm_cdn_frontdoor_origin.site.id]
  cdn_frontdoor_rule_set_ids      = [azurerm_cdn_frontdoor_rule_set.security.id, azurerm_cdn_frontdoor_rule_set.site.id]
  patterns_to_match               = ["/*"]
  supported_protocols             = ["Http", "Https"]
  https_redirect_enabled          = true
  forwarding_protocol             = "HttpsOnly"
  link_to_default_domain          = true

  # Durations come from the rule set (assets a year, pages html_cache_duration).
  cache {
    query_string_caching_behavior = "IgnoreQueryString"
    compression_enabled           = true
    content_types_to_compress     = ["text/html", "text/css", "text/plain", "text/xml", "application/javascript", "application/json", "application/xml", "image/svg+xml"]
  }
}

resource "azurerm_cdn_frontdoor_route" "form" {
  name                            = "form"
  cdn_frontdoor_endpoint_id       = azurerm_cdn_frontdoor_endpoint.this.id
  cdn_frontdoor_custom_domain_ids = azurerm_cdn_frontdoor_custom_domain.this[*].id
  cdn_frontdoor_origin_group_id   = azurerm_cdn_frontdoor_origin_group.form.id
  cdn_frontdoor_origin_ids        = [azurerm_cdn_frontdoor_origin.form.id]
  cdn_frontdoor_rule_set_ids      = [azurerm_cdn_frontdoor_rule_set.security.id]
  patterns_to_match               = ["/api/*"]
  supported_protocols             = ["Https"]
  https_redirect_enabled          = false
  forwarding_protocol             = "HttpsOnly"
  link_to_default_domain          = true
  # no cache block: form responses are never cached at the edge
}

# --- rules engine (edge logic) ----------------------------------------------------------------------

resource "azurerm_cdn_frontdoor_rule_set" "security" {
  name                     = "security"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
}

resource "azurerm_cdn_frontdoor_rule" "security_headers" {
  name                      = "SecurityHeaders"
  cdn_frontdoor_rule_set_id = azurerm_cdn_frontdoor_rule_set.security.id
  order                     = 1
  behaviour_on_match        = "Continue"

  actions {
    modify_response_header {
      header_name  = "Strict-Transport-Security"
      operator     = "Overwrite"
      header_value = "max-age=63072000; includeSubDomains; preload"
    }
    modify_response_header {
      header_name  = "Content-Security-Policy"
      operator     = "Overwrite"
      header_value = var.content_security_policy
    }
    modify_response_header {
      header_name  = "X-Content-Type-Options"
      operator     = "Overwrite"
      header_value = "nosniff"
    }
    modify_response_header {
      header_name  = "X-Frame-Options"
      operator     = "Overwrite"
      header_value = "DENY"
    }
    modify_response_header {
      header_name  = "Referrer-Policy"
      operator     = "Overwrite"
      header_value = "strict-origin-when-cross-origin"
    }
  }
}

resource "azurerm_cdn_frontdoor_rule_set" "site" {
  name                     = "site"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
}

# Hashed assets never change under the same name: a year at the edge and in the browser, outside the releases.
resource "azurerm_cdn_frontdoor_rule" "assets" {
  name                      = "HashedAssets"
  cdn_frontdoor_rule_set_id = azurerm_cdn_frontdoor_rule_set.site.id
  order                     = 1
  behaviour_on_match        = "Stop"

  conditions {
    request_path {
      operator = "BeginsWith"
      values   = [local.assets_prefix]
    }
  }

  actions {
    route_configuration_override {
      caching {
        behaviour              = "OverrideAlways"
        duration               = "365.00:00:00"
        compression_enabled    = true
        query_string_behaviour = "IgnoreQueryString"
      }
    }
    modify_response_header {
      header_name  = "Cache-Control"
      operator     = "Overwrite"
      header_value = "public, max-age=31536000, immutable"
    }
  }
}

# /blog → /blog/ like a web server, so relative links resolve and the static website finds blog/index.html.
# {url_path:1} is the request path without its leading slash (Front Door server variable with an offset).
resource "azurerm_cdn_frontdoor_rule" "directory_redirect" {
  name                      = "DirectoryRedirect"
  cdn_frontdoor_rule_set_id = azurerm_cdn_frontdoor_rule_set.site.id
  order                     = 2
  behaviour_on_match        = "Stop"

  conditions {
    request_path {
      operator = "RegEx"
      values   = ["[^/]$"]
    }
    request_file_extension {
      operator = "LessThan"
      values   = ["1"]
    }
  }

  actions {
    url_redirect {
      redirect_type     = "Moved"
      redirect_protocol = "Https"
      destination_path  = "/{url_path:1}/"
    }
  }
}

# Everything else is served from the live release. Changing live_release is the deploy; setting it back
# is the rollback. Pages stay at the edge for html_cache_duration; browsers always revalidate.
resource "azurerm_cdn_frontdoor_rule" "live_release" {
  name                      = "LiveRelease"
  cdn_frontdoor_rule_set_id = azurerm_cdn_frontdoor_rule_set.site.id
  order                     = 3
  behaviour_on_match        = "Continue"

  actions {
    url_rewrite {
      source_pattern                  = "/"
      destination_path                = "/releases/${var.live_release}/"
      preserve_unmatched_path_enabled = true
    }
    route_configuration_override {
      caching {
        behaviour              = "OverrideAlways"
        duration               = var.html_cache_duration
        compression_enabled    = true
        query_string_behaviour = "IgnoreQueryString"
      }
    }
    modify_response_header {
      header_name  = "Cache-Control"
      operator     = "Overwrite"
      header_value = "no-cache"
    }
  }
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

  # Per client IP: requests per minute to the form before Front Door blocks.
  custom_rule {
    name                           = "RateLimitForm"
    type                           = "RateLimitRule"
    priority                       = 100
    action                         = "Block"
    rate_limit_duration_in_minutes = 1
    rate_limit_threshold           = var.form_rate_limit_per_minute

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
        dynamic "domain" {
          for_each = azurerm_cdn_frontdoor_custom_domain.this
          content {
            cdn_frontdoor_domain_id = domain.value.id
          }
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
