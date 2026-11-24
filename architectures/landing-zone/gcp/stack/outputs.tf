output "folder_ids" {
  description = "Folder resource names (folders/…) by key."
  value       = { for k, f in google_folder.this : k => f.name }
}

output "project_ids" {
  description = "Project IDs by key."
  value       = { for k, p in google_project.this : k => p.project_id }
}

output "log_bucket" {
  description = "Resource name of the organization log bucket."
  value       = google_logging_project_bucket_config.org.id
}

output "log_sink_writer_identity" {
  description = "Identity the organization sink writes with."
  value       = google_logging_organization_sink.audit.writer_identity
}
