output "webhook_url" {
  description = "Base URL providers send to: append the provider name (…/webhooks/<provider>)."
  value       = "${google_cloud_run_v2_service.receiver.uri}/webhooks"
}

output "receiver_service" {
  description = "Cloud Run service of the receiver; deploy its code with gcloud run deploy --source src/receiver."
  value       = google_cloud_run_v2_service.receiver.name
}

output "receiver_service_account" {
  description = "Identity the receiver runs as (deploy with --service-account to keep it)."
  value       = google_service_account.receiver.email
}

output "processor_function" {
  description = "Cloud Run function that processes the events."
  value       = google_cloudfunctions2_function.processor.name
}

output "signing_secrets" {
  description = "Secret Manager secret of each provider's signing secret (add the provider's value as a new version)."
  value       = { for p, s in google_secret_manager_secret.signing : p => s.secret_id }
}

output "inbox_database" {
  description = "Firestore database holding the raw events (collection \"events\")."
  value       = google_firestore_database.inbox.name
}

output "topic" {
  description = "Pub/Sub topic the receiver publishes event references to; republish dead letters here."
  value       = google_pubsub_topic.webhooks.name
}

output "subscription" {
  description = "Push subscription that delivers to the processor."
  value       = google_pubsub_subscription.processor.name
}

output "dead_letter_subscription" {
  description = "Where dead-lettered events wait, to inspect and replay."
  value       = google_pubsub_subscription.dlq_hold.name
}
