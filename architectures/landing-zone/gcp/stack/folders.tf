# Folder hierarchy directly under the organization:
#   bootstrap       seed project with the Terraform state and CI identities (architectures/iam-keyless-ci/gcp)
#   common          shared services: central logging, networking hub, artifact registry …
#   production      production workloads
#   non-production  development and test workloads
#   sandbox         experiments; budgets are the main guardrail here
resource "google_folder" "this" {
  for_each = toset(local.folder_keys)

  display_name        = each.value
  parent              = local.org
  deletion_protection = true
}
