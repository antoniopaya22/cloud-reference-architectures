# One monthly budget per subscription. Azure wants a start date on the first of a month; it is taken from
# the first plan and then left alone.
resource "azurerm_consumption_budget_subscription" "this" {
  for_each = var.subscriptions

  name            = "${local.name}-${each.key}"
  subscription_id = "/subscriptions/${local.subscription_ids[each.key]}"
  amount          = each.value.monthly_budget
  time_grain      = "Monthly"

  time_period {
    start_date = formatdate("YYYY-MM-01'T'00:00:00Z", plantimestamp())
  }

  notification {
    enabled        = true
    operator       = "GreaterThan"
    threshold      = 80
    threshold_type = "Actual"
    contact_emails = var.budget_alert_emails
  }

  notification {
    enabled        = true
    operator       = "GreaterThan"
    threshold      = 100
    threshold_type = "Forecasted"
    contact_emails = var.budget_alert_emails
  }

  lifecycle {
    ignore_changes = [time_period]
  }
}
