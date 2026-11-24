# Runs offline: `terraform test` in stack/ needs no Google Cloud organization.
mock_provider "google" {
  mock_resource "google_folder" {
    defaults = { folder_id = "100000000001", name = "folders/100000000001" }
  }
  mock_resource "google_project" {
    defaults = { number = "111111111111" }
  }
  mock_resource "google_logging_project_bucket_config" {
    defaults = { id = "projects/acme-logging/locations/eu/buckets/acme-org-audit" }
  }
  mock_resource "google_logging_organization_sink" {
    defaults = { writer_identity = "serviceAccount:service-org-123456789@gcp-sa-logging.iam.gserviceaccount.com" }
  }
  mock_resource "google_monitoring_notification_channel" {
    defaults = { name = "projects/acme-logging/notificationChannels/1234567890" }
  }
}

override_resource {
  target = google_folder.this["production"]
  values = { folder_id = "100000000002", name = "folders/100000000002" }
}

variables {
  project              = "acme"
  environment          = "org"
  org_id               = "123456789"
  billing_account      = "012345-6789AB-CDEF01"
  allowed_customer_ids = ["C01abc23d"]
  projects = {
    logging  = { folder = "common", monthly_budget = 50 }
    app-prod = { folder = "production", monthly_budget = 500, services = ["run.googleapis.com"] }
  }
  folder_iam = {
    engineers-prod = { group = "engineers@example.com", folder = "production", roles = ["roles/viewer", "roles/logging.viewer"] }
  }
  budget_alert_emails = ["cloud-costs@example.com"]
}

run "folders_and_projects" {
  command = apply

  assert {
    condition     = toset(keys(google_folder.this)) == toset(["bootstrap", "common", "production", "non-production", "sandbox"])
    error_message = "the five top-level folders must exist"
  }
  assert {
    condition     = alltrue([for f in google_folder.this : f.parent == "organizations/123456789" && f.deletion_protection])
    error_message = "folders must hang from the organization and be protected from deletion"
  }
  assert {
    condition     = google_project.this["app-prod"].folder_id == "100000000002" && google_project.this["app-prod"].project_id == "acme-app-prod"
    error_message = "a project must be created as <project>-<key> in the folder named in its map entry"
  }
  assert {
    condition     = alltrue([for p in google_project.this : !p.auto_create_network && p.billing_account == "012345-6789AB-CDEF01"])
    error_message = "projects must be linked to billing and created without the default network"
  }
  assert {
    condition     = contains(keys(google_project_service.this), "logging/monitoring.googleapis.com") && contains(keys(google_project_service.this), "app-prod/run.googleapis.com")
    error_message = "the logging project needs the monitoring API; listed services must be enabled"
  }
}

run "organization_policies" {
  command = apply

  assert {
    condition     = alltrue([for p in google_org_policy_policy.enforced : p.spec[0].rules[0].enforce == "TRUE" && p.parent == "organizations/123456789"])
    error_message = "boolean constraints must be enforced at the organization"
  }
  assert {
    condition     = length(google_org_policy_policy.enforced) == 4
    error_message = "the four boolean constraints must be set"
  }
  assert {
    condition     = google_org_policy_policy.vm_external_ip.spec[0].rules[0].deny_all == "TRUE"
    error_message = "VM external IPs must be denied"
  }
  assert {
    condition     = google_org_policy_policy.resource_locations.spec[0].rules[0].values[0].allowed_values == tolist(["in:eu-locations"])
    error_message = "resource locations must come from allowed_locations"
  }
  assert {
    condition     = google_org_policy_policy.allowed_member_domains.spec[0].rules[0].values[0].allowed_values == tolist(["C01abc23d"])
    error_message = "IAM members must be restricted to the company's directory"
  }
}

run "audit_logs_flow_to_the_central_bucket" {
  command = apply

  assert {
    condition     = google_logging_organization_sink.audit.include_children && strcontains(google_logging_organization_sink.audit.filter, "cloudaudit.googleapis.com/activity")
    error_message = "the sink must collect audit logs from every folder and project"
  }
  assert {
    condition     = google_logging_organization_sink.audit.destination == "logging.googleapis.com/projects/acme-logging/locations/eu/buckets/acme-org-audit"
    error_message = "the sink must write to the central log bucket"
  }
  assert {
    condition     = google_logging_project_bucket_config.org.project == "acme-logging" && google_logging_project_bucket_config.org.retention_days == 365
    error_message = "the bucket must live in the logging project with the configured retention"
  }
  assert {
    condition     = google_project_iam_member.sink_writer.member == google_logging_organization_sink.audit.writer_identity && endswith(google_project_iam_member.sink_writer.condition[0].expression, "buckets/acme-org-audit\")")
    error_message = "the sink identity may write to the audit bucket only"
  }
  assert {
    condition     = google_organization_iam_audit_config.all_services.service == "allServices" && length(google_organization_iam_audit_config.all_services.audit_log_config) == 1
    error_message = "admin-read audit logs must be on for every service of the organization"
  }
}

run "folder_access_and_budgets" {
  command = apply

  assert {
    condition     = length(google_folder_iam_member.groups) == 2 && google_folder_iam_member.groups["engineers-prod/roles/viewer"].member == "group:engineers@example.com"
    error_message = "each group and role must become one folder binding"
  }
  assert {
    condition     = google_folder_iam_member.groups["engineers-prod/roles/viewer"].folder == "folders/100000000002"
    error_message = "bindings must target the folder named in the map entry"
  }
  assert {
    condition     = length(google_billing_budget.project) == 2 && google_billing_budget.project["app-prod"].amount[0].specified_amount[0].units == "500"
    error_message = "every project needs its own budget"
  }
  assert {
    condition     = toset(google_billing_budget.project["app-prod"].budget_filter[0].projects) == toset(["projects/111111111111"])
    error_message = "a budget must be scoped to its project"
  }
  assert {
    condition     = google_billing_budget.project["app-prod"].all_updates_rule[0].monitoring_notification_channels == tolist(["projects/acme-logging/notificationChannels/1234567890"])
    error_message = "budget alerts must go to the email channels"
  }
}

run "rejects_unknown_folder_and_long_project_id" {
  command = plan

  variables {
    projects = {
      logging                       = { folder = "shared", monthly_budget = 50 }
      a-very-long-project-key-value = { folder = "sandbox", monthly_budget = 10 }
    }
  }

  expect_failures = [var.projects]
}

run "rejects_missing_logging_project_and_bad_customer_id" {
  command = plan

  variables {
    projects = {
      app-prod = { folder = "production", monthly_budget = 500 }
    }
    allowed_customer_ids = ["example.com"]
  }

  expect_failures = [var.logging_project_key, var.allowed_customer_ids]
}
