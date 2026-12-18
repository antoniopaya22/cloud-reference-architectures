# Runs offline: `terraform test` in stack/ needs no Google Cloud project.
mock_provider "google" {
  mock_data "google_client_config" {
    defaults = {
      project = "acme-rag-000000"
      region  = "europe-west1"
    }
  }
  mock_data "google_project" {
    defaults = { number = "000000000000" }
  }
  mock_data "google_storage_project_service_account" {
    defaults = { email_address = "service-000000000000@gs-project-accounts.iam.gserviceaccount.com" }
  }
  # IAM members are validated when the mock is applied.
  mock_resource "google_service_account" {
    defaults = {
      email  = "mock@acme-rag-000000.iam.gserviceaccount.com"
      member = "serviceAccount:mock@acme-rag-000000.iam.gserviceaccount.com"
    }
  }
}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_cloud_run_v2_service.orchestrator.name == "acme-dev-orchestrator"
    error_message = "orchestrator must be <project>-<env>-orchestrator"
  }
  assert {
    condition     = google_cloud_run_v2_job.ingest.name == "acme-dev-ingest"
    error_message = "ingestion job must be <project>-<env>-ingest"
  }
  assert {
    condition     = google_sql_database_instance.main.name == "acme-dev-pg"
    error_message = "vector database must be <project>-<env>-pg"
  }
  assert {
    condition     = startswith(google_storage_bucket.docs.name, "acme-dev-docs-")
    error_message = "documents bucket must be <project>-<env>-docs-<suffix>"
  }
  assert {
    condition = alltrue([
      for id in [google_service_account.orchestrator.account_id, google_service_account.ingest.account_id, google_service_account.workflow.account_id, google_service_account.trigger.account_id] :
      can(regex("^[a-z][-a-z0-9]{4,28}[a-z0-9]$", id))
    ])
    error_message = "service account ids must be valid 6-30 character ids"
  }
}

run "vector_store_is_private_and_iam_authenticated" {
  command = plan

  variables {
    db_high_availability = true
    deletion_protection  = true
  }

  assert {
    condition     = google_sql_database_instance.main.settings[0].ip_configuration[0].ipv4_enabled == false
    error_message = "Cloud SQL must not have a public IP"
  }
  assert {
    condition     = google_sql_database_instance.main.settings[0].ip_configuration[0].ssl_mode == "ENCRYPTED_ONLY" && google_sql_database_instance.main.settings[0].connector_enforcement == "REQUIRED"
    error_message = "Cloud SQL must require TLS through the Cloud SQL connectors"
  }
  assert {
    condition     = contains([for f in google_sql_database_instance.main.settings[0].database_flags : "${f.name}=${f.value}"], "cloudsql.iam_authentication=on")
    error_message = "IAM database authentication must be on"
  }
  assert {
    condition     = alltrue([for u in google_sql_user.workloads : u.type == "CLOUD_IAM_SERVICE_ACCOUNT"]) && length(google_sql_user.workloads) == 2
    error_message = "both workloads must log in as their service accounts, never with a password"
  }
  assert {
    condition     = google_sql_database_instance.main.settings[0].availability_type == "REGIONAL" && google_sql_database_instance.main.deletion_protection
    error_message = "production settings must give a regional, deletion-protected database"
  }
  assert {
    condition     = google_cloud_run_v2_service.orchestrator.template[0].vpc_access[0].egress == "PRIVATE_RANGES_ONLY" && google_cloud_run_v2_job.ingest.template[0].template[0].vpc_access[0].egress == "PRIVATE_RANGES_ONLY"
    error_message = "orchestrator and job must reach the database through Direct VPC egress"
  }
}

run "data_is_encrypted_with_the_stack_key" {
  command = plan

  override_resource {
    target          = google_kms_crypto_key.stack
    override_during = plan
    values          = { id = "projects/acme-rag-000000/locations/europe-west1/keyRings/acme-dev-ai-rag/cryptoKeys/data" }
  }

  assert {
    condition     = google_sql_database_instance.main.encryption_key_name == google_kms_crypto_key.stack.id
    error_message = "the vector database must use the stack key"
  }
  assert {
    condition     = google_storage_bucket.docs.encryption[0].default_kms_key_name == google_kms_crypto_key.stack.id
    error_message = "the documents bucket must use the stack key"
  }
  assert {
    condition     = google_kms_crypto_key.stack.rotation_period == "7776000s"
    error_message = "the stack key must rotate every 90 days"
  }
  assert {
    condition     = google_storage_bucket.docs.public_access_prevention == "enforced" && google_storage_bucket.docs.uniform_bucket_level_access
    error_message = "the documents bucket must never be public"
  }
}

run "identities_are_least_privilege" {
  command = plan

  override_resource {
    target          = google_service_account.orchestrator
    override_during = plan
    values          = { email = "acme-dev-orch@acme-rag-000000.iam.gserviceaccount.com", member = "serviceAccount:acme-dev-orch@acme-rag-000000.iam.gserviceaccount.com" }
  }
  override_resource {
    target          = google_service_account.ingest
    override_during = plan
    values          = { email = "acme-dev-ingest@acme-rag-000000.iam.gserviceaccount.com", member = "serviceAccount:acme-dev-ingest@acme-rag-000000.iam.gserviceaccount.com" }
  }

  override_resource {
    target          = google_project_iam_custom_role.model_invoker
    override_during = plan
    values          = { id = "projects/acme-rag-000000/roles/acme_dev_rag_model_invoker" }
  }

  assert {
    condition     = alltrue([for b in google_project_iam_member.model_invoker : b.role == "projects/acme-rag-000000/roles/acme_dev_rag_model_invoker"])
    error_message = "both workloads call models through the custom role, not roles/aiplatform.user"
  }
  assert {
    condition     = google_project_iam_custom_role.model_invoker.permissions == toset(["aiplatform.endpoints.predict"])
    error_message = "the model role must hold only aiplatform.endpoints.predict"
  }
  assert {
    condition     = google_storage_bucket_iam_member.ingest_reads_docs.member == google_service_account.ingest.member && google_storage_bucket_iam_member.ingest_reads_docs.role == "roles/storage.objectViewer"
    error_message = "only the ingestion identity reads the documents bucket, read-only"
  }
  assert {
    condition = (
      google_project_iam_member.orchestrator_model_armor.member == google_service_account.orchestrator.member &&
      google_project_iam_member.orchestrator_model_armor.role == "roles/modelarmor.user"
    )
    error_message = "the orchestrator may only use (not manage) Model Armor templates"
  }
  assert {
    condition     = alltrue([for b in google_project_iam_member.sql : strcontains(b.condition[0].expression, "instances/acme-dev-pg")])
    error_message = "Cloud SQL roles must be limited to this instance"
  }
  assert {
    condition     = google_sql_user.workloads["orchestrator"].name == "acme-dev-orch@acme-rag-000000.iam"
    error_message = "the orchestrator's database user must be its service account"
  }
  assert {
    condition = !anytrue([
      for b in concat(values(google_project_iam_member.model_invoker), values(google_project_iam_member.sql), [google_project_iam_member.orchestrator_model_armor, google_project_iam_member.orchestrator_traces]) :
      contains(["roles/aiplatform.user", "roles/owner", "roles/editor", "roles/storage.admin"], b.role)
    ])
    error_message = "no broad roles for the workloads"
  }
}

run "guardrails_filter_input_and_output" {
  command = plan

  assert {
    condition     = google_model_armor_template.rag.filter_config[0].pi_and_jailbreak_filter_settings[0].filter_enforcement == "ENABLED"
    error_message = "prompt-injection and jailbreak detection must be on"
  }
  assert {
    condition     = google_model_armor_template.rag.filter_config[0].sdp_settings[0].basic_config[0].filter_enforcement == "ENABLED"
    error_message = "sensitive data detection must be on"
  }
  assert {
    condition     = google_model_armor_template.rag.filter_config[0].malicious_uri_filter_settings[0].filter_enforcement == "ENABLED"
    error_message = "malicious URL detection must be on"
  }
  assert {
    condition     = length(google_model_armor_template.rag.filter_config[0].rai_settings[0].rai_filters) == 4
    error_message = "the four responsible-AI filters must be on"
  }
  assert {
    condition     = google_model_armor_template.rag.template_metadata[0].enforcement_type == "INSPECT_AND_BLOCK"
    error_message = "the template must block, not only inspect"
  }
}

run "prompt_logging_is_opt_in" {
  command = plan

  assert {
    condition     = google_model_armor_template.rag.template_metadata[0].log_sanitize_operations == false
    error_message = "Model Armor must not log inspected text by default"
  }
  assert {
    condition     = one([for e in google_cloud_run_v2_service.orchestrator.template[0].containers[0].env : e.value if e.name == "LOG_PROMPTS"]) == "false"
    error_message = "the orchestrator must not record prompts by default"
  }
  assert {
    condition     = !anytrue([for e in google_cloud_run_v2_service.orchestrator.template[0].containers[0].env : can(regex("(?i)(key|secret|password|token)", e.name))])
    error_message = "no credential may be passed as an environment variable"
  }
}

run "ingestion_is_event_driven_and_orchestrator_is_not_public" {
  command = plan

  variables {
    invoker_members = ["serviceAccount:chat-frontend@acme-rag-000000.iam.gserviceaccount.com"]
  }

  assert {
    condition     = length(google_eventarc_trigger.docs) == 4 && alltrue([for t in google_eventarc_trigger.docs : contains([for m in t.matching_criteria : m.attribute], "bucket")])
    error_message = "the four object events of the documents bucket must start ingestion"
  }
  assert {
    condition     = google_cloud_run_v2_job_iam_member.workflow_runs_ingest.role == "roles/run.jobsExecutorWithOverrides"
    error_message = "the workflow may only run the ingestion job"
  }
  assert {
    condition     = keys(google_cloud_run_v2_service_iam_member.invokers) == ["serviceAccount:chat-frontend@acme-rag-000000.iam.gserviceaccount.com"]
    error_message = "only the listed front end may invoke the orchestrator"
  }
  assert {
    condition     = google_cloud_run_v2_service.orchestrator.invoker_iam_disabled != true
    error_message = "the invoker IAM check must stay on: it is what makes the groups header trustworthy"
  }
}

run "rejects_public_invoker_and_bad_input" {
  command = plan

  variables {
    project         = "Acme_Corp"
    invoker_members = ["allUsers"]
    embedding_dim   = 3072
  }

  expect_failures = [var.project, var.invoker_members, var.embedding_dim]
}
