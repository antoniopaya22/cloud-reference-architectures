locals {
  project_ids = { for k, p in var.projects : k => coalesce(p.project_id, "${var.project}-${k}") }

  # The logging project also hosts the budget alert channels.
  project_services = merge([
    for k, p in var.projects : {
      for s in distinct(concat(p.services, k == var.logging_project_key ? ["logging.googleapis.com", "monitoring.googleapis.com"] : [])) :
      "${k}/${s}" => { project = k, service = s }
    }
  ]...)

  logging_project_id = google_project.this[var.logging_project_key].project_id
}

resource "google_project" "this" {
  for_each = var.projects

  name                = "${var.project}-${each.key}"
  project_id          = local.project_ids[each.key]
  folder_id           = google_folder.this[each.value.folder].folder_id
  billing_account     = var.billing_account
  auto_create_network = false
  deletion_policy     = "PREVENT"

  # checkov:skip=CKV2_GCP_5:Audit logging for allServices is configured once at the organization (logging.tf, google_organization_iam_audit_config) and inherited by every project.
}

resource "google_project_service" "this" {
  for_each = local.project_services

  project            = google_project.this[each.value.project].project_id
  service            = each.value.service
  disable_on_destroy = false
}
