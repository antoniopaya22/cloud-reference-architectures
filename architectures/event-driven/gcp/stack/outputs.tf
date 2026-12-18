output "orders_url" {
  description = "URL of the orders function. Callers need roles/run.invoker (orders_invokers) and an identity token."
  value       = google_cloudfunctions2_function.orders.service_config[0].uri
}

output "topic" {
  description = "Pub/Sub topic the relay publishes order events to."
  value       = google_pubsub_topic.orders.id
}

output "schema" {
  description = "Pub/Sub schema (Avro) that validates every published event."
  value       = google_pubsub_schema.order_event.id
}

output "subscriptions" {
  description = "Subscription of each consumer."
  value       = { for c, s in local.consumer_subscriptions : c => s.name }
}

output "dead_letter_subscriptions" {
  description = "Where each consumer's dead-lettered events wait, to inspect and replay."
  value       = { for c, s in google_pubsub_subscription.dlq_hold : c => s.name }
}

output "relay_job" {
  description = "Cloud Run job that drains the outbox; deploy its code with gcloud run jobs deploy --source."
  value       = google_cloud_run_v2_job.relay.name
}

output "db_instance_connection_name" {
  description = "Cloud SQL connection name (project:region:instance)."
  value       = google_sql_database_instance.main.connection_name
}

output "db_iam_users" {
  description = "Database roles of the orders function and the relay (psql variables of db/schema.sql)."
  value       = { for k, u in google_sql_user.app : k => u.name }
}

output "analytics_table" {
  description = "BigQuery table the analytics subscription writes to."
  value       = "${local.project_id}.${google_bigquery_dataset.analytics.dataset_id}.${google_bigquery_table.events.table_id}"
}

output "email_secret" {
  description = "Secret Manager secret for the SendGrid API key (add a version before setting email_sender)."
  value       = google_secret_manager_secret.email_api_key.secret_id
}
