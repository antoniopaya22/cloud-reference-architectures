# One VNet, three subnets: the Container Apps environment, the PostgreSQL server (delegated) and
# private endpoints (Key Vault, Managed Redis). Nothing here has a public IP.
resource "azurerm_virtual_network" "this" {
  name                = "${local.name}-vnet"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = [var.vnet_cidr]
  tags                = var.tags
}

locals {
  # The API reaches the internet (image pulls, external APIs) through the platform's outbound IPs;
  # private endpoints never initiate traffic, so their subnet gets no default outbound access.
  subnets = {
    apps              = { cidr = cidrsubnet(var.vnet_cidr, 7, 0), delegation = "Microsoft.App/environments", outbound = true }                # /23
    postgres          = { cidr = cidrsubnet(var.vnet_cidr, 8, 2), delegation = "Microsoft.DBforPostgreSQL/flexibleServers", outbound = true } # /24
    private-endpoints = { cidr = cidrsubnet(var.vnet_cidr, 8, 3), delegation = null, outbound = false }                                       # /24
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

# Private DNS: the server's own zone (private access) and the privatelink zones of the private endpoints.
locals {
  private_dns_zones = {
    postgres = "${local.name}-pg.private.postgres.database.azure.com"
    keyvault = "privatelink.vaultcore.azure.net"
    redis    = "privatelink.redis.azure.net"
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
