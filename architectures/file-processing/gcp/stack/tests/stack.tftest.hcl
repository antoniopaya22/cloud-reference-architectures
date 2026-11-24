# Runs offline: `terraform test` in stack/ needs no GCP project.
mock_provider "google" {
  mock_data "google_client_config" {
    defaults = { project = "acme-sandbox" }
  }
  mock_data "google_project" {
    defaults = { number = "000000000000" }
  }
  mock_data "google_storage_project_service_account" {
    defaults = { email_address = "service-000000000000@gs-project-accounts.iam.gserviceaccount.com" }
  }
}

variables {
  project       = "acme"
  environment   = "dev"
  scanner_image = "europe-west1-docker.pkg.dev/acme-sandbox/scanner/malware-scanner:1.0.0"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_cloudfunctions2_function.api.name == "acme-dev-api" && google_cloudfunctions2_function.processor.name == "acme-dev-processor"
    error_message = "function names must be <project>-<env>-api and <project>-<env>-processor"
  }
  assert {
    condition     = can(regex("^acme-dev-incoming-[0-9a-f]{6}$", google_storage_bucket.incoming.name))
    error_message = "bucket names must be <project>-<env>-<role>-<suffix>"
  }
  assert {
    condition     = google_firestore_database.files.name == "acme-dev-files"
    error_message = "database name must be <project>-<env>-files"
  }
}

run "long_names_still_fit" {
  command = plan

  variables {
    project     = "acme-payments-platfrm"
    environment = "production"
  }

  assert {
    condition = alltrue([
      for id in [
        google_service_account.api.account_id, google_service_account.scanner.account_id,
        google_service_account.processor.account_id, google_service_account.scan_trigger.account_id,
        google_service_account.process_trigger.account_id, google_service_account.build.account_id,
      ] : can(regex("^[a-z][-a-z0-9]{4,28}[a-z0-9]$", id))
    ])
    error_message = "service account ids must be 6-30 characters"
  }
}

run "scanning_is_a_gate" {
  command = plan

  assert {
    condition     = [for f in google_eventarc_trigger.scan.matching_criteria : f.value if f.attribute == "bucket"] == [google_storage_bucket.incoming.name]
    error_message = "uploads in incoming must go to the scanner"
  }
  assert {
    condition     = [for f in google_cloudfunctions2_function.processor.event_trigger[0].event_filters : f.value if f.attribute == "bucket"] == [google_storage_bucket.clean.name]
    error_message = "processing must start from the clean bucket, never from incoming"
  }
  assert {
    condition     = [for f in google_eventarc_trigger.rejected.matching_criteria : f.value if f.attribute == "bucket"] == [google_storage_bucket.quarantine.name]
    error_message = "quarantined files must be marked rejected"
  }
  assert {
    condition     = google_cloud_run_v2_service.scanner.ingress == "INGRESS_TRAFFIC_INTERNAL_ONLY" && google_cloudfunctions2_function.processor.service_config[0].ingress_settings == "ALLOW_INTERNAL_ONLY"
    error_message = "scanner and processor must only accept internal (Eventarc, Scheduler) traffic"
  }
}

run "identities_are_least_privilege" {
  command = plan

  assert {
    condition     = google_storage_bucket_iam_member.api_incoming.role == "roles/storage.objectCreator" && google_storage_bucket_iam_member.api_incoming.bucket == google_storage_bucket.incoming.name
    error_message = "the API (and so every signed URL) may only create objects in incoming"
  }
  assert {
    condition     = google_storage_bucket_iam_member.processor_clean.role == "roles/storage.objectViewer" && google_storage_bucket_iam_member.processor_clean.bucket == google_storage_bucket.clean.name
    error_message = "the processor may only read the clean bucket"
  }
  assert {
    condition = alltrue([
      for k, b in local.scanner_bucket_roles : b.role != "roles/storage.objectViewer" if b.bucket == google_storage_bucket.quarantine.name
    ])
    error_message = "nothing in the stack reads quarantined files"
  }
  assert {
    condition = alltrue([
      for g in [google_project_iam_member.api_firestore, google_project_iam_member.processor_firestore] :
      strcontains(g.condition[0].expression, "databases/acme-dev-files")
    ])
    error_message = "Firestore grants must be limited to this stack's database"
  }
  assert {
    condition     = length(google_cloud_run_v2_service_iam_member.api_public) == 0
    error_message = "the API must require authentication by default"
  }
}

run "data_is_encrypted_and_cleaned_up" {
  command = plan

  assert {
    condition = alltrue([
      for b in [google_storage_bucket.incoming, google_storage_bucket.clean, google_storage_bucket.quarantine, google_storage_bucket.cvd_mirror] :
      length(b.encryption) == 1 && b.public_access_prevention == "enforced" && b.uniform_bucket_level_access
    ])
    error_message = "every bucket must use the stack key, uniform access and enforced public access prevention"
  }
  assert {
    condition     = length(google_firestore_database.files.cmek_config) == 1 && google_kms_crypto_key.stack.rotation_period == "7776000s"
    error_message = "the database must use the stack key, which rotates every 90 days"
  }
  assert {
    condition     = google_kms_key_ring.ocr.location == "europe-west4"
    error_message = "the Document AI key must sit in europe-west4 for the eu multi-region"
  }
  assert {
    condition     = contains(flatten([for r in google_storage_bucket.incoming.lifecycle_rule : [for a in r.action : a.type]]), "AbortIncompleteMultipartUpload")
    error_message = "incomplete multipart uploads must be aborted"
  }
  assert {
    condition     = contains(flatten([for r in google_storage_bucket.incoming.lifecycle_rule : [for c in r.condition : c.age] if contains([for a in r.action : a.type], "Delete")]), 2)
    error_message = "objects never scanned must be deleted from incoming"
  }
  assert {
    condition     = google_firestore_field.pending_ttl.field == "expires_at"
    error_message = "records whose upload never arrived must expire"
  }
}

run "production_protections" {
  command = plan

  variables {
    environment         = "prod"
    deletion_protection = true
  }

  assert {
    condition     = google_firestore_database.files.delete_protection_state == "DELETE_PROTECTION_ENABLED" && google_cloud_run_v2_service.scanner.deletion_protection
    error_message = "deletion_protection must protect the database and the scanner"
  }
  assert {
    condition     = !google_storage_bucket.clean.force_destroy && !google_storage_bucket.quarantine.force_destroy
    error_message = "production buckets must not be destroyed with their objects"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project             = "Acme_Corp"
    documentai_location = "asia"
    max_upload_mb       = 50
    scanner_image       = "docker.io/clamav/clamav:latest"
  }

  expect_failures = [var.project, var.documentai_location, var.max_upload_mb, var.scanner_image]
}
