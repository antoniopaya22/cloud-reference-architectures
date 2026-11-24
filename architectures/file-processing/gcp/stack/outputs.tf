output "api_url" {
  description = "Base URL of the upload API (the function's Cloud Run URL)."
  value       = google_cloudfunctions2_function.api.service_config[0].uri
}

output "incoming_bucket" {
  description = "Bucket the signed URLs upload to (unscanned)."
  value       = google_storage_bucket.incoming.name
}

output "clean_bucket" {
  description = "Bucket of scanned, clean files; the processor listens on it."
  value       = google_storage_bucket.clean.name
}

output "quarantine_bucket" {
  description = "Bucket of infected files."
  value       = google_storage_bucket.quarantine.name
}

output "cvd_mirror_bucket" {
  description = "Bucket holding the ClamAV signature mirror; populate it before the scanner's first start."
  value       = google_storage_bucket.cvd_mirror.name
}

output "image_repository" {
  description = "Artifact Registry repository for the scanner image."
  value       = "${google_artifact_registry_repository.images.location}-docker.pkg.dev/${data.google_client_config.this.project}/${google_artifact_registry_repository.images.repository_id}"
}

output "firestore_database" {
  description = "Firestore database holding the file records."
  value       = google_firestore_database.files.name
}

output "documentai_processor" {
  description = "Document AI OCR processor."
  value       = google_document_ai_processor.ocr.id
}

output "scan_trigger_subscription" {
  description = "Pub/Sub subscription behind the scan trigger (raise its ack deadline, see README)."
  value       = try(google_eventarc_trigger.scan.transport[0].pubsub[0].subscription, null)
}
