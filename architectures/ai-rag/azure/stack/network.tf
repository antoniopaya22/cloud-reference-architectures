# One VNet, two subnets: the Container Apps environment (orchestrator and ingestion job) and the private
# endpoints of every data service (Foundry, AI Search, documents storage). None of them has a public IP.
resource "azurerm_virtual_network" "this" {
  name                = "${local.name}-vnet"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = [var.vnet_cidr]
  tags                = var.tags
}

locals {
  # The apps reach Entra ID, Application Insights and image registries through the platform's outbound IPs;
  # private endpoints never initiate traffic, so their subnet gets no default outbound access.
  subnets = {
    apps              = { cidr = cidrsubnet(var.vnet_cidr, 7, 0), delegation = "Microsoft.App/environments", outbound = true } # /23
    private-endpoints = { cidr = cidrsubnet(var.vnet_cidr, 8, 2), delegation = null, outbound = false }                        # /24
  }
}

resource "azurerm_subnet" "this" {
  for_each = local.subnets

  name                 = each.key
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [each.value.cidr]

  default_outbound_access_enabled = each.value.outbound

  dynamic "delegation" {
    for_each = each.value.delegation == null ? [] : [each.value.delegation]
    content {
      name = "delegation"
      service_delegation {
        name = delegation.value
      }
    }
  }
}

# Default NSG rules already deny inbound from the internet and allow traffic inside the VNet;
# one NSG per subnet gives a place to add rules and flow logs later.
resource "azurerm_network_security_group" "this" {
  for_each = local.subnets

  name                = "${local.name}-${each.key}-nsg"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_subnet_network_security_group_association" "this" {
  for_each = local.subnets

  subnet_id                 = azurerm_subnet.this[each.key].id
  network_security_group_id = azurerm_network_security_group.this[each.key].id
}

# --- private endpoints -------------------------------------------------------
# A Foundry (AIServices) account answers on three host names, so its endpoint registers in three zones.

locals {
  private_dns_zones = {
    cognitiveservices = "privatelink.cognitiveservices.azure.com"
    openai            = "privatelink.openai.azure.com"
    aiservices        = "privatelink.services.ai.azure.com"
    search            = "privatelink.search.windows.net"
    blob              = "privatelink.blob.core.windows.net"
    queue             = "privatelink.queue.core.windows.net"
  }

  private_endpoints = {
    ai = {
      resource_id = azurerm_cognitive_account.this.id
      subresource = "account"
      zones       = ["cognitiveservices", "openai", "aiservices"]
    }
    search = {
      resource_id = azurerm_search_service.this.id
      subresource = "searchService"
      zones       = ["search"]
    }
    blob = {
      resource_id = azurerm_storage_account.docs.id
      subresource = "blob"
      zones       = ["blob"]
    }
    queue = {
      resource_id = azurerm_storage_account.docs.id
      subresource = "queue"
      zones       = ["queue"]
    }
  }
}

resource "azurerm_private_dns_zone" "this" {
  for_each = local.private_dns_zones

  name                = each.value
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each = local.private_dns_zones

  name                 = "${local.name}-${each.key}"
  private_dns_zone_id  = azurerm_private_dns_zone.this[each.key].id
  virtual_network_id   = azurerm_virtual_network.this.id
  registration_enabled = false
  tags                 = var.tags
}

resource "azurerm_private_endpoint" "this" {
  for_each = local.private_endpoints

  name                = "${local.name}-${each.key}-pe"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.this["private-endpoints"].id
  tags                = var.tags

  private_service_connection {
    name                           = each.key
    private_connection_resource_id = each.value.resource_id
    subresource_names              = [each.value.subresource]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = each.key
    private_dns_zone_ids = [for z in each.value.zones : azurerm_private_dns_zone.this[z].id]
  }
}

# --- internal environment DNS ------------------------------------------------
# With an internal load balancer the environment's domain only resolves through this zone. Link it to the
# networks your users come from (hub, VPN, ExpressRoute) to reach the orchestrator.

resource "azurerm_private_dns_zone" "apps" {
  count = var.public_ingress ? 0 : 1

  name                = azurerm_container_app_environment.this.default_domain
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "apps" {
  count = var.public_ingress ? 0 : 1

  name                 = "${local.name}-apps"
  private_dns_zone_id  = azurerm_private_dns_zone.apps[0].id
  virtual_network_id   = azurerm_virtual_network.this.id
  registration_enabled = false
  tags                 = var.tags
}

resource "azurerm_private_dns_a_record" "apps" {
  count = var.public_ingress ? 0 : 1

  name                = "*"
  private_dns_zone_id = azurerm_private_dns_zone.apps[0].id
  ttl                 = 300
  records             = [azurerm_container_app_environment.this.static_ip_address]
  tags                = var.tags
}
