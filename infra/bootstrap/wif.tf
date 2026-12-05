# GitHub Actions OIDC -> Google STS -> short-lived service-account token. No JSON keys exist.
# Robust to GitHub's two `sub` formats: classic `repo:OWNER/REPO:environment:gcp` and the newer form with IDs
# `repo:OWNER@OWNER_ID/REPO@REPO_ID:environment:gcp` (seen on this repo, run 47558894185). Nothing compares the
# whole sub string: identity is pinned by the numeric repository_id + repository_owner_id claims (rename-proof),
# and only the sub's suffix (identical in both formats) plus `ref` decide the role. Only claims present in every
# token are referenced (PR tokens carry no `environment` claim).
locals {
  ci_role = join("", [
    "(assertion.sub.endsWith(':environment:gcp') && assertion.ref == 'refs/heads/main') ? 'deploy' : ",
    "(assertion.sub.endsWith(':pull_request') ? 'plan' : 'none')",
  ])
}

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github"
  display_name              = "GitHub Actions"
  depends_on                = [google_project_service.enabled]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-oidc"
  display_name                       = "GitHub OIDC (one repo)"
  attribute_mapping = {
    "google.subject"          = "assertion.sub"
    "attribute.repository_id" = "assertion.repository_id"
    "attribute.owner_id"      = "assertion.repository_owner_id"
    "attribute.ref"           = "assertion.ref"
    "attribute.event_name"    = "assertion.event_name"
    "attribute.ci_role"       = local.ci_role # deploy | plan | none
  }
  # Tokens from any other repository or owner, or that are neither a main-branch `gcp` environment job nor a
  # pull-request job, are rejected at the pool. Fork PRs get no OIDC token at all.
  attribute_condition = join(" && ", [
    "assertion.repository_id == '${var.github_repository_id}'",
    "assertion.repository_owner_id == '${var.github_repository_owner_id}'",
    "(${local.ci_role}) != 'none'",
  ])
  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "deploy_wif" {
  service_account_id = google_service_account.deploy.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.ci_role/deploy"
}

resource "google_service_account_iam_member" "plan_wif" {
  service_account_id = google_service_account.plan.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.ci_role/plan"
}
