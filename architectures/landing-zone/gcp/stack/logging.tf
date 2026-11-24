# Organization log sink: every audit log of every project lands in one log bucket in the logging project,
# whatever the project owners do with their own _Default sinks.
resource "google_logging_project_bucket_config" "org" {
  project          = local.logging_project_id
  location         = var.log_bucket_location
  bucket_id        = "${local.name}-audit"
  description      = "Organization audit logs (${local.name})."
  retention_days   = var.log_retention_days
  locked           = var.lock_log_bucket
  enable_analytics = true # Log Analytics: query with SQL, no extra storage cost

  depends_on = [google_project_service.this]
}

resource "google_logging_organization_sink" "audit" {
  name             = "${local.name}-audit"
  description      = "All Cloud Audit Logs of the organization to the central bucket."
  org_id           = var.org_id
  destination      = "logging.googleapis.com/${google_logging_project_bucket_config.org.id}"
  include_children = true
  filter           = var.log_sink_filter
}

# The sink writes with its own Google-managed identity; it may write to this bucket only.
resource "google_project_iam_member" "sink_writer" {
  project = local.logging_project_id
  role    = "roles/logging.bucketWriter"
  member  = google_logging_organization_sink.audit.writer_identity

  condition {
    title      = "org-audit-bucket-only"
    expression = "resource.name.endsWith(\"locations/${var.log_bucket_location}/buckets/${google_logging_project_bucket_config.org.bucket_id}\")"
  }
}

# Data Access audit logs are off by default in Google Cloud (except BigQuery). Turned on once for the whole
# organization and inherited by every project. ADMIN_READ is cheap; DATA_READ/DATA_WRITE can be large.
resource "google_organization_iam_audit_config" "all_services" {
  org_id  = var.org_id
  service = "allServices"

  dynamic "audit_log_config" {
    for_each = toset(var.data_access_log_types)
    content {
      log_type = audit_log_config.value
    }
  }
}
