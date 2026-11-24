output "url" {
  description = "Where the application answers. Without a domain: plain HTTP on the load balancer IP."
  value       = local.https ? "https://${var.domain}" : "http://${google_compute_global_address.lb.address}"
}

output "load_balancer_ip" {
  description = "Point the domain's A record here so the managed certificate can be issued."
  value       = google_compute_global_address.lb.address
}

output "spa_bucket" {
  description = "Bucket to upload the SPA build to (gcloud storage rsync)."
  value       = google_storage_bucket.spa.name
}

output "api_service" {
  description = "Cloud Run service name, for `gcloud run deploy` in CI."
  value       = google_cloud_run_v2_service.api.name
}

output "api_service_account" {
  description = "Identity of the API; also its IAM database user."
  value       = google_service_account.api.email
}

output "db_instance_connection_name" {
  description = "Cloud SQL connection name (project:region:instance)."
  value       = google_sql_database_instance.main.connection_name
}

output "db_private_ip" {
  description = "Private IP of the PostgreSQL instance."
  value       = google_sql_database_instance.main.private_ip_address
}

output "cache_host" {
  description = "Private (PSC) address of the Valkey primary endpoint."
  value       = local.cache_host
}
