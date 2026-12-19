output "url" {
  description = "Public URL of the site (the form API is under /api/)."
  value       = local.https ? "https://${var.domain}" : "http://${google_compute_global_address.lb.address}"
}

output "load_balancer_ip" {
  description = "Point the domain's A record here."
  value       = google_compute_global_address.lb.address
}

output "url_map" {
  description = "URL map to invalidate (gcloud compute url-maps invalidate-cdn-cache) when a page must change at once."
  value       = google_compute_url_map.main.name
}

output "site_bucket" {
  description = "Bucket CI publishes to (assets/, releases/<id>/, _errors/)."
  value       = google_storage_bucket.site.name
}

output "live_release" {
  description = "Release the load balancer serves."
  value       = var.live_release
}

output "form_function" {
  description = "Cloud Run function handling /api/*."
  value       = google_cloudfunctions2_function.form.name
}

output "submissions_bucket" {
  description = "Bucket where accepted form submissions are stored (submissions/<id>.json)."
  value       = google_storage_bucket.submissions.name
}
