# Runs offline: `terraform test` in stack/ needs no Azure subscription or Entra ID tenant.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000000"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-000000000001"
      client_id       = "00000000-0000-0000-0000-000000000000"
    }
  }
}

mock_provider "azuread" {}

# Role scopes are resource IDs: give the scoped resources IDs at plan time.
override_resource {
  target          = azurerm_search_service.this
  override_during = plan
  values          = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-ai-rag/providers/Microsoft.Search/searchServices/acme-dev-srch" }
}

override_resource {
  target          = azurerm_storage_container.docs
  override_during = plan
  values          = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-ai-rag/providers/Microsoft.Storage/storageAccounts/acmedevdoc/blobServices/default/containers/documents" }
}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = azurerm_resource_group.this.name == "acme-dev-ai-rag"
    error_message = "resource group must be <project>-<env>-ai-rag"
  }
  assert {
    condition     = azurerm_container_app.orchestrator.name == "acme-dev-rag-api" && azurerm_container_app_job.ingest.name == "acme-dev-rag-ingest"
    error_message = "orchestrator and ingestion job must be <project>-<env>-rag-api / -rag-ingest"
  }
  assert {
    condition     = can(regex("^[a-z0-9]{3,24}$", azurerm_storage_account.docs.name)) && length(azurerm_key_vault.stack.name) <= 24
    error_message = "storage account and key vault names must fit their 24-character limits"
  }
  assert {
    condition     = azurerm_cognitive_account.this.custom_subdomain_name == azurerm_cognitive_account.this.name
    error_message = "the Foundry account needs a custom subdomain for Entra ID tokens and private endpoints"
  }
}

run "no_keys_anywhere" {
  command = plan

  assert {
    condition     = azurerm_cognitive_account.this.local_auth_enabled == false && azurerm_cognitive_account.this.kind == "AIServices"
    error_message = "the Foundry (AIServices) account must have API keys disabled"
  }
  assert {
    condition     = azurerm_search_service.this.local_authentication_enabled == false
    error_message = "AI Search admin and query keys must be disabled (RBAC only)"
  }
  assert {
    condition     = azurerm_storage_account.docs.shared_access_key_enabled == false && azurerm_storage_account.docs.local_user_enabled == false
    error_message = "storage shared keys and local users must be disabled"
  }
  assert {
    condition     = azurerm_application_insights.this.local_authentication_enabled == false
    error_message = "Application Insights must only accept Entra ID authenticated telemetry"
  }
  assert {
    condition     = alltrue([for e in azurerm_container_app.orchestrator.template[0].container[0].env : !can(regex("(?i)(key|secret|password)", e.name))])
    error_message = "no key, secret or password may be passed to the orchestrator"
  }
}

run "data_services_are_private_and_encrypted" {
  command = plan

  assert {
    condition     = azurerm_cognitive_account.this.public_network_access_enabled == false && azurerm_search_service.this.public_network_access_enabled == false
    error_message = "Foundry and AI Search must only be reachable through their private endpoints"
  }
  assert {
    condition     = toset(keys(azurerm_private_endpoint.this)) == toset(["ai", "search", "blob", "queue"])
    error_message = "expected private endpoints for Foundry, AI Search and the documents blob and queue services"
  }
  assert {
    condition     = azurerm_storage_account.docs.network_rules[0].default_action == "Deny" && azurerm_key_vault.stack.network_acls[0].default_action == "Deny"
    error_message = "storage and key vault firewalls must deny by default"
  }
  assert {
    condition     = azurerm_storage_account.docs.min_tls_version == "TLS1_2" && azurerm_storage_account.docs.https_traffic_only_enabled
    error_message = "documents must only be served over TLS 1.2+"
  }
  assert {
    condition     = length(azurerm_storage_account.docs.customer_managed_key) == 1 && azurerm_storage_account.docs.infrastructure_encryption_enabled
    error_message = "documents must be encrypted with the stack key and infrastructure encryption"
  }
  assert {
    condition     = azurerm_key_vault_key.stack.key_type == "RSA-HSM" && azurerm_key_vault_key.stack.rotation_policy[0].automatic[0].time_after_creation == "P365D"
    error_message = "the stack key must be HSM-protected and rotate yearly"
  }
  assert {
    condition     = azurerm_container_app_environment.this.internal_load_balancer_enabled && azurerm_container_app_environment.this.public_network_access == "Disabled"
    error_message = "by default the orchestrator is only reachable from the VNet"
  }
}

run "identities_have_least_privilege" {
  command = plan

  assert {
    condition = toset([for k, v in local.role_assignments : v.role if v.principal == "orchestrator"]) == toset([
      "Cognitive Services OpenAI User", "Search Index Data Reader", "Monitoring Metrics Publisher",
    ])
    error_message = "the orchestrator may only call the models, read the index and send telemetry: no document, queue or index-write access"
  }
  assert {
    condition     = azurerm_role_assignment.runtime["orchestrator-index"].scope == "${azurerm_search_service.this.id}/indexes/documents"
    error_message = "index roles must be scoped to the one index, not the search service"
  }
  assert {
    condition     = azurerm_role_assignment.runtime["ingest-documents"].role_definition_name == "Storage Blob Data Reader" && azurerm_role_assignment.runtime["ingest-documents"].scope == azurerm_storage_container.docs.id
    error_message = "ingestion may only read blobs, in the documents container"
  }
  assert {
    condition     = azurerm_role_assignment.runtime["ingest-index"].role_definition_name == "Search Index Data Contributor"
    error_message = "ingestion writes chunks to the index"
  }
  assert {
    condition     = length([for k, v in local.role_assignments : k if v.role == "Search Service Contributor" && v.principal != "index_admin"]) == 0
    error_message = "only the index setup identity may change the index definition"
  }
  assert {
    condition     = length(azurerm_role_assignment.acr_pull) == 0
    error_message = "no registry role without a registry"
  }
}

run "guardrails_on_input_and_output" {
  command = plan

  assert {
    condition     = azurerm_cognitive_deployment.chat.rai_policy_name == azurerm_cognitive_account_rai_policy.chat.name
    error_message = "the chat deployment must use the stack's Content Safety policy"
  }
  assert {
    condition     = toset([for f in azurerm_cognitive_account_rai_policy.chat.content_filter : f.source]) == toset(["Prompt", "Completion"])
    error_message = "filters must apply to prompts and completions"
  }
  assert {
    condition = alltrue([for n in ["Jailbreak", "Indirect Attack"] : anytrue([
      for f in azurerm_cognitive_account_rai_policy.chat.content_filter : f.name == n && f.source == "Prompt" && f.block_enabled
    ])])
    error_message = "Prompt Shields must block jailbreaks and indirect attacks hidden in retrieved documents"
  }
  assert {
    condition     = azurerm_cognitive_deployment.chat.version_upgrade_option == "NoAutoUpgrade" && azurerm_cognitive_deployment.embeddings.version_upgrade_option == "NoAutoUpgrade"
    error_message = "model versions must only change through code (and the evaluation set)"
  }
}

run "prompts_are_not_logged_by_default" {
  command = plan

  assert {
    condition     = one([for e in azurerm_container_app.orchestrator.template[0].container[0].env : e.value if e.name == "LOG_PROMPTS"]) == "false"
    error_message = "prompt and answer logging must be opt-in"
  }
  assert {
    condition     = azuread_application.rag.group_membership_claims == toset(["SecurityGroup"]) && azuread_service_principal.rag.app_role_assignment_required
    error_message = "tokens must carry the caller's groups, and only assigned users may get one"
  }
}

run "production_protections" {
  command = plan

  variables {
    environment     = "prod"
    delete_lock     = true
    search_replicas = 2
    zone_redundant  = true
  }

  assert {
    condition     = length(azurerm_management_lock.this) == 1
    error_message = "prod must lock the resource group"
  }
  assert {
    condition     = azurerm_search_service.this.replica_count == 2 && azurerm_container_app_environment.this.zone_redundancy_enabled
    error_message = "prod must have two search replicas and a zone-redundant environment"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project                  = "Acme_Corp"
    search_sku               = "free"
    content_filter_threshold = "None"
  }

  expect_failures = [var.project, var.search_sku, var.content_filter_threshold]
}
