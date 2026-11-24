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

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_cloudfunctions2_function.api.name == "acme-dev-api"
    error_message = "function name must be <project>-<env>-api"
  }
  assert {
    condition     = google_firestore_database.items.name == "acme-dev-items"
    error_message = "database name must be <project>-<env>-items"
  }
  assert {
    condition     = google_service_account.api.account_id == "acme-dev-api"
    error_message = "runtime service account must be <project>-<env>-api"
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
      for id in [google_service_account.api.account_id, google_service_account.build.account_id] :
      can(regex("^[a-z][-a-z0-9]{4,28}[a-z0-9]$", id))
    ])
    error_message = "service account ids must be 6-30 characters"
  }
}

run "database_is_native_recoverable_and_encrypted" {
  command = plan

  assert {
    condition     = google_firestore_database.items.type == "FIRESTORE_NATIVE"
    error_message = "database must be Firestore Native mode"
  }
  assert {
    condition     = google_firestore_database.items.point_in_time_recovery_enablement == "POINT_IN_TIME_RECOVERY_ENABLED"
    error_message = "point-in-time recovery must be on"
  }
  assert {
    condition     = google_firestore_database.items.delete_protection_state == "DELETE_PROTECTION_DISABLED"
    error_message = "dev keeps the database deletable"
  }
  assert {
    condition     = length(google_firestore_database.items.cmek_config) == 1
    error_message = "database must be encrypted with the stack key"
  }
}

run "function_is_bounded" {
  command = plan

  assert {
    condition     = google_cloudfunctions2_function.api.service_config[0].max_instance_count == 5
    error_message = "max instances must cap the function by default"
  }
  assert {
    condition     = google_cloudfunctions2_function.api.service_config[0].min_instance_count == 0
    error_message = "the function must scale to zero"
  }
  assert {
    condition     = google_cloudfunctions2_function.api.build_config[0].runtime == "python313"
    error_message = "function should run Python 3.13"
  }
}

run "runtime_identity_is_least_privilege" {
  command = plan

  assert {
    condition     = google_project_iam_member.api_firestore.role == "roles/datastore.user"
    error_message = "the runtime identity only gets roles/datastore.user"
  }
  assert {
    condition     = strcontains(google_project_iam_member.api_firestore.condition[0].expression, "databases/acme-dev-items")
    error_message = "the grant must be limited to this stack's database"
  }
}

run "key_rotates" {
  command = plan

  assert {
    condition     = google_kms_crypto_key.stack.rotation_period == "7776000s"
    error_message = "the stack key must rotate every 90 days"
  }
  assert {
    condition     = google_storage_bucket.source.public_access_prevention == "enforced"
    error_message = "the source bucket must never be public"
  }
}

run "production_protections" {
  command = plan

  variables {
    environment         = "prod"
    deletion_protection = true
  }

  assert {
    condition     = google_firestore_database.items.delete_protection_state == "DELETE_PROTECTION_ENABLED"
    error_message = "deletion_protection must protect the database"
  }
}

run "rejects_bad_project_name" {
  command = plan

  variables {
    project = "Acme_Corp"
  }

  expect_failures = [var.project]
}
