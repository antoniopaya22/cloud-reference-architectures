output "api_url" {
  description = "Base URL of the API (the function's Cloud Run URL)."
  value       = google_cloudfunctions2_function.api.service_config[0].uri
}

output "firestore_database" {
  description = "Firestore database holding the items."
  value       = google_firestore_database.items.name
}

output "function_name" {
  description = "Cloud Run function serving the API."
  value       = google_cloudfunctions2_function.api.name
}

output "runtime_service_account" {
  description = "Identity the function runs as."
  value       = google_service_account.api.email
}
