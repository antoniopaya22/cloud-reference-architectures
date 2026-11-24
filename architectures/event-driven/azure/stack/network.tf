# One VNet, two subnets: the Container Apps environment (orders service, relay, migrations) and the
# PostgreSQL server (delegated, private access). The consumers do not join it: they only talk to
# Service Bus and their own storage, both over Entra ID.
resource "azurerm_virtual_network" "this" {
  name                = "${local.name}-vnet"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = [var.vnet_cidr]
  tags                = var.tags
}

locals {
  subnets = {
    apps     = { cidr = cidrsubnet(var.vnet_cidr, 8, 0), delegation = "Microsoft.App/environments" }                # /24 with a /16
    postgres = { cidr = cidrsubnet(var.vnet_cidr, 8, 1), delegation = "Microsoft.DBforPostgreSQL/flexibleServers" } # /24 with a /16
  }
}

resource "azurerm_subnet" "this" {
  for_each = local.subnets

  name                 = each.key
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [each.value.cidr]

  # The environment pulls images and reaches Service Bus through the platform's outbound IPs.
  default_outbound_access_enabled = true

  delegation {
    name = "delegation"
    service_delegation {
      name = each.value.delegation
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

# The server's own private zone: PostgreSQL resolves to its VNet address from the apps subnet.
resource "azurerm_private_dns_zone" "postgres" {
  name                = "${local.name}-pg.private.postgres.database.azure.com"
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  name                 = "${local.name}-postgres"
  private_dns_zone_id  = azurerm_private_dns_zone.postgres.id
  virtual_network_id   = azurerm_virtual_network.this.id
  registration_enabled = false
  tags                 = var.tags
}
