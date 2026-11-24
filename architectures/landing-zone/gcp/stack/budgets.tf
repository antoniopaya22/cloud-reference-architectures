# Budget alerts by email: one Cloud Monitoring channel per address, in the logging project.
resource "google_monitoring_notification_channel" "budget" {
  for_each = toset(var.budget_alert_emails)

  project      = local.logging_project_id
  display_name = "Budget alerts: ${each.value}"
  type         = "email"
  labels = {
    email_address = each.value
  }

  depends_on = [google_project_service.this]
}

resource "google_billing_budget" "project" {
  for_each = var.projects

  billing_account = var.billing_account
  display_name    = "${var.project}-${each.key}"

  budget_filter {
    projects        = ["projects/${google_project.this[each.key].number}"]
    calendar_period = "MONTH"
  }

  amount {
    specified_amount {
      currency_code = var.budget_currency
      units         = tostring(each.value.monthly_budget)
    }
  }

  threshold_rules {
    threshold_percent = 0.8
    spend_basis       = "CURRENT_SPEND"
  }

  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  all_updates_rule {
    monitoring_notification_channels = [for c in google_monitoring_notification_channel.budget : c.name]
    disable_default_iam_recipients   = false # billing administrators keep getting the emails too
  }
}
