# Azure Policy with built-in definitions only, so there is nothing to version but the assignments.
# Built-in definition IDs are fixed GUIDs; the display name is next to each one.

locals {
  builtin = "/providers/Microsoft.Authorization/policyDefinitions"

  # Defender for Cloud plans: DeployIfNotExists on Microsoft.Security/pricings of every subscription.
  # Each definition needs Security Admin to remediate.
  defender_definitions = {
    arm        = "b7021b2b-08fd-4dc0-9de7-3c6ece09faf9" # Configure Azure Defender for Resource Manager to be enabled
    keyvaults  = "1f725891-01c0-420a-9059-4fa46cb770b7" # Configure Microsoft Defender for Key Vault plan (public built-in policy ID) gitleaks:allow
    storage    = "17bc14a7-92e1-4551-8b8c-80f36953e166" # Configure basic Microsoft Defender for Storage to be enabled (Activity Monitoring only)
    servers    = "8e86a5b6-b9bd-49d1-8e21-4bb8a0862222" # Configure Azure Defender for servers to be enabled
    sql        = "b99b73e7-074b-4089-9395-b7236f094491" # Configure Azure Defender for Azure SQL database to be enabled
    containers = "c9ddb292-b203-4738-aead-18e2716e858f" # Configure Microsoft Defender for Containers to be enabled
  }

  policy_assignments = merge(
    {
      allowed-locations = {
        scope       = "root"
        definition  = "e56962a6-4747-49cd-b67b-bf8b01975c4c" # Allowed locations
        description = "Resources can only be created in the allowed locations."
        parameters  = { listOfAllowedLocations = { value = var.allowed_locations } }
        roles       = []
      }
      allowed-rg-locations = {
        scope       = "root"
        definition  = "e765b5de-1225-4ba3-bd56-1ac6695af988" # Allowed locations for resource groups
        description = "Resource groups can only be created in the allowed locations."
        parameters  = { listOfAllowedLocations = { value = var.allowed_locations } }
        roles       = []
      }
      deny-public-ip = {
        scope       = "corp"
        definition  = "6c112d4e-5bc7-47ae-a041-ea2d9dccd749" # Not allowed resource types
        description = "Corp workloads are reached through the hub network only: no public IP addresses."
        parameters  = { listOfResourceTypesNotAllowed = { value = ["Microsoft.Network/publicIPAddresses"] } }
        roles       = []
      }
      deny-nic-public-ip = {
        scope       = "corp"
        definition  = "83a86a26-fd1f-447c-b59d-e51f44264114" # Network interfaces should not have public IPs
        description = "Corp network interfaces cannot reference a public IP."
        parameters  = {}
        roles       = []
      }
      activity-log-to-law = {
        scope       = "root"
        definition  = "2465583e-4e78-4c15-b6be-a36cbc7c8b0f" # Configure Azure Activity logs to stream to specified Log Analytics workspace
        description = "Every subscription sends its activity log to the central workspace."
        parameters  = { logAnalytics = { value = azurerm_log_analytics_workspace.central.id } }
        roles       = ["Monitoring Contributor", "Log Analytics Contributor"]
      }
    },
    {
      for k in var.required_tags : "require-tag-${k}" => {
        scope       = "root"
        definition  = "96670d01-0a4d-4649-9c89-2d3abc0a5025" # Require a tag on resource groups
        description = "Resource groups must carry the ${k} tag."
        parameters  = { tagName = { value = k } }
        roles       = []
      }
    },
    {
      for p in var.defender_plans : "defender-${p}" => {
        scope       = "root"
        definition  = local.defender_definitions[p]
        description = "Microsoft Defender for Cloud plan '${p}' is enabled on every subscription."
        parameters  = {}
        roles       = ["Security Admin"]
      }
    },
  )

  remediating = { for k, a in local.policy_assignments : k => a if length(a.roles) > 0 }

  remediation_roles = merge([
    for k, a in local.remediating : { for r in a.roles : "${k}/${r}" => { assignment = k, role = r, scope = a.scope } }
  ]...)
}

resource "azurerm_management_group_policy_assignment" "this" {
  for_each = local.policy_assignments

  name                 = each.key # at most 24 characters at management group scope
  display_name         = each.value.description
  management_group_id  = local.management_group_ids[each.value.scope]
  policy_definition_id = "${local.builtin}/${each.value.definition}"
  parameters           = length(each.value.parameters) > 0 ? jsonencode(each.value.parameters) : null
  location             = length(each.value.roles) > 0 ? var.location : null

  # DeployIfNotExists needs an identity that can create what is missing.
  dynamic "identity" {
    for_each = length(each.value.roles) > 0 ? [1] : []
    content {
      type = "SystemAssigned"
    }
  }

  non_compliance_message {
    content = each.value.description
  }
}

# The roles each DeployIfNotExists definition declares, granted to its assignment's identity at the
# assignment's scope. Without them remediation fails silently.
resource "azurerm_role_assignment" "policy_remediation" {
  for_each = local.remediation_roles

  scope                = local.management_group_ids[each.value.scope]
  role_definition_name = each.value.role
  principal_id         = azurerm_management_group_policy_assignment.this[each.value.assignment].identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

# DeployIfNotExists only acts on resources created or updated after the assignment; a remediation task
# brings the subscriptions that already exist into line once.
resource "azurerm_management_group_policy_remediation" "this" {
  for_each = local.remediating

  name                 = "${each.key}-initial"
  management_group_id  = local.management_group_ids[each.value.scope]
  policy_assignment_id = azurerm_management_group_policy_assignment.this[each.key].id

  depends_on = [azurerm_role_assignment.policy_remediation]
}
