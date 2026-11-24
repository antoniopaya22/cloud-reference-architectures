# People get access through Entra ID groups assigned on management groups, never on single resources,
# so moving a subscription between management groups moves its access with it.
resource "azurerm_role_assignment" "groups" {
  for_each = var.group_role_assignments

  scope                = local.management_group_ids[each.value.management_group]
  role_definition_name = each.value.role
  principal_id         = each.value.principal_id
  principal_type       = "Group"
}
