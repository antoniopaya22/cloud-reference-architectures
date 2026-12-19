# Runs offline: `terraform test` in stack/ needs no Google Cloud project.
mock_provider "google" {
  mock_data "google_client_config" {
    defaults = { project = "acme-hooks-000000" }
  }
  mock_data "google_project" {
    defaults = { number = "000000000000" }
  }
  mock_data "google_storage_project_service_account" {
    defaults = { email_address = "service-000000000000@gs-project-accounts.iam.gserviceaccount.com" }
  }
  # Resources whose id or name another resource validates when the mock is applied.
  mock_resource "google_service_account" {
    defaults = {
      name   = "projects/acme-hooks-000000/serviceAccounts/mock@acme-hooks-000000.iam.gserviceaccount.com"
      member = "serviceAccount:mock@acme-hooks-000000.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_kms_crypto_key" {
    defaults = { id = "projects/acme-hooks-000000/locations/europe-west1/keyRings/acme-dev-webhooks/cryptoKeys/data" }
  }
}

mock_provider "random" {}

variables {
  project           = "acme"
  environment       = "dev"
  webhook_providers = ["stripe", "github"]
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_cloud_run_v2_service.receiver.name == "acme-dev-receiver" && google_cloudfunctions2_function.processor.name == "acme-dev-processor"
    error_message = "receiver and processor must be <project>-<env>-receiver and <project>-<env>-processor"
  }
  assert {
    condition     = google_firestore_database.inbox.name == "acme-dev-inbox"
    error_message = "the inbox database must be <project>-<env>-inbox"
  }
  assert {
    condition = (
      google_pubsub_topic.webhooks.name == "acme-dev-webhooks" &&
      google_pubsub_topic.dlq.name == "acme-dev-webhooks-dlq" &&
      google_pubsub_subscription.processor.name == "acme-dev-processor"
    )
    error_message = "topic, dead-letter topic and subscription must follow <project>-<env>-<piece>"
  }
  assert {
    condition     = toset([for s in values(google_secret_manager_secret.signing) : s.secret_id]) == toset(["acme-dev-webhook-stripe", "acme-dev-webhook-github"])
    error_message = "each provider gets one secret named <project>-<env>-webhook-<provider>"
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
      for sa in [google_service_account.receiver, google_service_account.processor, google_service_account.push, google_service_account.build] :
      can(regex("^[a-z][-a-z0-9]{4,28}[a-z0-9]$", sa.account_id))
    ])
    error_message = "service account ids must be 6-30 characters"
  }
}

run "failures_end_in_a_dead_letter_queue_with_an_alert" {
  command = apply

  assert {
    condition     = google_pubsub_subscription.processor.dead_letter_policy[0].dead_letter_topic == google_pubsub_topic.dlq.id
    error_message = "the processor subscription must dead-letter into the stack's DLQ topic"
  }
  assert {
    condition     = google_pubsub_subscription.processor.dead_letter_policy[0].max_delivery_attempts == 5
    error_message = "a message must be dead-lettered after 5 delivery attempts by default"
  }
  assert {
    condition     = google_pubsub_subscription.dlq_hold.topic == google_pubsub_topic.dlq.id && google_pubsub_subscription.dlq_hold.message_retention_duration == "604800s"
    error_message = "dead letters must be held by a subscription for seven days"
  }
  assert {
    condition     = strcontains(google_monitoring_alert_policy.dlq.conditions[0].condition_threshold[0].filter, "acme-dev-webhooks-dlq-hold") && google_monitoring_alert_policy.dlq.conditions[0].condition_threshold[0].threshold_value == 0
    error_message = "a single dead-lettered message must raise the alert"
  }
  assert {
    condition     = google_pubsub_subscription.processor.retry_policy[0].minimum_backoff == "10s" && google_pubsub_subscription.processor.ack_deadline_seconds == google_cloudfunctions2_function.processor.service_config[0].timeout_seconds
    error_message = "redeliveries must back off and the ack deadline must match the processor timeout"
  }
}

run "processor_is_private_and_reached_by_authenticated_push" {
  command = apply

  assert {
    condition     = google_cloudfunctions2_function.processor.service_config[0].ingress_settings == "ALLOW_INTERNAL_ONLY"
    error_message = "the processor must only accept internal traffic (Pub/Sub push)"
  }
  assert {
    condition     = google_pubsub_subscription.processor.push_config[0].oidc_token[0].service_account_email == google_service_account.push.email
    error_message = "Pub/Sub must authenticate to the processor with the push identity"
  }
  assert {
    condition = (
      google_cloud_run_v2_service_iam_member.push_invokes_processor.name == google_cloudfunctions2_function.processor.name &&
      google_cloud_run_v2_service_iam_member.push_invokes_processor.member == google_service_account.push.member &&
      google_service_account.push.email != google_service_account.processor.email
    )
    error_message = "the push identity may invoke only the processor and is not its runtime identity"
  }
  assert {
    condition     = google_cloudfunctions2_function.processor.service_config[0].max_instance_request_concurrency == 1 && google_cloudfunctions2_function.processor.service_config[0].max_instance_count == 3
    error_message = "the processor must handle one event per instance and be capped (the outbound rate limit)"
  }
}

run "only_the_receiver_reads_signing_secrets" {
  command = apply

  assert {
    condition = (
      toset(keys(google_secret_manager_secret_iam_member.receiver_reads_signing_secret)) == toset(["stripe", "github"]) &&
      alltrue([for p, m in google_secret_manager_secret_iam_member.receiver_reads_signing_secret :
        m.secret_id == google_secret_manager_secret.signing[p].id &&
        m.member == google_service_account.receiver.member &&
      m.role == "roles/secretmanager.secretAccessor"])
    )
    error_message = "the receiver must get accessor on each signing secret, one binding per secret"
  }
  assert {
    condition     = length(google_cloudfunctions2_function.processor.service_config[0].secret_environment_variables) == 0 && !strcontains(jsonencode(google_cloudfunctions2_function.processor.service_config[0].environment_variables), "secrets/")
    error_message = "the processor must not get any signing secret"
  }
  assert {
    condition     = google_pubsub_topic_iam_member.receiver_publishes.topic == google_pubsub_topic.webhooks.id && google_pubsub_topic_iam_member.receiver_publishes.role == "roles/pubsub.publisher"
    error_message = "the receiver may only publish, and only to the webhooks topic"
  }
  assert {
    condition = alltrue([for m in values(google_project_iam_member.inbox_users) :
      m.role == "roles/datastore.user" && strcontains(m.condition[0].expression, "/databases/acme-dev-inbox\"")
    ])
    error_message = "receiver and processor may use only the inbox database"
  }
  assert {
    condition     = alltrue([for v in values(google_secret_manager_secret_version.signing) : tostring(v.secret_data_wo_version) == "1" && v.deletion_policy == "DISABLE"])
    error_message = "the first signing secret is written with the write-only argument and a replaced version is only disabled"
  }
}

run "data_is_encrypted_with_the_stack_key" {
  command = apply

  assert {
    condition = (
      google_pubsub_topic.webhooks.kms_key_name == google_kms_crypto_key.stack.id &&
      google_pubsub_topic.dlq.kms_key_name == google_kms_crypto_key.stack.id &&
      google_firestore_database.inbox.cmek_config[0].kms_key_name == google_kms_crypto_key.stack.id &&
      google_storage_bucket.source.encryption[0].default_kms_key_name == google_kms_crypto_key.stack.id
    )
    error_message = "topics, the inbox and the source bucket must use the stack key"
  }
  assert {
    condition = alltrue([for s in values(google_secret_manager_secret.signing) :
      s.replication[0].user_managed[0].replicas[0].customer_managed_encryption[0].kms_key_name == google_kms_crypto_key.stack.id &&
      s.replication[0].user_managed[0].replicas[0].location == "europe-west1"
    ])
    error_message = "signing secrets must stay in the stack's region, encrypted with the stack key"
  }
  assert {
    condition     = google_kms_crypto_key.stack.rotation_period == "7776000s"
    error_message = "the stack key must rotate every 90 days"
  }
  assert {
    condition     = google_pubsub_topic.webhooks.message_storage_policy[0].allowed_persistence_regions == toset(["europe-west1"])
    error_message = "messages must stay in the stack's region"
  }
}

run "inbox_expires_and_receiver_is_bounded" {
  command = plan

  assert {
    condition     = google_firestore_field.expires_at.field == "expires_at" && length(google_firestore_field.expires_at.ttl_config) == 1 && google_firestore_field.expires_at.collection == "events"
    error_message = "the inbox must have a TTL policy on expires_at"
  }
  assert {
    condition     = google_firestore_database.inbox.point_in_time_recovery_enablement == "POINT_IN_TIME_RECOVERY_ENABLED" && google_firestore_database.inbox.delete_protection_state == "DELETE_PROTECTION_DISABLED"
    error_message = "the inbox must be recoverable; dev keeps it deletable"
  }
  assert {
    condition     = google_cloud_run_v2_service.receiver.template[0].scaling[0].max_instance_count == 5 && google_cloud_run_v2_service.receiver.template[0].scaling[0].min_instance_count == 0
    error_message = "the receiver must scale to zero in dev and be capped"
  }
  assert {
    condition     = google_cloud_run_v2_service_iam_member.receiver_public.member == "allUsers" && google_cloud_run_v2_service.receiver.ingress == "INGRESS_TRAFFIC_ALL"
    error_message = "providers must be able to reach the receiver (the signature authenticates them)"
  }
  assert {
    condition     = jsondecode([for e in google_cloud_run_v2_service.receiver.template[0].containers[0].env : e.value if e.name == "SIGNATURE_TOLERANCE_SECONDS"][0]) == 300 && [for e in google_cloud_run_v2_service.receiver.template[0].containers[0].env : e.value if e.name == "INBOX_RETENTION_DAYS"][0] == "7"
    error_message = "the receiver must get the timestamp window and the inbox retention"
  }
}

run "production_protections" {
  command = plan

  variables {
    environment            = "prod"
    deletion_protection    = true
    receiver_min_instances = 1
    max_delivery_attempts  = 10
    inbox_retention_days   = 30
  }

  assert {
    condition     = google_firestore_database.inbox.delete_protection_state == "DELETE_PROTECTION_ENABLED" && google_cloud_run_v2_service.receiver.deletion_protection
    error_message = "deletion_protection must protect the inbox and the receiver"
  }
  assert {
    condition     = google_cloud_run_v2_service.receiver.template[0].scaling[0].min_instance_count == 1 && google_pubsub_subscription.processor.dead_letter_policy[0].max_delivery_attempts == 10
    error_message = "prod keeps a warm receiver and retries longer before dead-lettering"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project               = "Acme_Corp"
    webhook_providers     = ["Stripe"]
    max_delivery_attempts = 3
    target_url            = "http://insecure.example.com"
  }

  expect_failures = [var.project, var.webhook_providers, var.max_delivery_attempts, var.target_url]
}

run "rejects_no_providers" {
  command = plan

  variables {
    webhook_providers = []
  }

  expect_failures = [var.webhook_providers]
}
