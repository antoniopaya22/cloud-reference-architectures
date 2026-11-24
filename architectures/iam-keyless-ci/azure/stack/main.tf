data "azurerm_client_config" "current" {}

locals {
  name = "${var.project}-ci"

  subscription_scope = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"
  plan_scope         = var.plan_scope != "" ? var.plan_scope : local.subscription_scope
  bootstrap_rg_id    = "${local.subscription_scope}/resourceGroups/${local.name}" # known at plan time, for the check below

  # Storage account names are global DNS names: a short suffix derived from the subscription keeps the
  # name unique and stable across plans (the same idea as ARM's uniqueString()).
  suffix        = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 6)
  state_account = var.state_storage_account_name != "" ? var.state_storage_account_name : "${substr(replace(var.project, "-", ""), 0, 11)}tfstate${local.suffix}"

  # GitHub OIDC subjects. A managed identity's federated credential matches `sub` exactly, so these
  # strings are the whole trust: repository (immutable IDs) + pull_request, or + the protected environment.
  github_issuer  = "https://token.actions.githubusercontent.com"
  subject_prefix = var.github_immutable_subject ? "repo:${var.github_owner}@${var.github_owner_id}/${var.github_repository}@${var.github_repository_id}" : "repo:${var.github_owner}/${var.github_repository}"
  plan_subject   = "${local.subject_prefix}:pull_request"
  apply_subject  = "${local.subject_prefix}:environment:${var.github_environment}"
}

# Everything this stack creates lives here, apart from the role assignments at plan/apply scope.
resource "azurerm_resource_group" "this" {
  name     = local.name
  location = var.location
  tags     = var.tags
}

# Contributor at a scope that contains this group could change the state account and the identities;
# only the locks below would stop it. Prefer an apply_scope in another subscription or resource group.
check "apply_scope_excludes_bootstrap" {
  assert {
    condition     = !startswith("${lower(local.bootstrap_rg_id)}/", "${lower(var.apply_scope)}/")
    error_message = "apply_scope contains the bootstrap resource group: the apply identity can modify the state account and the CI identities except where locks stop it. Use another subscription or resource group."
  }
}
