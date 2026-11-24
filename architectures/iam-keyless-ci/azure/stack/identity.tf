# Two user-assigned managed identities with GitHub federated credentials.
#
# Why managed identities and not Entra app registrations: they are ordinary Azure resources (created
# with Contributor-level rights on a resource group, no Entra directory role needed), cannot hold a
# client secret or certificate, and are deleted with the resource group. App registrations would add
# the azuread provider, Application Administrator rights and an object that can grow secrets.
#
# A federated credential matches the token's `sub` exactly. Azure cannot also check
# job_workflow_ref or ref here, so the remaining controls live in GitHub: only the protected
# environment issues the apply subject, and that environment only deploys from main (see README).
resource "azurerm_user_assigned_identity" "plan" {
  name                = "${local.name}-plan"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_federated_identity_credential" "plan" {
  name                      = "github-pull-request"
  user_assigned_identity_id = azurerm_user_assigned_identity.plan.id
  issuer                    = local.github_issuer
  audience                  = ["api://AzureADTokenExchange"]
  subject                   = local.plan_subject
}

resource "azurerm_user_assigned_identity" "apply" {
  name                = "${local.name}-apply"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_federated_identity_credential" "apply" {
  name                      = "github-environment-${var.github_environment}"
  user_assigned_identity_id = azurerm_user_assigned_identity.apply.id
  issuer                    = local.github_issuer
  audience                  = ["api://AzureADTokenExchange"]
  subject                   = local.apply_subject
}
