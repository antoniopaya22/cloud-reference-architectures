# The raw event inbox: a Firestore database of its own (own CMEK, PITR and delete protection, and an IAM
# condition can point at it). Document id = "<provider>:<webhook-id>", written with create(), so a second
# delivery of the same event fails the write and is recognised as a duplicate.
resource "google_firestore_database" "inbox" {
  name                              = "${local.name}-inbox"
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

# TTL policy: Firestore deletes each event some time after its expires_at (set by the receiver to
# received_at + inbox_retention_days), with no job of our own. The field is not indexed: a monotonically
# increasing timestamp index is a write hotspot and nothing queries by it.
resource "google_firestore_field" "expires_at" {
  database   = google_firestore_database.inbox.name
  collection = local.inbox_collection
  field      = "expires_at"

  ttl_config {}
  index_config {}
}

# The raw body is stored as bytes for audits and replays only; indexing it would cost writes for nothing.
resource "google_firestore_field" "body" {
  database   = google_firestore_database.inbox.name
  collection = local.inbox_collection
  field      = "body"

  index_config {}
}
