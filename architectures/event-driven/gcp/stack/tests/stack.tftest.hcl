# Runs offline: `terraform test` in stack/ needs no Google Cloud project.
mock_provider "google" {
  mock_data "google_client_config" {
    defaults = { project = "acme-events-000000" }
  }
  mock_data "google_project" {
    defaults = { number = "000000000000" }
  }
  mock_data "google_storage_project_service_account" {
    defaults = { email_address = "service-000000000000@gs-project-accounts.iam.gserviceaccount.com" }
  }
  mock_data "google_bigquery_default_service_account" {
    defaults = { email = "bq-000000000000@bigquery-encryption.iam.gserviceaccount.com" }
  }
  # Resources whose id or name another resource validates when the mock is applied.
  mock_resource "google_compute_network" {
    defaults = { id = "projects/acme-events-000000/global/networks/acme-dev-vpc" }
  }
  mock_resource "google_service_account" {
    defaults = { name = "projects/acme-events-000000/serviceAccounts/mock@acme-events-000000.iam.gserviceaccount.com" }
  }
  mock_resource "google_kms_crypto_key" {
    defaults = { id = "projects/acme-events-000000/locations/europe-west1/keyRings/acme-dev-event-driven/cryptoKeys/data" }
  }
}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_cloudfunctions2_function.orders.name == "acme-dev-orders"
    error_message = "orders function must be <project>-<env>-orders"
  }
  assert {
    condition     = google_cloud_run_v2_job.relay.name == "acme-dev-relay"
    error_message = "relay job must be <project>-<env>-relay"
  }
  assert {
    condition     = google_pubsub_topic.orders.name == "acme-dev-orders"
    error_message = "topic must be <project>-<env>-orders"
  }
  assert {
    condition = (
      google_pubsub_subscription.push["billing"].name == "acme-dev-billing" &&
      google_pubsub_subscription.push["notifications"].name == "acme-dev-notifications" &&
      google_pubsub_subscription.analytics.name == "acme-dev-analytics"
    )
    error_message = "each consumer's subscription must be <project>-<env>-<consumer>"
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
      for id in concat(
        [for sa in [google_service_account.orders, google_service_account.relay, google_service_account.relay_scheduler, google_service_account.analytics, google_service_account.build] : sa.account_id],
        [for sa in values(google_service_account.consumer) : sa.account_id],
        [for sa in values(google_service_account.push) : sa.account_id],
      ) : can(regex("^[a-z][-a-z0-9]{4,28}[a-z0-9]$", id))
    ])
    error_message = "service account ids must be 6-30 characters"
  }
}

run "each_consumer_has_its_own_subscription_and_dead_letter_queue" {
  command = apply

  assert {
    condition = alltrue([
      for c in ["billing", "notifications"] :
      google_pubsub_subscription.push[c].dead_letter_policy[0].dead_letter_topic == google_pubsub_topic.dlq[c].id
    ]) && google_pubsub_subscription.analytics.dead_letter_policy[0].dead_letter_topic == google_pubsub_topic.dlq["analytics"].id
    error_message = "every consumer must dead-letter into its own topic"
  }
  assert {
    condition     = length(google_pubsub_subscription.dlq_hold) == 3 && length(google_monitoring_alert_policy.dlq) == 3
    error_message = "every dead-letter topic needs a subscription that holds messages and an alert"
  }
  assert {
    condition     = alltrue([for s in values(google_pubsub_subscription.push) : s.enable_message_ordering && s.dead_letter_policy[0].max_delivery_attempts == 5])
    error_message = "push subscriptions must keep per-order ordering and give up after 5 attempts"
  }
  assert {
    condition     = google_pubsub_subscription.push["billing"].push_config[0].oidc_token[0].service_account_email == google_service_account.push["billing"].email
    error_message = "Pub/Sub must authenticate to the consumer with the push identity"
  }
}

run "events_are_validated_against_a_versioned_schema" {
  command = plan

  assert {
    condition     = google_pubsub_schema.order_event.type == "AVRO" && google_pubsub_topic.orders.schema_settings[0].encoding == "JSON"
    error_message = "the topic must validate JSON messages against the Avro schema"
  }
  assert {
    condition     = [for f in jsondecode(google_pubsub_schema.order_event.definition).fields : f.name] == ["id", "type", "version", "source", "occurred_at", "key", "data"]
    error_message = "the schema must be the shared envelope"
  }
  assert {
    condition     = google_pubsub_subscription.analytics.bigquery_config[0].use_topic_schema && google_pubsub_subscription.analytics.bigquery_config[0].write_metadata
    error_message = "the analytics subscription must write with the topic schema and the metadata columns"
  }
  assert {
    condition     = google_bigquery_table.events.time_partitioning[0].field == "publish_time" && google_bigquery_table.events.require_partition_filter
    error_message = "the analytics table must be partitioned by publish time and require a partition filter"
  }
}

run "data_is_encrypted_with_the_stack_key" {
  command = apply

  assert {
    condition = alltrue(concat(
      [google_pubsub_topic.orders.kms_key_name == google_kms_crypto_key.stack.id],
      [for t in values(google_pubsub_topic.dlq) : t.kms_key_name == google_kms_crypto_key.stack.id],
    ))
    error_message = "the topic and every dead-letter topic must use the stack key"
  }
  assert {
    condition = (
      google_sql_database_instance.main.encryption_key_name == google_kms_crypto_key.stack.id &&
      google_bigquery_dataset.analytics.default_encryption_configuration[0].kms_key_name == google_kms_crypto_key.stack.id &&
      google_bigquery_table.events.encryption_configuration[0].kms_key_name == google_kms_crypto_key.stack.id &&
      alltrue([for d in values(google_firestore_database.consumer) : d.cmek_config[0].kms_key_name == google_kms_crypto_key.stack.id])
    )
    error_message = "the database, the analytics table and the consumer stores must use the stack key"
  }
  assert {
    condition     = google_kms_crypto_key.stack.rotation_period == "7776000s"
    error_message = "the stack key must rotate every 90 days"
  }
  assert {
    condition     = google_pubsub_topic.orders.message_storage_policy[0].allowed_persistence_regions == toset(["europe-west1"])
    error_message = "messages must stay in the stack's region"
  }
}

run "identities_are_least_privilege" {
  command = apply

  assert {
    condition     = google_pubsub_topic_iam_member.relay_publishes.topic == google_pubsub_topic.orders.id && google_pubsub_topic_iam_member.relay_publishes.role == "roles/pubsub.publisher"
    error_message = "the relay may only publish, and only to the orders topic"
  }
  assert {
    condition = alltrue([
      for c in ["billing", "notifications"] :
      google_cloud_run_v2_service_iam_member.push_invokes_consumer[c].name == google_cloudfunctions2_function.consumer[c].name &&
      google_cloud_run_v2_service_iam_member.push_invokes_consumer[c].member == "serviceAccount:${google_service_account.push[c].email}" &&
      google_service_account.push[c].email != google_service_account.consumer[c].email
    ])
    error_message = "each push identity may invoke only its own consumer and is not its runtime identity"
  }
  assert {
    condition = alltrue([
      for c in ["billing", "notifications"] :
      strcontains(google_project_iam_member.consumer_firestore[c].condition[0].expression, "/databases/acme-dev-${c}\"")
    ])
    error_message = "each consumer may only use its own Firestore database"
  }
  assert {
    condition     = alltrue([for m in values(google_project_iam_member.db_login) : strcontains(m.condition[0].expression, "/instances/acme-dev-pg\"")])
    error_message = "Cloud SQL roles must be conditioned on this instance"
  }
  assert {
    condition     = toset([for m in values(google_project_iam_member.db_login) : m.role]) == toset(["roles/cloudsql.client", "roles/cloudsql.instanceUser"])
    error_message = "the orders function and the relay get only the two Cloud SQL login roles"
  }
}

run "nothing_is_reachable_without_identity" {
  command = plan

  assert {
    condition     = google_sql_database_instance.main.settings[0].ip_configuration[0].ipv4_enabled == false && google_sql_database_instance.main.settings[0].ip_configuration[0].ssl_mode == "ENCRYPTED_ONLY"
    error_message = "Cloud SQL must be private and TLS-only"
  }
  assert {
    condition     = alltrue([for u in values(google_sql_user.app) : u.type == "CLOUD_IAM_SERVICE_ACCOUNT"])
    error_message = "the orders function and the relay must log in with IAM, not a password"
  }
  assert {
    condition     = alltrue([for f in values(google_cloudfunctions2_function.consumer) : f.service_config[0].ingress_settings == "ALLOW_INTERNAL_ONLY"])
    error_message = "consumers must only accept internal traffic (Pub/Sub push)"
  }
  assert {
    condition     = length(google_cloud_run_v2_service_iam_member.orders_invokers) == 0
    error_message = "nobody may call the orders function unless listed in orders_invokers"
  }
  assert {
    condition     = length(google_cloudfunctions2_function.consumer["notifications"].service_config[0].secret_environment_variables) == 0
    error_message = "without email_sender the notifications consumer must not mount the API key secret"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project               = "Acme_Corp"
    orders_invokers       = ["allUsers"]
    max_delivery_attempts = 3
  }

  expect_failures = [var.project, var.orders_invokers, var.max_delivery_attempts]
}
