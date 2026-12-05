# Alert-only budget: emails the billing account admins/users at 50%, 90% and 100% of USD 1.
# A budget ALERTS; it does NOT cap or stop spending (Cloud Billing docs, fetched 2026-12-06:
# "Setting an alerts-only budget doesn't automatically cap Google Cloud ... usage or spending").
data "google_project" "this" {
  project_id = var.project_id
}

resource "google_billing_budget" "project" {
  billing_account = var.billing_account
  display_name    = "lhm-portfolio USD ${var.budget_amount_usd}"

  budget_filter {
    projects               = ["projects/${data.google_project.this.number}"]
    credit_types_treatment = "INCLUDE_ALL_CREDITS"
  }

  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(var.budget_amount_usd)
    }
  }

  dynamic "threshold_rules" {
    for_each = [0.5, 0.9, 1.0]
    content {
      threshold_percent = threshold_rules.value
      spend_basis       = "CURRENT_SPEND"
    }
  }
  # No all_updates_rule block: alerts then go to the default recipients (billing account admins and users).
}
