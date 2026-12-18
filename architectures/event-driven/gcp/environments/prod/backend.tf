terraform {
  # Fill in after applying architectures/iam-keyless-ci/gcp (it creates the state bucket),
  # or pass the value with: terraform init -backend-config=bucket=<state-bucket>
  backend "gcs" {
    bucket = "REPLACE-with-state-bucket"
    prefix = "acme/event-driven/prod"
  }
}
