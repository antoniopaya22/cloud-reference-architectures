terraform {
  # This root creates the storage account it is stored in, so the first apply runs with local state:
  #   1. echo 'terraform { backend "local" {} }' > backend_override.tf   (git-ignored)
  #      terraform init && terraform apply
  #   2. rm backend_override.tf
  #      terraform init -migrate-state -backend-config=storage_account_name=$(terraform output -raw state_storage_account_name)
  # Its state goes to tfstate-bootstrap, a container on which the CI identities have no role.
  backend "azurerm" {
    resource_group_name  = "acme-ci"
    storage_account_name = "REPLACEwithstateaccount"
    container_name       = "tfstate-bootstrap"
    key                  = "acme/iam-keyless-ci/bootstrap.tfstate"
    use_azuread_auth     = true
  }
}
