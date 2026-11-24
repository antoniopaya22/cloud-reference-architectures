# ---------------------------------------------------------------------------
# plan: read everything in scope, read state
# ---------------------------------------------------------------------------

resource "azurerm_role_assignment" "plan" {
  for_each = toset(var.plan_roles)

  scope                = local.plan_scope
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.plan.principal_id
  principal_type       = "ServicePrincipal"
}

# Read-only on state. The azurerm backend locks by taking a lease on the state blob, and a lease is
# a blob write (Microsoft.Storage/.../blobs/write), which Storage Blob Data Reader does not have and
# no condition can single out. So plan runs with -lock=false: it may read a state that an apply is
# changing at that moment, which only makes that one plan stale; apply always locks.
resource "azurerm_role_assignment" "plan_state" {
  scope                = azurerm_storage_container.state.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.plan.principal_id
  principal_type       = "ServicePrincipal"
}

# ---------------------------------------------------------------------------
# apply: deploy in apply_scope, read and write state
# ---------------------------------------------------------------------------

resource "azurerm_role_assignment" "apply" {
  for_each = toset(var.apply_roles)

  scope                = var.apply_scope
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.apply.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "apply_state" {
  scope                = azurerm_storage_container.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.apply.principal_id
  principal_type       = "ServicePrincipal"
}

# Contributor cannot write role assignments, but application stacks grant their own managed
# identities data roles (Key Vault Secrets User, Storage Blob Data Reader …). Constrained delegation:
# Role Based Access Control Administrator with a condition that only allows the listed roles, only
# for service principals (managed identities), and never for the two CI identities themselves.
data "azurerm_role_definition" "assignable" {
  for_each = toset(var.apply_assignable_roles)
  name     = each.value
}

locals {
  assignable_role_ids = join(", ", [for r in data.azurerm_role_definition.assignable : r.role_definition_id])
  ci_principal_ids    = join(", ", [azurerm_user_assigned_identity.plan.principal_id, azurerm_user_assigned_identity.apply.principal_id])

  apply_rbac_condition = <<-EOT
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
     )
     OR
     (
      @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_role_ids}}
      AND
      @Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}
      AND
      @Request[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {${local.ci_principal_ids}}
     )
    )
    AND
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
     )
     OR
     (
      @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_role_ids}}
      AND
      @Resource[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}
      AND
      @Resource[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {${local.ci_principal_ids}}
     )
    )
  EOT
}

resource "azurerm_role_assignment" "apply_rbac" {
  count = length(var.apply_assignable_roles) > 0 ? 1 : 0

  scope                = var.apply_scope
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = azurerm_user_assigned_identity.apply.principal_id
  principal_type       = "ServicePrincipal"
  condition            = local.apply_rbac_condition
  condition_version    = "2.0"
  description          = "Constrained: only ${join(", ", var.apply_assignable_roles)} to service principals other than the CI identities"
}
