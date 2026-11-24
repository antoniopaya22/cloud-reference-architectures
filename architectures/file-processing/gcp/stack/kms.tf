# One customer-managed key per stack for the buckets and the Firestore database (they share the region),
# plus one for the Document AI processor, whose key must sit in a fixed region of its multi-region.
# Both rotate every 90 days and can be audited or revoked independently of other stacks.
resource "google_kms_key_ring" "stack" {
  name     = "${local.name}-file-processing"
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

resource "google_kms_key_ring" "ocr" {
  name     = "${local.name}-file-processing-ocr"
  location = local.documentai_key_location

  depends_on = [google_project_service.apis]
}

resource "google_kms_crypto_key" "ocr" {
  name                       = "ocr"
  key_ring                   = google_kms_key_ring.ocr.id
  purpose                    = "ENCRYPT_DECRYPT"
  rotation_period            = "7776000s"
  destroy_scheduled_duration = "2592000s"

  version_template {
    algorithm        = "GOOGLE_SYMMETRIC_ENCRYPTION"
    protection_level = "SOFTWARE"
  }

  # checkov:skip=CKV_GCP_82:Same as the stack key: scheduled destruction is cancellable for 30 days; prevent_destroy cannot vary per environment.
}

# Service agents that encrypt on our behalf. The Firestore and Document AI agents must exist before the
# first apply (see README): gcloud beta services identity create --service=<api> --project=<project>
data "google_storage_project_service_account" "this" {}

resource "google_kms_crypto_key_iam_member" "service_agents" {
  for_each = {
    firestore = "serviceAccount:service-${data.google_project.this.number}@gcp-sa-firestore.iam.gserviceaccount.com"
    storage   = "serviceAccount:${data.google_storage_project_service_account.this.email_address}"
  }

  crypto_key_id = google_kms_crypto_key.stack.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = each.value
}

resource "google_kms_crypto_key_iam_member" "documentai_agent" {
  crypto_key_id = google_kms_crypto_key.ocr.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:service-${data.google_project.this.number}@gcp-sa-prod-dai-core.iam.gserviceaccount.com"
}
