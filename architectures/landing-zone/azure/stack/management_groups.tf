# Management group hierarchy, after the Azure landing zone reference:
#
#   <parent: tenant root>
#   └── <project>
#       ├── platform ── management · connectivity · identity
#       ├── landingzones ── corp · online
#       ├── sandbox
#       └── decommissioned

locals {
  parent_management_group_id = coalesce(
    var.parent_management_group_id,
    "/providers/Microsoft.Management/managementGroups/${data.azurerm_client_config.current.tenant_id}",
  )

  level1 = {
    platform       = "Platform"
    landingzones   = "Landing zones"
    sandbox        = "Sandbox"
    decommissioned = "Decommissioned"
  }
  level2 = {
    management   = { parent = "platform", display_name = "Management" }
    connectivity = { parent = "platform", display_name = "Connectivity" }
    identity     = { parent = "platform", display_name = "Identity" }
    corp         = { parent = "landingzones", display_name = "Corp" }
    online       = { parent = "landingzones", display_name = "Online" }
  }

  management_group_ids = merge(
    { root = azurerm_management_group.root.id },
    { for k, mg in azurerm_management_group.level1 : k => mg.id },
    { for k, mg in azurerm_management_group.level2 : k => mg.id },
  )
}

resource "azurerm_management_group" "root" {
  name                       = var.project
  display_name               = var.project
  parent_management_group_id = local.parent_management_group_id
}

resource "azurerm_management_group" "level1" {
  for_each = local.level1

  name                       = "${var.project}-${each.key}"
  display_name               = each.value
  parent_management_group_id = azurerm_management_group.root.id

  lifecycle {
    ignore_changes = [subscription_ids] # owned by the association resources below
  }
}

resource "azurerm_management_group" "level2" {
  for_each = local.level2

  name                       = "${var.project}-${each.key}"
  display_name               = each.value.display_name
  parent_management_group_id = azurerm_management_group.level1[each.value.parent].id

  lifecycle {
    ignore_changes = [subscription_ids]
  }
}

# Subscriptions without an ID are created through an alias on the billing scope. Destroying the alias
# does not cancel the subscription when the root sets features.subscription.prevent_cancellation_on_destroy.
resource "azurerm_subscription" "created" {
  for_each = { for k, s in var.subscriptions : k => s if s.subscription_id == null }

  alias             = "${var.project}-${each.key}"
  subscription_name = "${var.project}-${each.key}"
  billing_scope_id  = var.billing_scope_id
  workload          = each.value.workload
  tags              = var.tags
}

locals {
  subscription_ids = merge(
    { for k, s in var.subscriptions : k => s.subscription_id if s.subscription_id != null },
    { for k, s in azurerm_subscription.created : k => s.subscription_id },
  )
}

resource "azurerm_management_group_subscription_association" "this" {
  for_each = var.subscriptions

  management_group_id = local.management_group_ids[each.value.management_group]
  subscription_id     = "/subscriptions/${local.subscription_ids[each.key]}"
}
