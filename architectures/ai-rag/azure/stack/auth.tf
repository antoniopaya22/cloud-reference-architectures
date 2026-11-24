# Who may ask: users sign in with Entra ID and call the orchestrator with an access token for this
# application. The token carries the user's security groups ("groups" claim), which the orchestrator turns
# into the permission filter. Only users and groups assigned to the application can get a token.
# Creating it needs Microsoft Graph Application.ReadWrite.OwnedBy for the deploying identity.
locals {
  ask_scope_id = uuidv5("url", "https://example.com/${local.name}/ai-rag/ask")
}

resource "azuread_application" "rag" {
  display_name            = "${local.name}-ai-rag"
  sign_in_audience        = "AzureADMyOrg"
  owners                  = [data.azurerm_client_config.current.object_id]
  group_membership_claims = ["SecurityGroup"] # group object IDs in the token, matched against allowed_groups

  api {
    requested_access_token_version = 2

    oauth2_permission_scope {
      id                         = local.ask_scope_id
      value                      = "ask"
      type                       = "User"
      enabled                    = true
      admin_consent_display_name = "Ask the document assistant"
      admin_consent_description  = "Ask questions answered from the documents the signed-in user may read."
      user_consent_display_name  = "Ask the document assistant"
      user_consent_description   = "Ask questions answered from the documents you may read."
    }
  }
}

resource "azuread_application_identifier_uri" "rag" {
  application_id = azuread_application.rag.id
  identifier_uri = "api://${azuread_application.rag.client_id}"
}

resource "azuread_service_principal" "rag" {
  client_id                    = azuread_application.rag.client_id
  owners                       = [data.azurerm_client_config.current.object_id]
  app_role_assignment_required = true # assign users or groups to the enterprise application
}

resource "azuread_application_pre_authorized" "clients" {
  for_each = toset(var.preauthorized_client_ids)

  application_id       = azuread_application.rag.id
  authorized_client_id = each.value
  permission_ids       = [local.ask_scope_id]
}
