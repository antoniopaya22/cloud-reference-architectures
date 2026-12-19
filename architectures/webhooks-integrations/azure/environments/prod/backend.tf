terraform {
  # Fill in after applying architectures/iam-keyless-ci/azure (it creates the state storage account),
  # or pass the values with: terraform init -backend-config=storage_account_name=<state-account> …
  backend "azurerm" {
    resource_group_name  = "REPLACE-with-state-resource-group"
    storage_account_name = "REPLACEwithstateaccount"
    container_name       = "tfstate"
    key                  = "acme/webhooks-integrations/prod.tfstate"
    use_azuread_auth     = true
  }
}
