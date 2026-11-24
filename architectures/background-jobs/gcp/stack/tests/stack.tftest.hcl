# Runs offline: `terraform test` in stack/ needs no GCP project.
mock_provider "google" {
  mock_data "google_client_config" {
    defaults = { project = "acme-sandbox" }
  }
  mock_data "google_project" {
    defaults = { number = "000000000000" }
  }
  mock_data "google_storage_project_service_account" {
    defaults = { email_address = "service-000000000000@gs-project-accounts.iam.gserviceaccount.com" }
  }
}

# Apply-time identities with distinct, valid values so the IAM assertions can tell them apart.
override_resource {
  target = google_service_account.api
  values = {
    email  = "acme-dev-api@acme-sandbox.iam.gserviceaccount.com"
    member = "serviceAccount:acme-dev-api@acme-sandbox.iam.gserviceaccount.com"
    name   = "projects/acme-sandbox/serviceAccounts/acme-dev-api@acme-sandbox.iam.gserviceaccount.com"
  }
}

override_resource {
  target = google_service_account.worker
  values = {
    email  = "acme-dev-worker@acme-sandbox.iam.gserviceaccount.com"
    member = "serviceAccount:acme-dev-worker@acme-sandbox.iam.gserviceaccount.com"
    name   = "projects/acme-sandbox/serviceAccounts/acme-dev-worker@acme-sandbox.iam.gserviceaccount.com"
  }
}

override_resource {
  target = google_service_account.push
  values = {
    email  = "acme-dev-push@acme-sandbox.iam.gserviceaccount.com"
    member = "serviceAccount:acme-dev-push@acme-sandbox.iam.gserviceaccount.com"
    name   = "projects/acme-sandbox/serviceAccounts/acme-dev-push@acme-sandbox.iam.gserviceaccount.com"
  }
}

override_resource {
  target = google_service_account.build
  values = {
    email  = "acme-dev-build@acme-sandbox.iam.gserviceaccount.com"
    member = "serviceAccount:acme-dev-build@acme-sandbox.iam.gserviceaccount.com"
    name   = "projects/acme-sandbox/serviceAccounts/acme-dev-build@acme-sandbox.iam.gserviceaccount.com"
  }
}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_pubsub_topic.jobs.name == "acme-dev-jobs" && google_pubsub_topic.dead_letter.name == "acme-dev-jobs-dlq"
    error_message = "topics must be <project>-<env>-jobs and <project>-<env>-jobs-dlq"
  }
  assert {
    condition     = google_cloudfunctions2_function.worker.name == "acme-dev-jobs-worker"
    error_message = "worker must be <project>-<env>-jobs-worker"
  }
  assert {
    condition     = google_firestore_database.jobs.name == "acme-dev-jobs"
    error_message = "status database must be <project>-<env>-jobs"
  }
}

run "long_names_still_fit" {
  command = plan

  variables {
    project     = "acme-payments-platfrm"
    environment = "production"
  }

  assert {
    condition = alltrue([
      for id in [
        google_service_account.api.account_id, google_service_account.worker.account_id,
        google_service_account.push.account_id, google_service_account.build.account_id,
      ] : can(regex("^[a-z][-a-z0-9]{4,28}[a-z0-9]$", id))
    ])
    error_message = "service account ids must be 6-30 characters"
  }
  assert {
    condition     = length(google_storage_bucket.results.name) <= 63
    error_message = "bucket names are limited to 63 characters"
  }
}

run "failing_jobs_are_retried_then_dead_lettered" {
  command = plan

  assert {
    condition     = google_pubsub_subscription.worker.dead_letter_policy[0].max_delivery_attempts == 5
    error_message = "messages must go to the dead-letter topic after 5 attempts by default"
  }
  assert {
    condition = (
      google_pubsub_subscription.worker.retry_policy[0].minimum_backoff == "10s" &&
      google_pubsub_subscription.worker.retry_policy[0].maximum_backoff == "600s"
    )
    error_message = "failed deliveries must be retried with exponential back-off"
  }
  assert {
    condition     = google_pubsub_subscription.worker.ack_deadline_seconds == google_cloudfunctions2_function.worker.service_config[0].timeout_seconds
    error_message = "the ack deadline must equal the worker timeout, or jobs still running get redelivered"
  }
  assert {
    condition     = length(google_pubsub_subscription.worker.push_config[0].oidc_token) == 1
    error_message = "push deliveries must carry an OIDC token"
  }
  assert {
    condition     = google_pubsub_subscription.dead_letter.message_retention_duration == "604800s" && google_pubsub_subscription.dead_letter.expiration_policy[0].ttl == ""
    error_message = "dead letters must be kept in a subscription that never expires"
  }
}

run "worker_scales_to_zero_and_is_bounded_and_internal" {
  command = plan

  assert {
    condition     = google_cloudfunctions2_function.worker.service_config[0].min_instance_count == 0
    error_message = "the worker must scale to zero by default"
  }
  assert {
    condition     = google_cloudfunctions2_function.worker.service_config[0].max_instance_count == 3
    error_message = "max instances must cap the worker by default"
  }
  assert {
    condition     = google_cloudfunctions2_function.worker.service_config[0].ingress_settings == "ALLOW_INTERNAL_ONLY"
    error_message = "only internal traffic (Pub/Sub push) may reach the worker"
  }
  assert {
    condition     = length(google_cloud_run_v2_service_iam_member.api_invokers) == 0
    error_message = "nobody may invoke the producer unless listed in api_invoker_members"
  }
}

run "identities_are_least_privilege" {
  command = apply

  assert {
    condition = (
      google_pubsub_topic_iam_member.api_publish.role == "roles/pubsub.publisher" &&
      google_pubsub_topic_iam_member.api_publish.topic == google_pubsub_topic.jobs.id &&
      google_pubsub_topic_iam_member.api_publish.member == google_service_account.api.member
    )
    error_message = "the producer may only publish, and only to the jobs topic"
  }
  assert {
    condition = alltrue([
      for m in [
        google_pubsub_topic_iam_member.api_publish.member,
        google_pubsub_topic_iam_member.dead_letter_publish.member,
        google_pubsub_subscription_iam_member.dead_letter_ack.member,
      ] : m != google_service_account.worker.member
    ])
    error_message = "the worker needs no Pub/Sub role: push delivers and the HTTP status acks"
  }
  assert {
    condition = (
      google_storage_bucket_iam_member.worker_results.role == "roles/storage.objectCreator" &&
      google_storage_bucket_iam_member.worker_results.bucket == google_storage_bucket.results.name
    )
    error_message = "the worker may only create objects, and only in the results bucket"
  }
  assert {
    condition = alltrue([
      for g in google_project_iam_member.firestore :
      g.role == "roles/datastore.user" && strcontains(g.condition[0].expression, "databases/acme-dev-jobs")
    ])
    error_message = "Firestore access must be limited to this stack's database"
  }
  assert {
    condition = (
      google_cloud_run_v2_service_iam_member.push_invokes_worker.name == google_cloudfunctions2_function.worker.name &&
      google_cloud_run_v2_service_iam_member.push_invokes_worker.member == google_service_account.push.member
    )
    error_message = "only the push identity may invoke the worker"
  }
}

run "data_is_encrypted_and_protected_in_production" {
  command = apply

  variables {
    environment         = "prod"
    deletion_protection = true
  }

  assert {
    condition = alltrue([
      google_pubsub_topic.jobs.kms_key_name == google_kms_crypto_key.stack.id,
      google_pubsub_topic.dead_letter.kms_key_name == google_kms_crypto_key.stack.id,
      google_storage_bucket.results.encryption[0].default_kms_key_name == google_kms_crypto_key.stack.id,
      google_firestore_database.jobs.cmek_config[0].kms_key_name == google_kms_crypto_key.stack.id,
    ])
    error_message = "topics, results bucket and status database must use the stack key"
  }
  assert {
    condition     = google_kms_crypto_key.stack.rotation_period == "7776000s"
    error_message = "the stack key must rotate every 90 days"
  }
  assert {
    condition     = google_storage_bucket.results.public_access_prevention == "enforced" && !google_storage_bucket.results.force_destroy
    error_message = "results must never be public, and prod must not destroy them with the bucket"
  }
  assert {
    condition     = google_firestore_database.jobs.delete_protection_state == "DELETE_PROTECTION_ENABLED"
    error_message = "deletion_protection must protect the status database"
  }
}

run "scheduler_enqueues_and_alerts_watch_the_queue" {
  command = plan

  variables {
    alert_email = "oncall@example.com"
  }

  assert {
    condition     = google_cloud_scheduler_job.periodic.time_zone == "Etc/UTC" && google_cloud_scheduler_job.periodic.schedule == "0 3 * * *"
    error_message = "the periodic job must run on a cron schedule in UTC by default"
  }
  assert {
    condition     = jsondecode(base64decode(google_cloud_scheduler_job.periodic.pubsub_target[0].data)).type == "nightly-report"
    error_message = "the scheduler must only enqueue a message, not run the job"
  }
  assert {
    condition     = strcontains(google_monitoring_alert_policy.oldest_unacked.conditions[0].condition_threshold[0].filter, "oldest_unacked_message_age")
    error_message = "an alert must watch the age of the oldest waiting job"
  }
  assert {
    condition     = strcontains(google_monitoring_alert_policy.dead_letters.conditions[0].condition_threshold[0].filter, "acme-dev-jobs-dlq")
    error_message = "an alert must fire when the dead-letter subscription is not empty"
  }
  assert {
    condition     = length(google_monitoring_notification_channel.email) == 1
    error_message = "alert_email must create a notification channel"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project               = "Acme_Corp"
    job_timeout_seconds   = 900
    max_delivery_attempts = 3
    api_invoker_members   = ["allUsers"]
  }

  expect_failures = [var.project, var.job_timeout_seconds, var.max_delivery_attempts, var.api_invoker_members]
}
