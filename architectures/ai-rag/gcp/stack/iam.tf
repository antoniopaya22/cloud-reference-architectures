# Four identities, each with only what it uses:
#   orchestrator  query the vectors (SELECT, granted in SQL), call the models, sanitize text, write traces
#   ingest        read the documents bucket, call the embedding model, write the vectors
#   workflow      start the ingestion job with per-document arguments
#   trigger       deliver bucket events to the workflow

resource "google_service_account" "orchestrator" {
  account_id   = "${local.sa_prefix}-orch"
  display_name = "${local.name} RAG orchestrator (Cloud Run)"
}

resource "google_service_account" "ingest" {
  account_id   = "${local.sa_prefix}-ingest"
  display_name = "${local.name} RAG ingestion (Cloud Run job)"
}

resource "google_service_account" "workflow" {
  account_id   = "${local.sa_prefix}-wf"
  display_name = "${local.name} RAG ingestion workflow"
}

resource "google_service_account" "trigger" {
  account_id   = "${local.sa_prefix}-evt"
  display_name = "${local.name} RAG bucket events (Eventarc)"
}

locals {
  orchestrator_member = google_service_account.orchestrator.member
  ingest_member       = google_service_account.ingest.member
  db_resource         = "projects/${local.project_id}/instances/${google_sql_database_instance.main.name}"
}

# --- models ------------------------------------------------------------------
# Calling a Vertex AI publisher model (generateContent, embedContent, predict) needs one permission,
# aiplatform.endpoints.predict, checked on the project: IAM cannot narrow it to one model. A custom role
# with that permission alone is far narrower than roles/aiplatform.user (which can also create and delete
# endpoints, datasets, pipelines …). Which models the project may call is a Model Garden organisation
# policy, outside this stack (see README).
resource "google_project_iam_custom_role" "model_invoker" {
  role_id     = "${replace(local.name, "-", "_")}_rag_model_invoker"
  title       = "${local.name} RAG model invoker"
  description = "Call Vertex AI publisher models (predict / generateContent / embedContent) and nothing else."
  permissions = ["aiplatform.endpoints.predict"]
}

resource "google_project_iam_member" "model_invoker" {
  for_each = {
    orchestrator = local.orchestrator_member
    ingest       = local.ingest_member
  }

  project = local.project_id
  role    = google_project_iam_custom_role.model_invoker.id
  member  = each.value
}

# --- guardrails and traces (orchestrator only) -------------------------------
# Model Armor has no per-template IAM resource in the provider; roles/modelarmor.user only lets the
# orchestrator sanitize text with templates, not create or change them.
resource "google_project_iam_member" "orchestrator_model_armor" {
  project = local.project_id
  role    = "roles/modelarmor.user"
  member  = local.orchestrator_member
}

resource "google_project_iam_member" "orchestrator_traces" {
  project = local.project_id
  role    = "roles/cloudtrace.agent"
  member  = local.orchestrator_member
}

# --- database (both workloads) ----------------------------------------------
# Cloud SQL roles are project-level; the condition narrows them to this instance. Table privileges
# (SELECT for the orchestrator, write for ingestion) are PostgreSQL grants in src/db/schema.sql.
resource "google_project_iam_member" "sql" {
  for_each = {
    for pair in setproduct(["orchestrator", "ingest"], ["roles/cloudsql.client", "roles/cloudsql.instanceUser"]) :
    "${pair[0]}-${pair[1]}" => { member = pair[0] == "orchestrator" ? local.orchestrator_member : local.ingest_member, role = pair[1] }
  }

  project = local.project_id
  role    = each.value.role
  member  = each.value.member

  condition {
    title      = "only-${google_sql_database_instance.main.name}"
    expression = "resource.name == \"${local.db_resource}\" && resource.type == \"sqladmin.googleapis.com/Instance\""
  }
}

# --- documents (ingestion only) ----------------------------------------------

resource "google_storage_bucket_iam_member" "ingest_reads_docs" {
  bucket = google_storage_bucket.docs.name
  role   = "roles/storage.objectViewer"
  member = local.ingest_member
}

# --- event path: bucket -> Eventarc -> workflow -> job ------------------------

# The workflow may start this job with per-document arguments, nothing else.
resource "google_cloud_run_v2_job_iam_member" "workflow_runs_ingest" {
  name     = google_cloud_run_v2_job.ingest.name
  location = google_cloud_run_v2_job.ingest.location
  role     = "roles/run.jobsExecutorWithOverrides"
  member   = google_service_account.workflow.member
}

resource "google_project_iam_member" "workflow_logs" {
  project = local.project_id
  role    = "roles/logging.logWriter"
  member  = google_service_account.workflow.member
}

# Workflows has no per-workflow IAM resource in the provider: invoker is project-wide.
resource "google_project_iam_member" "trigger" {
  for_each = toset(["roles/eventarc.eventReceiver", "roles/workflows.invoker"])

  project = local.project_id
  role    = each.value
  member  = google_service_account.trigger.member
}

# Cloud Storage publishes bucket events to Pub/Sub through its service agent.
resource "google_project_iam_member" "storage_agent_publishes" {
  project = local.project_id
  role    = "roles/pubsub.publisher"
  member  = "serviceAccount:${data.google_storage_project_service_account.this.email_address}"
}
