# Results: one JSON object per job. Write-only for the worker, private, versioned and expiring.
resource "google_storage_bucket" "results" {
  name                        = "${local.name}-results-${local.suffix}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = !var.deletion_protection

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      age = var.results_retention_days
    }
    action {
      type = "Delete"
    }
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 7
    }
    action {
      type = "Delete"
    }
  }

  soft_delete_policy {
    retention_duration_seconds = 7 * 86400
  }

  encryption {
    default_kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]

  # checkov:skip=CKV_GCP_62:Object access is recorded by Cloud Audit Logs (enable Data Access logs for storage if you need reads); usage logs to another bucket add little.
}

# Job status: a Firestore (Native mode) database of its own, pay per operation, point-in-time recovery.
resource "google_firestore_database" "jobs" {
  name                              = "${local.name}-jobs"
  location_id                       = var.region
  type                              = "FIRESTORE_NATIVE"
  concurrency_mode                  = "OPTIMISTIC"
  point_in_time_recovery_enablement = "POINT_IN_TIME_RECOVERY_ENABLED"
  delete_protection_state           = var.deletion_protection ? "DELETE_PROTECTION_ENABLED" : "DELETE_PROTECTION_DISABLED"
  deletion_policy                   = "DELETE" # delete_protection_state is what keeps prod safe

  cmek_config {
    kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}

# Status records expire with their results: the code sets expire_at = created_at + results_retention_days.
resource "google_firestore_field" "jobs_ttl" {
  database   = google_firestore_database.jobs.name
  collection = "jobs"
  field      = "expire_at"

  ttl_config {}
}
