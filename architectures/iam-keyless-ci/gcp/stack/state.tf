data "google_storage_project_service_account" "gcs" {
  count = var.kms_key_name != "" ? 1 : 0
}

# With CMEK, Cloud Storage's service agent encrypts and decrypts with the key; the CI service accounts
# never need KMS permissions themselves.
resource "google_kms_crypto_key_iam_member" "gcs_state" {
  count = var.kms_key_name != "" ? 1 : 0

  crypto_key_id = var.kms_key_name
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${data.google_storage_project_service_account.gcs[0].email_address}"
}

# Remote state for every stack: one bucket, one prefix per stack and environment
# (<project>/<case>/<env>), locked by the gcs backend with a .tflock object.
resource "google_storage_bucket" "state" {
  name     = local.state_bucket
  location = var.state_location

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  deletion_policy             = "PREVENT" # every stack's state lives here; change to DELETE deliberately

  versioning {
    enabled = true
  }

  soft_delete_policy {
    retention_duration_seconds = var.soft_delete_days * 86400
  }

  # Every apply writes a new generation; old ones are a recovery point for a while, then go.
  lifecycle_rule {
    condition {
      with_state                 = "ARCHIVED"
      days_since_noncurrent_time = var.noncurrent_version_days
    }
    action {
      type = "Delete"
    }
  }

  dynamic "encryption" {
    for_each = var.kms_key_name != "" ? [var.kms_key_name] : []
    content {
      default_kms_key_name = encryption.value
    }
  }

  depends_on = [google_project_service.apis, google_kms_crypto_key_iam_member.gcs_state]

  # checkov:skip=CKV_GCP_62:Who read or wrote state is recorded by Cloud Audit Logs (enable Data Access logs for Cloud Storage); usage logs would need a second bucket.
}

# ---------------------------------------------------------------------------
# State access. Object names are "projects/_/buckets/<bucket>/objects/<path>" in IAM conditions.
# ---------------------------------------------------------------------------

locals {
  objects_path   = "projects/_/buckets/${local.state_bucket}/objects/"
  bootstrap_path = "${local.objects_path}${local.bootstrap_state_prefix}"
}

resource "google_storage_bucket_iam_member" "plan_read" {
  bucket = google_storage_bucket.state.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.plan.member
}

# plan writes nothing but its lock: create/delete on *.tflock only, outside the bootstrap prefix.
resource "google_storage_bucket_iam_member" "plan_lock" {
  bucket = google_storage_bucket.state.name
  role   = "roles/storage.objectUser"
  member = google_service_account.plan.member

  condition {
    title       = "lock-files-only"
    description = "terraform plan may take the state lock but not change state"
    expression  = "resource.name.endsWith('.tflock') && !resource.name.startsWith('${local.bootstrap_path}')"
  }
}

resource "google_storage_bucket_iam_member" "apply_state" {
  bucket = google_storage_bucket.state.name
  role   = "roles/storage.objectUser"
  member = google_service_account.apply.member

  condition {
    title       = "not-bootstrap-state"
    description = "Every state except the one of the stack that created the CI identities"
    expression  = "!resource.name.startsWith('${local.bootstrap_path}')"
  }
}
