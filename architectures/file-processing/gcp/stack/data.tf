# Firestore (Native mode) database of its own for file records: status, extracted text, pages.
# Pay per operation, scales to zero, point-in-time recovery.
resource "google_firestore_database" "files" {
  name                              = "${local.name}-files"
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

# Records of uploads that never arrive expire on their own: the API sets expires_at on "pending" records
# and the processor removes it once the file is processed.
resource "google_firestore_field" "pending_ttl" {
  database   = google_firestore_database.files.name
  collection = "files"
  field      = "expires_at"

  ttl_config {}

  index_config {} # no single-field index: nothing queries on it
}

# Generic OCR (Enterprise Document OCR), the cheapest Document AI processor that extracts text.
resource "google_document_ai_processor" "ocr" {
  display_name = "${local.name}-ocr"
  location     = var.documentai_location
  type         = "OCR_PROCESSOR"
  kms_key_name = google_kms_crypto_key.ocr.id # fixed at creation: changing it replaces the processor

  depends_on = [google_kms_crypto_key_iam_member.documentai_agent, google_project_service.apis]
}
