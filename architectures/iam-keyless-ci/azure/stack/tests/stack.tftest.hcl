# Runs offline: `terraform test` in stack/ needs no Azure subscription or Entra ID tenant.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000000"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-000000000000"
      client_id       = "00000000-0000-0000-0000-000000000000"
    }
  }
  mock_data "azurerm_role_definition" {
    defaults = { role_definition_id = "4633458b-17de-408a-b874-0445c86b69e6" }
  }
  mock_resource "azurerm_resource_group" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-ci" }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-ci/providers/Microsoft.ManagedIdentity/userAssignedIdentities/acme-ci-x"
      principal_id = "11111111-1111-1111-1111-111111111111"
    }
  }
  mock_resource "azurerm_storage_account" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-ci/providers/Microsoft.Storage/storageAccounts/acmetfstate000000" }
  }
}

override_resource {
  target = azurerm_storage_container.state
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-ci/providers/Microsoft.Storage/storageAccounts/acmetfstate000000/blobServices/default/containers/tfstate" }
}

override_resource {
  target = azurerm_storage_container.bootstrap
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-ci/providers/Microsoft.Storage/storageAccounts/acmetfstate000000/blobServices/default/containers/tfstate-bootstrap" }
}

variables {
  project              = "acme"
  github_owner         = "acme"
  github_repository    = "infra"
  github_owner_id      = "1000001"
  github_repository_id = "2000002"
  apply_scope          = "/subscriptions/99999999-9999-9999-9999-999999999999"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = azurerm_user_assigned_identity.plan.name == "acme-ci-plan" && azurerm_user_assigned_identity.apply.name == "acme-ci-apply"
    error_message = "CI identities must be <project>-ci-plan and <project>-ci-apply"
  }
  assert {
    condition     = can(regex("^acmetfstate[0-9a-f]{6}$", azurerm_storage_account.state.name)) && length(azurerm_storage_account.state.name) <= 24
    error_message = "state account must be <project>tfstate<suffix>, at most 24 characters"
  }
  assert {
    condition     = azurerm_storage_container.state.name == "tfstate"
    error_message = "application backends expect the container to be called tfstate"
  }
}

run "federated_credentials_match_pr_and_environment_only" {
  command = plan

  assert {
    condition     = azurerm_federated_identity_credential.plan.subject == "repo:acme@1000001/infra@2000002:pull_request"
    error_message = "plan identity must trust only pull_request tokens with the immutable subject"
  }
  assert {
    condition     = azurerm_federated_identity_credential.apply.subject == "repo:acme@1000001/infra@2000002:environment:production"
    error_message = "apply identity must trust only the production environment"
  }
  assert {
    condition     = azurerm_federated_identity_credential.apply.issuer == "https://token.actions.githubusercontent.com" && azurerm_federated_identity_credential.apply.audience == tolist(["api://AzureADTokenExchange"])
    error_message = "federated credentials must use GitHub's issuer and the Entra token-exchange audience"
  }
}

run "plan_reads_and_apply_writes_state" {
  command = plan

  assert {
    condition     = keys(azurerm_role_assignment.plan) == ["Reader"] && azurerm_role_assignment.plan["Reader"].scope == "/subscriptions/00000000-0000-0000-0000-000000000000"
    error_message = "plan identity must be Reader on the subscription by default"
  }
  assert {
    condition     = azurerm_role_assignment.plan_state.role_definition_name == "Storage Blob Data Reader"
    error_message = "plan identity must only read state"
  }
  assert {
    condition     = azurerm_role_assignment.apply_state.role_definition_name == "Storage Blob Data Contributor"
    error_message = "apply identity must read and write state"
  }
  assert {
    condition     = azurerm_role_assignment.apply["Contributor"].scope == "/subscriptions/99999999-9999-9999-9999-999999999999"
    error_message = "apply roles must be granted at apply_scope"
  }
  assert {
    condition     = length(azurerm_role_assignment.apply_rbac) == 0
    error_message = "apply must not manage role assignments unless roles are listed"
  }
}

run "state_account_is_entra_only_and_recoverable" {
  command = plan

  assert {
    condition     = !azurerm_storage_account.state.shared_access_key_enabled && azurerm_storage_account.state.min_tls_version == "TLS1_2"
    error_message = "state account must refuse shared keys and old TLS"
  }
  assert {
    condition     = azurerm_storage_account.state.blob_properties[0].versioning_enabled && azurerm_storage_account.state.blob_properties[0].delete_retention_policy[0].days == 30
    error_message = "state account must keep versions and soft-deleted blobs"
  }
  assert {
    condition     = !azurerm_storage_account.state.allow_nested_items_to_be_public
    error_message = "no anonymous blob access"
  }
  assert {
    condition     = jsondecode(azurerm_resource_group_policy_assignment.deny_shared_key.parameters).effect.value == "Deny"
    error_message = "shared key access must be denied by policy"
  }
}

run "bootstrap_is_locked_and_out_of_ci_reach" {
  command = apply

  assert {
    condition     = azurerm_role_assignment.apply_state.scope != azurerm_storage_container.bootstrap.id && azurerm_role_assignment.plan_state.scope != azurerm_storage_container.bootstrap.id
    error_message = "CI identities must have no role on the bootstrap state container"
  }
  assert {
    condition     = azurerm_management_lock.resource_group[0].lock_level == "CanNotDelete"
    error_message = "resource group must be locked against deletion"
  }
  assert {
    condition     = length(azurerm_management_lock.identity) == 2 && alltrue([for l in azurerm_management_lock.identity : l.lock_level == "ReadOnly"])
    error_message = "both CI identities must be read-only"
  }
}

run "constrained_role_assignment_delegation" {
  command = apply

  variables {
    apply_assignable_roles = ["Key Vault Secrets User"]
  }

  assert {
    condition     = azurerm_role_assignment.apply_rbac[0].role_definition_name == "Role Based Access Control Administrator"
    error_message = "delegation must use Role Based Access Control Administrator"
  }
  assert {
    condition     = strcontains(azurerm_role_assignment.apply_rbac[0].condition, "GuidEquals {4633458b-17de-408a-b874-0445c86b69e6}")
    error_message = "condition must allow only the listed roles"
  }
  assert {
    condition     = strcontains(azurerm_role_assignment.apply_rbac[0].condition, "GuidNotEquals {11111111-1111-1111-1111-111111111111, 11111111-1111-1111-1111-111111111111}")
    error_message = "condition must exclude the CI identities"
  }
}

run "warns_when_apply_scope_contains_bootstrap" {
  command = apply

  variables {
    apply_scope = "/subscriptions/00000000-0000-0000-0000-000000000000"
  }

  expect_failures = [check.apply_scope_excludes_bootstrap]
}

run "rejects_privileged_apply_roles" {
  command = plan

  variables {
    apply_roles = ["Owner"]
  }

  expect_failures = [var.apply_roles]
}
