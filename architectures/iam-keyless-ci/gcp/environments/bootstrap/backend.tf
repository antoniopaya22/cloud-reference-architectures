terraform {
  # This root creates the bucket it is stored in, so the first apply runs with local state:
  #   1. echo 'terraform { backend "local" {} }' > backend_override.tf   (git-ignored)
  #      terraform init && terraform apply
  #   2. rm backend_override.tf
  #      terraform init -migrate-state -backend-config=bucket=$(terraform output -raw state_bucket)
  # The bucket IAM conditions deny both CI service accounts any write under acme/iam-keyless-ci/.
  backend "gcs" {
    bucket = "REPLACE-with-state-bucket"
    prefix = "acme/iam-keyless-ci/bootstrap"
  }
}
