output "orchestrator_url" {
  description = "URL of the orchestrator (callers need roles/run.invoker and a Google ID token)."
  value       = google_cloud_run_v2_service.orchestrator.uri
}

output "orchestrator_service" {
  description = "Cloud Run service of the orchestrator, for `gcloud run deploy`."
  value       = google_cloud_run_v2_service.orchestrator.name
}

output "ingest_job" {
  description = "Cloud Run job that ingests documents; run it without arguments to re-index the whole bucket."
  value       = google_cloud_run_v2_job.ingest.name
}

output "docs_bucket" {
  description = "Bucket for source documents; set the allowed-groups metadata on every object."
  value       = google_storage_bucket.docs.name
}

output "image_repository" {
  description = "Artifact Registry repository for the orchestrator and ingestion images."
  value       = "${local.region}-docker.pkg.dev/${local.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

output "db_connection_name" {
  description = "Cloud SQL connection name, for the Auth Proxy when applying src/db/schema.sql."
  value       = google_sql_database_instance.main.connection_name
}

output "db_users" {
  description = "IAM database users of the orchestrator and the ingestion job (psql variables of schema.sql)."
  value       = { for k, u in google_sql_user.workloads : k => u.name }
}

output "model_armor_template" {
  description = "Full resource name of the Model Armor template."
  value       = google_model_armor_template.rag.id
}
