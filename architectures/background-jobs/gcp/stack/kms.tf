# One customer-managed key per stack: encrypts both topics, the results and source buckets and the
# Firestore database, rotates every 90 days, and can be audited or revoked independently of other stacks.
resource "google_kms_key_ring" "stack" {
  name     = "${local.name}-background-jobs"
  location = var.region # CMEK keys must live where the data lives

  depends_on = [google_project_service.apis]
}

resource "google_kms_crypto_key" "stack" {
  name                       = "data"
  key_ring                   = google_kms_key_ring.stack.id
  purpose                    = "ENCRYPT_DECRYPT"
  rotation_period            = "7776000s" # 90 days
  destroy_scheduled_duration = "2592000s" # 30 days to cancel a destroyed version

  version_template {
    algorithm        = "GOOGLE_SYMMETRIC_ENCRYPTION"
    protection_level = "SOFTWARE" # every rotated version stays billable; HSM versions cost far more
  }

  # checkov:skip=CKV_GCP_82:Key versions are only scheduled for destruction (30 days, cancellable); prevent_destroy cannot vary per environment and would block tearing down dev.
}

# Service agents that encrypt on our behalf. The Firestore and Pub/Sub agents must exist before the first apply:
#   gcloud beta services identity create --service=firestore.googleapis.com --project=<project>
#   gcloud beta services identity create --service=pubsub.googleapis.com --project=<project>
data "google_storage_project_service_account" "this" {}

resource "google_kms_crypto_key_iam_member" "service_agents" {
  for_each = {
    firestore = "serviceAccount:service-${data.google_project.this.number}@gcp-sa-firestore.iam.gserviceaccount.com"
    pubsub    = local.pubsub_agent
    storage   = "serviceAccount:${data.google_storage_project_service_account.this.email_address}"
  }

  crypto_key_id = google_kms_crypto_key.stack.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = each.value
}
