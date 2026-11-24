locals {
  name = "${var.project}-${var.environment}"
}

# The provider is authenticated in the management subscription: the central workspace lands there.
# Management groups, policy, role assignments and budgets are addressed by full scope and need no
# provider per subscription.
data "azurerm_client_config" "current" {}

check "workspace_lives_in_the_management_subscription" {
  assert {
    condition = contains(
      [for k, id in local.subscription_ids : id if var.subscriptions[k].management_group == "management"],
      data.azurerm_client_config.current.subscription_id,
    )
    error_message = "the provider's subscription should be one of the subscriptions placed in the management group."
  }
}
