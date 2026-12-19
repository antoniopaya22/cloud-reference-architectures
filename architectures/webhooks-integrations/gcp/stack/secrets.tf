# One signing secret per webhook provider. Terraform creates it with a random first value that is generated
# ephemerally and written with a write-only argument, so it never reaches the plan or the state. Replace it
# with the value the provider issues (or give this one to the provider):
#   printf '%s' "$SECRET" | gcloud secrets versions add <secret> --data-file=-
# A version may hold several secrets separated by spaces ("new old"): the receiver accepts a signature
# made with any of them, so a rotation never rejects events that are already in flight.

resource "google_secret_manager_secret" "signing" {
  for_each = var.webhook_providers

  secret_id = "${local.name}-webhook-${each.key}"

  # Pinned to the stack's region and encrypted with the stack key: the secret is the trust anchor of the case.
  replication {
    user_managed {
      replicas {
        location = var.region
        customer_managed_encryption {
          kms_key_name = google_kms_crypto_key.stack.id
        }
      }
    }
  }

  depends_on = [
    google_project_service.apis,
    google_kms_crypto_key_iam_member.service_agents,
  ]
}

ephemeral "random_password" "signing" {
  for_each = var.webhook_providers

  length  = 48
  special = false
}

resource "google_secret_manager_secret_version" "signing" {
  for_each = var.webhook_providers

  secret                 = google_secret_manager_secret.signing[each.key].id
  secret_data_wo         = ephemeral.random_password.signing[each.key].result
  secret_data_wo_version = var.signing_secret_version # bump to store a newly generated value

  # A replaced version is disabled, not destroyed, so it can be re-enabled. Versions added with gcloud
  # (the provider's secret, rotations) are not managed by Terraform; they become "latest" as usual.
  deletion_policy = "DISABLE"
}
