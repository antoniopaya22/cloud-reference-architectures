# Microsoft Foundry resource (Cognitive Services account of kind AIServices; "Azure AI Foundry" until
# late 2025). Entra ID only, no public endpoint, no outbound calls of its own.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # stateless model endpoint: deployments are recreated from code; prod has the resource group lock
resource "azurerm_cognitive_account" "this" {
  name                  = local.ai_name
  location              = azurerm_resource_group.this.location
  resource_group_name   = azurerm_resource_group.this.name
  kind                  = "AIServices"
  sku_name              = "S0"
  custom_subdomain_name = local.ai_name # required for Entra ID tokens and private endpoints
  tags                  = var.tags

  local_auth_enabled                 = false # no API keys: callers need an Entra ID token and a role
  public_network_access_enabled      = false # reached through the private endpoint only
  outbound_network_access_restricted = true
  fqdns                              = []

  network_acls {
    default_action = "Deny"
  }

  # Its own identity, for customer-managed keys or Foundry projects later; it is granted nothing here.
  identity {
    type = "SystemAssigned"
  }

  # checkov:skip=CKV2_AZURE_22:No data at rest in the account with this design (no fine-tuning files, batch jobs, stored completions or agents); add customer_managed_key when you use them.
}

# Guardrails: Content Safety runs inside every call to the chat deployment. Prompts are screened for
# harmful content, jailbreak attempts (Prompt Shields) and instructions hidden in the retrieved documents
# (indirect attacks, evaluated on the text the orchestrator wraps in <documents>); completions for harmful
# content and protected material. A blocked prompt never reaches the model.
locals {
  harm_categories = ["Hate", "Sexual", "Violence", "Selfharm"]

  content_filters = concat(
    flatten([for c in local.harm_categories : [
      for s in ["Prompt", "Completion"] : { name = c, source = s, severity = var.content_filter_threshold }
    ]]),
    [
      { name = "Jailbreak", source = "Prompt", severity = null },
      { name = "Indirect Attack", source = "Prompt", severity = null },
      { name = "Protected Material Text", source = "Completion", severity = null },
      { name = "Protected Material Code", source = "Completion", severity = null },
    ],
  )
}

resource "azurerm_cognitive_account_rai_policy" "chat" {
  name                 = "${local.name}-rag-guardrails"
  cognitive_account_id = azurerm_cognitive_account.this.id
  base_policy_name     = "Microsoft.DefaultV2"
  mode                 = "Blocking" # filter before streaming any output, not asynchronously
  tags                 = var.tags

  dynamic "content_filter" {
    for_each = local.content_filters
    content {
      name               = content_filter.value.name
      source             = content_filter.value.source
      severity_threshold = content_filter.value.severity
      filter_enabled     = true
      block_enabled      = true
    }
  }
}

# Model versions are pinned (NoAutoUpgrade): a new model only reaches an environment through a change
# in code that has passed the evaluation set.
resource "azurerm_cognitive_deployment" "chat" {
  name                   = var.chat_model.deployment
  cognitive_account_id   = azurerm_cognitive_account.this.id
  rai_policy_name        = azurerm_cognitive_account_rai_policy.chat.name
  version_upgrade_option = "NoAutoUpgrade"

  model {
    format  = "OpenAI"
    name    = var.chat_model.name
    version = var.chat_model.version
  }

  sku {
    name     = var.chat_model.sku
    capacity = var.chat_model.capacity
  }
}

resource "azurerm_cognitive_deployment" "embeddings" {
  name                   = var.embedding_model.deployment
  cognitive_account_id   = azurerm_cognitive_account.this.id
  version_upgrade_option = "NoAutoUpgrade"

  model {
    format  = "OpenAI"
    name    = var.embedding_model.name
    version = var.embedding_model.version
  }

  sku {
    name     = var.embedding_model.sku
    capacity = var.embedding_model.capacity
  }

  # The account accepts one deployment operation at a time.
  depends_on = [azurerm_cognitive_deployment.chat]
}
