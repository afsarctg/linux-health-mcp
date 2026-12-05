# GitHub Actions OIDC -> Google STS -> short-lived service-account token. No JSON keys exist.
locals {
  sub_deploy = "repo:${var.github_repository}:environment:gcp" # jobs in environment `gcp` (deploy branch policy: main)
  sub_plan   = "repo:${var.github_repository}:pull_request"    # same-repo PR jobs (fork PRs get no OIDC token)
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
    "google.subject"             = "assertion.sub"
    "attribute.repository"       = "assertion.repository"
    "attribute.repository_owner" = "assertion.repository_owner_id"
    "attribute.ref"              = "assertion.ref"
    "attribute.environment"      = "assertion.environment"
  }
  # Tokens from any other repository, owner, environment or event are rejected at the pool.
  attribute_condition = join(" && ", [
    "assertion.repository == '${var.github_repository}'",
    "assertion.repository_owner_id == '${var.github_repository_owner_id}'",
    # deploy: environment gcp AND the run's ref is main (both claims are in GitHub's documented environment token
    # example); plan: same-repo pull requests.
    "((assertion.sub == '${local.sub_deploy}' && assertion.ref == 'refs/heads/main') || assertion.sub == '${local.sub_plan}')",
  ])
  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "deploy_wif" {
  service_account_id = google_service_account.deploy.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/${local.sub_deploy}"
}

resource "google_service_account_iam_member" "plan_wif" {
  service_account_id = google_service_account.plan.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/${local.sub_plan}"
}
