terraform {
  # Fill in after applying architectures/iam-keyless-ci/aws (it creates the state bucket),
  # or pass the values with: terraform init -backend-config=bucket=<state-bucket>
  backend "s3" {
    bucket       = "REPLACE-with-state-bucket"
    key          = "acme/webhooks-integrations/prod.tfstate"
    region       = "eu-west-1"
    encrypt      = true
    use_lockfile = true
  }
}
