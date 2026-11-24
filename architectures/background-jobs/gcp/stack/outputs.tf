output "api_url" {
  description = "Base URL of the producer (POST /jobs, GET /jobs/{id}); callers need roles/run.invoker and an ID token."
  value       = google_cloudfunctions2_function.api.service_config[0].uri
}

output "jobs_topic" {
  description = "Topic the producer and the scheduler publish jobs to."
  value       = google_pubsub_topic.jobs.name
}

output "dead_letter_subscription" {
  description = "Subscription that keeps the jobs that failed max_delivery_attempts times."
  value       = google_pubsub_subscription.dead_letter.name
}

output "results_bucket" {
  description = "Bucket the worker writes results to (results/<job_id>.json)."
  value       = google_storage_bucket.results.name
}

output "firestore_database" {
  description = "Firestore database holding the job status records (collection jobs)."
  value       = google_firestore_database.jobs.name
}

output "scheduler_job" {
  description = "Cloud Scheduler job that enqueues the periodic job."
  value       = google_cloud_scheduler_job.periodic.name
}
