# Runs offline: `terraform test` in stack/ needs no Azure tenant.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-00000000aaaa"
      subscription_id = "00000000-0000-0000-0000-000000000001"
    }
  }
  # Mocked IDs must still parse as the resource IDs the provider expects.
  mock_resource "azurerm_management_group" {
    defaults = { id = "/providers/Microsoft.Management/managementGroups/mock" }
  }
  mock_resource "azurerm_subscription" {
    defaults = { subscription_id = "00000000-0000-0000-0000-0000000000cc" }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/acme-org-management/providers/Microsoft.OperationalInsights/workspaces/acme-org-logs" }
  }
  mock_resource "azurerm_management_group_policy_assignment" {
    defaults = {
      id       = "/providers/Microsoft.Management/managementGroups/acme/providers/Microsoft.Authorization/policyAssignments/mock"
      identity = { principal_id = "00000000-0000-0000-0000-0000000000dd", tenant_id = "00000000-0000-0000-0000-00000000aaaa" }
    }
  }
}

override_resource {
  target = azurerm_management_group.root
  values = { id = "/providers/Microsoft.Management/managementGroups/acme" }
}

override_resource {
  target = azurerm_management_group.level1["landingzones"]
  values = { id = "/providers/Microsoft.Management/managementGroups/acme-landingzones" }
}

override_resource {
  target = azurerm_management_group.level2["corp"]
  values = { id = "/providers/Microsoft.Management/managementGroups/acme-corp" }
}

variables {
  project     = "acme"
  environment = "org"
  location    = "westeurope"
  tags        = { project = "acme", environment = "org", managed-by = "terraform", repository = "github.com/acme/landing-zone", case = "landing-zone" }
  subscriptions = {
    management = { subscription_id = "00000000-0000-0000-0000-000000000001", management_group = "management", monthly_budget = 200 }
    corp-prod  = { subscription_id = "00000000-0000-0000-0000-000000000002", management_group = "corp", monthly_budget = 1000 }
  }
  allowed_locations   = ["westeurope", "northeurope"]
  budget_alert_emails = ["cloud-costs@example.com"]
  group_role_assignments = {
    engineers = { principal_id = "aaaaaaaa-0000-0000-0000-000000000002", role = "Contributor", management_group = "landingzones" }
  }
}

run "hierarchy_and_placement" {
  command = apply

  assert {
    condition     = azurerm_management_group.root.parent_management_group_id == "/providers/Microsoft.Management/managementGroups/00000000-0000-0000-0000-00000000aaaa"
    error_message = "the landing zone must hang from the tenant root group by default"
  }
  assert {
    condition     = azurerm_management_group.level2["corp"].parent_management_group_id == azurerm_management_group.level1["landingzones"].id
    error_message = "corp must sit under landingzones"
  }
  assert {
    condition     = toset(keys(azurerm_management_group.level2)) == toset(["management", "connectivity", "identity", "corp", "online"])
    error_message = "platform and landing zone children are missing"
  }
  assert {
    condition     = azurerm_management_group_subscription_association.this["corp-prod"].management_group_id == azurerm_management_group.level2["corp"].id
    error_message = "a subscription must be placed in the management group named in its map entry"
  }
  assert {
    condition     = length(azurerm_subscription.created) == 0
    error_message = "existing subscriptions must not be re-created"
  }
}

run "subscriptions_can_be_created_with_a_billing_scope" {
  command = apply

  variables {
    subscriptions = {
      management = { subscription_id = "00000000-0000-0000-0000-000000000001", management_group = "management", monthly_budget = 200 }
      sandbox-1  = { management_group = "sandbox", monthly_budget = 50, workload = "DevTest" }
    }
    billing_scope_id = "/providers/Microsoft.Billing/billingAccounts/1234567/enrollmentAccounts/7654321"
  }

  assert {
    condition     = azurerm_subscription.created["sandbox-1"].alias == "acme-sandbox-1" && azurerm_subscription.created["sandbox-1"].workload == "DevTest"
    error_message = "subscriptions without an ID must be created through an alias"
  }
  assert {
    condition     = azurerm_management_group_subscription_association.this["sandbox-1"].subscription_id == "/subscriptions/00000000-0000-0000-0000-0000000000cc"
    error_message = "a created subscription must be placed in the hierarchy"
  }
}

run "guardrails_assigned_at_the_right_scope" {
  command = apply

  assert {
    condition     = azurerm_management_group_policy_assignment.this["deny-public-ip"].management_group_id == azurerm_management_group.level2["corp"].id
    error_message = "public IPs must be denied on landingzones/corp only"
  }
  assert {
    condition     = jsondecode(azurerm_management_group_policy_assignment.this["allowed-locations"].parameters).listOfAllowedLocations.value == ["westeurope", "northeurope"]
    error_message = "allowed locations must come from the variable"
  }
  assert {
    condition     = length([for k in keys(azurerm_management_group_policy_assignment.this) : k if startswith(k, "require-tag-")]) == 5
    error_message = "each repository tag key must be required on resource groups"
  }
  assert {
    condition     = alltrue([for k in keys(azurerm_management_group_policy_assignment.this) : length(k) <= 24])
    error_message = "management group assignment names are limited to 24 characters"
  }
}

run "deploy_if_not_exists_has_identity_roles_and_remediation" {
  command = apply

  assert {
    condition     = azurerm_management_group_policy_assignment.this["activity-log-to-law"].identity[0].type == "SystemAssigned"
    error_message = "the activity-log assignment needs a managed identity"
  }
  assert {
    condition     = jsondecode(azurerm_management_group_policy_assignment.this["activity-log-to-law"].parameters).logAnalytics.value == azurerm_log_analytics_workspace.central.id
    error_message = "activity logs must go to the central workspace"
  }
  assert {
    condition     = toset([for k, r in azurerm_role_assignment.policy_remediation : r.role_definition_name if startswith(k, "activity-log-to-law/")]) == toset(["Monitoring Contributor", "Log Analytics Contributor"])
    error_message = "the activity-log identity needs the roles its definition declares"
  }
  assert {
    condition     = toset(keys(azurerm_management_group_policy_remediation.this)) == toset(["activity-log-to-law", "defender-arm", "defender-keyvaults", "defender-storage"])
    error_message = "every DeployIfNotExists assignment needs a remediation for existing subscriptions"
  }
  assert {
    condition     = length(azurerm_management_group_policy_assignment.this["allowed-locations"].identity) == 0
    error_message = "deny-only assignments must not get an identity"
  }
}

run "workspace_budgets_and_access" {
  command = apply

  assert {
    condition     = !azurerm_log_analytics_workspace.central.local_authentication_enabled && azurerm_log_analytics_workspace.central.retention_in_days == 90
    error_message = "the workspace must be Entra-only with the configured retention"
  }
  assert {
    condition     = length(azurerm_consumption_budget_subscription.this) == 2 && endswith(one(azurerm_consumption_budget_subscription.this["corp-prod"].time_period).start_date, "-01T00:00:00Z")
    error_message = "every subscription needs a monthly budget starting on the first of a month"
  }
  assert {
    condition     = azurerm_role_assignment.groups["engineers"].principal_type == "Group" && azurerm_role_assignment.groups["engineers"].scope == azurerm_management_group.level1["landingzones"].id
    error_message = "group access must be granted on the management group"
  }
}

run "rejects_creation_without_billing_scope" {
  command = plan

  variables {
    subscriptions = {
      sandbox-1 = { management_group = "sandbox", monthly_budget = 50 }
    }
  }

  expect_failures = [var.billing_scope_id]
}

run "rejects_unknown_management_group_and_plan" {
  command = plan

  variables {
    subscriptions = {
      app = { subscription_id = "00000000-0000-0000-0000-000000000009", management_group = "workloads", monthly_budget = 50 }
    }
    defender_plans = ["everything"]
  }

  expect_failures = [var.subscriptions, var.defender_plans]
}
