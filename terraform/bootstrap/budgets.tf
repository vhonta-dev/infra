locals {
  budgets = {
    paid_projects = {
      name     = "vhonta-dev paid projects"
      amount   = "2300"
      projects = []
    }
    platform = {
      name     = "vhonta-dev shared platform"
      amount   = "1700"
      projects = ["projects/${var.project_number}"]
    }
  }
}

import {
  for_each = { for key, id in var.existing_budget_ids : key => id if id != null }
  to       = google_billing_budget.monthly[each.key]
  id       = "billingAccounts/${var.billing_account}/budgets/${each.value}"
}

resource "google_billing_budget" "monthly" {
  for_each = local.budgets

  billing_account = var.billing_account
  display_name    = each.value.name
  ownership_scope = "BILLING_ACCOUNT"
  deletion_policy = "PREVENT"

  budget_filter {
    calendar_period        = "MONTH"
    projects               = each.value.projects
    credit_types_treatment = "INCLUDE_SPECIFIED_CREDITS"
    credit_types           = ["FREE_TIER"]
  }

  amount {
    specified_amount {
      currency_code = "CZK"
      units         = each.value.amount
    }
  }

  dynamic "threshold_rules" {
    for_each = [0.5, 0.75, 0.9, 1]
    content {
      threshold_percent = threshold_rules.value
      spend_basis       = "CURRENT_SPEND"
    }
  }

  threshold_rules {
    threshold_percent = 1
    spend_basis       = "FORECASTED_SPEND"
  }

  # With the default notification rule, billing administrators and costs
  # managers receive the threshold emails.
  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.governance]
}
