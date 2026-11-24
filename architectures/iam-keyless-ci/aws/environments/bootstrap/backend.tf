terraform {
  # This root creates the bucket it is stored in, so the first apply runs with local state:
  #   1. echo 'terraform { backend "local" {} }' > backend_override.tf   (git-ignored)
  #      terraform init && terraform apply
  #   2. rm backend_override.tf
  #      terraform init -migrate-state -backend-config=bucket=$(terraform output -raw state_bucket)
  # The bucket policy and the apply boundary deny the CI roles any write under acme/iam-keyless-ci/.
  backend "s3" {
    bucket       = "REPLACE-with-state-bucket"
    key          = "acme/iam-keyless-ci/bootstrap.tfstate"
    region       = "eu-west-1"
    encrypt      = true
    use_lockfile = true
  }
}
