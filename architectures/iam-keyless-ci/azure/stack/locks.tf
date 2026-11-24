# Azure has no deny assignment you can create directly (they come only from managed applications and
# deployment stacks), so the realistic controls are scope, locks and policy:
#   - scope: apply's roles live at apply_scope, ideally another subscription (see the check in main.tf);
#   - locks: Contributor has no Microsoft.Authorization/locks/* permission, so it cannot remove these;
#   - policy: shared keys stay disabled on the state account (state.tf).
#
# CanNotDelete on the group covers the state account, its container and both identities.
resource "azurerm_management_lock" "resource_group" {
  count = var.lock_bootstrap_resources ? 1 : 0

  name       = "${local.name}-no-delete"
  scope      = azurerm_resource_group.this.id
  lock_level = "CanNotDelete"
  notes      = "Terraform state and CI identities; remove only from the bootstrap stack (lock_bootstrap_resources = false)."

  depends_on = [
    azurerm_storage_container.state,
    azurerm_storage_container.bootstrap,
    azurerm_storage_management_policy.state,
    azurerm_federated_identity_credential.plan,
    azurerm_federated_identity_credential.apply,
  ]
}

# ReadOnly on the identities: no new federated credential (no other repository, branch or
# environment can be trusted) and no change to the existing ones. Token exchange is unaffected.
resource "azurerm_management_lock" "identity" {
  for_each = var.lock_bootstrap_resources ? {
    plan  = azurerm_user_assigned_identity.plan.id
    apply = azurerm_user_assigned_identity.apply.id
  } : {}

  name       = "${local.name}-${each.key}-read-only"
  scope      = each.value
  lock_level = "ReadOnly"
  notes      = "Federated credentials of the CI identities are managed by the bootstrap stack only."

  depends_on = [
    azurerm_federated_identity_credential.plan,
    azurerm_federated_identity_credential.apply,
  ]
}
