locals {
  operations = {
    list-items  = { method = "GET", url = "/items", name = "List items" }
    create-item = { method = "POST", url = "/items", name = "Create an item" }
    get-item    = { method = "GET", url = "/items/{id}", name = "Get an item" }
  }

  # rate-limit counts per subscription key, which is why the API requires one (Consumption tier has
  # no rate-limit-by-key). The hard ceiling behind it is the function's maximum instance count.
  api_policy = <<-XML
    <policies>
      <inbound>
        <base />
        %{~if length(var.cors_allowed_origins) > 0~}
        <cors allow-credentials="false">
          <allowed-origins>
            %{~for origin in var.cors_allowed_origins~}
            <origin>${origin}</origin>
            %{~endfor~}
          </allowed-origins>
          <allowed-methods preflight-result-max-age="3600">
            <method>GET</method>
            <method>POST</method>
          </allowed-methods>
          <allowed-headers>
            <header>content-type</header>
            <header>authorization</header>
          </allowed-headers>
        </cors>
        %{~endif~}
        <rate-limit calls="${var.rate_limit_calls}" renewal-period="${var.rate_limit_period_seconds}" />
        <set-backend-service backend-id="${azurerm_api_management_backend.function.name}" />
        <authentication-managed-identity resource="${azuread_application.api.client_id}" client-id="${azurerm_user_assigned_identity.gateway.client_id}" />
      </inbound>
      <backend>
        <forward-request timeout="15" />
      </backend>
      <outbound>
        <base />
      </outbound>
      <on-error>
        <base />
      </on-error>
    </policies>
  XML
}

resource "azurerm_api_management" "this" {
  name                = "${local.name}-apim-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  publisher_name      = var.publisher_name
  publisher_email     = var.publisher_email
  sku_name            = "Consumption_0"
  min_api_version     = "2021-08-01"
  tags                = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.gateway.id]
  }

  security {
    frontend_tls10_enabled = false
    frontend_tls11_enabled = false
    backend_tls10_enabled  = false
    backend_tls11_enabled  = false
  }

  # checkov:skip=CKV_AZURE_107:Consumption tier cannot join a VNet; it is the public entry point by design.
  # checkov:skip=CKV_AZURE_174:Same as above: the gateway is the only public component.
}

resource "azurerm_api_management_backend" "function" {
  name                = "functions"
  resource_group_name = azurerm_resource_group.this.name
  api_management_name = azurerm_api_management.this.name
  protocol            = "http"
  url                 = "https://${azurerm_function_app_flex_consumption.api.default_hostname}"
  resource_id         = "https://management.azure.com${azurerm_function_app_flex_consumption.api.id}"

  tls {
    validate_certificate_chain = true
    validate_certificate_name  = true
  }
}

resource "azurerm_api_management_api" "items" {
  name                  = "items"
  resource_group_name   = azurerm_resource_group.this.name
  api_management_name   = azurerm_api_management.this.name
  revision              = "1"
  display_name          = "Items"
  path                  = "v1"
  protocols             = ["https"]
  subscription_required = true
}

resource "azurerm_api_management_api_operation" "items" {
  for_each = local.operations

  operation_id        = each.key
  api_name            = azurerm_api_management_api.items.name
  api_management_name = azurerm_api_management.this.name
  resource_group_name = azurerm_resource_group.this.name
  display_name        = each.value.name
  method              = each.value.method
  url_template        = each.value.url

  dynamic "template_parameter" {
    for_each = strcontains(each.value.url, "{id}") ? [1] : []
    content {
      name     = "id"
      type     = "string"
      required = true
    }
  }
}

resource "azurerm_api_management_api_policy" "items" {
  api_name            = azurerm_api_management_api.items.name
  api_management_name = azurerm_api_management.this.name
  resource_group_name = azurerm_resource_group.this.name
  xml_content         = local.api_policy
}

# Clients subscribe to this product; keys are created outside Terraform so they never reach the state.
resource "azurerm_api_management_product" "items" {
  product_id            = "items"
  api_management_name   = azurerm_api_management.this.name
  resource_group_name   = azurerm_resource_group.this.name
  display_name          = "Items API"
  description           = "Access to the items API. Each subscription is rate limited."
  subscription_required = true
  approval_required     = false
  published             = true
}

resource "azurerm_api_management_product_api" "items" {
  product_id          = azurerm_api_management_product.items.product_id
  api_name            = azurerm_api_management_api.items.name
  api_management_name = azurerm_api_management.this.name
  resource_group_name = azurerm_resource_group.this.name
}

# Request logs and traces to Application Insights with the gateway's identity (no instrumentation key auth).
resource "azurerm_api_management_logger" "appinsights" {
  name                = "appinsights"
  api_management_name = azurerm_api_management.this.name
  resource_group_name = azurerm_resource_group.this.name
  resource_id         = azurerm_application_insights.this.id

  application_insights {
    connection_string  = azurerm_application_insights.this.connection_string
    identity_client_id = azurerm_user_assigned_identity.gateway.client_id
  }

  depends_on = [azurerm_role_assignment.telemetry]
}

resource "azurerm_api_management_api_diagnostic" "items" {
  identifier                = "applicationinsights"
  api_name                  = azurerm_api_management_api.items.name
  api_management_name       = azurerm_api_management.this.name
  resource_group_name       = azurerm_resource_group.this.name
  api_management_logger_id  = azurerm_api_management_logger.appinsights.id
  sampling_percentage       = 100
  always_log_errors         = true
  log_client_ip             = true
  http_correlation_protocol = "W3C"
  verbosity                 = "information"
}
