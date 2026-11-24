terraform {
  # The state bucket lives in the management account (created by architectures/iam-keyless-ci/aws),
  # or pass the values with: terraform init -backend-config=bucket=<state-bucket>
  backend "s3" {
    bucket       = "REPLACE-with-state-bucket"
    key          = "acme/landing-zone/org.tfstate"
    region       = "eu-west-1"
    encrypt      = true
    use_lockfile = true
  }
}
