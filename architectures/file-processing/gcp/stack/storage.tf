# Google's malware-scanning reference architecture: uploads land in "incoming" (unscanned), the scanner
# moves each object to "clean" or "quarantine", and only "clean" triggers processing. Scanning is a gate.

# Uploads from signed URLs. Objects stay here only until the scanner moves them (seconds to minutes);
# anything older was never scanned (scanner down, excluded, too big) and is deleted.
resource "google_storage_bucket" "incoming" {
  name                        = "${local.name}-incoming-${local.suffix}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = !var.deletion_protection

  dynamic "cors" {
    for_each = length(var.cors_allowed_origins) > 0 ? [1] : []
    content {
      origin          = var.cors_allowed_origins
      method          = ["PUT", "OPTIONS"]
      response_header = ["content-type", "x-goog-content-length-range"]
      max_age_seconds = 3600
    }
  }

  lifecycle_rule {
    condition {
      age = 1
    }
    action {
      type = "AbortIncompleteMultipartUpload"
    }
  }

  lifecycle_rule {
    condition {
      age = var.incoming_retention_days
    }
    action {
      type = "Delete"
    }
  }

  # Unscanned (possibly malicious) objects must not linger in soft delete after the scanner moves them.
  soft_delete_policy {
    retention_duration_seconds = 0
  }

  encryption {
    default_kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]

  # checkov:skip=CKV_GCP_78:Every object is moved out within minutes; versioning would keep a noncurrent copy of each unscanned (possibly infected) upload here.
  # checkov:skip=CKV_GCP_62:Object access is recorded by Cloud Audit Logs (enable Data Access logs for storage); usage logs to another bucket add little.
}

# Scanned and clean: the processor reads from here. Originals are kept for clean_retention_days.
resource "google_storage_bucket" "clean" {
  name                        = "${local.name}-clean-${local.suffix}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = !var.deletion_protection

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      age = var.clean_retention_days
    }
    action {
      type = "Delete"
    }
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 7
      with_state                 = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }

  encryption {
    default_kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]

  # checkov:skip=CKV_GCP_62:Object access is recorded by Cloud Audit Logs (enable Data Access logs for storage); usage logs to another bucket add little.
}

# Infected (or blocked) files, kept for investigation and then deleted. Nobody in the stack can read them.
resource "google_storage_bucket" "quarantine" {
  name                        = "${local.name}-quarantine-${local.suffix}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = !var.deletion_protection

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      age = var.quarantine_retention_days
    }
    action {
      type = "Delete"
    }
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 1
      with_state                 = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }

  encryption {
    default_kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]

  # checkov:skip=CKV_GCP_62:Object access is recorded by Cloud Audit Logs (enable Data Access logs for storage); usage logs to another bucket add little.
}

# Mirror of the ClamAV signature databases. The scanner's freshclam reads from it instead of the public
# CDN (which rate-limits and blocks busy clients); the scheduler job below refreshes it every two hours.
resource "google_storage_bucket" "cvd_mirror" {
  name                        = "${local.name}-cvd-mirror-${local.suffix}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true # public signature files only, rebuilt by the scanner

  encryption {
    default_kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]

  # checkov:skip=CKV_GCP_78:Holds public ClamAV signatures that the scanner rewrites every two hours; versions would only add cost.
  # checkov:skip=CKV_GCP_62:Public signature files; access logs add nothing.
}
