#!/usr/bin/env bash
# One-time bootstrap, run LOCALLY by the project owner (never from CI). Order matters: the budget exists before any
# other resource. Usage:
#   GCP_BILLING_ACCOUNT=<id> ./infra/bootstrap/bootstrap.sh [project-id]   (default: lhm-portfolio-<random>)
set -euo pipefail
cd "$(dirname "$0")"
BA="${GCP_BILLING_ACCOUNT:?set GCP_BILLING_ACCOUNT}"
P="${1:-lhm-portfolio-$(python3 -c 'import secrets; print(secrets.token_hex(3))')}"
TF="${TERRAFORM:-terraform}"
export CLOUDSDK_CORE_PROJECT="$P" TF_VAR_project_id="$P" TF_VAR_billing_account="$BA"

gcloud projects describe "$P" >/dev/null 2>&1 || gcloud projects create "$P" --name="lhm portfolio" --quiet
gcloud billing projects link "$P" --billing-account="$BA" --quiet
gcloud services enable billingbudgets.googleapis.com cloudresourcemanager.googleapis.com --project="$P" --quiet
GOOGLE_OAUTH_ACCESS_TOKEN="$(gcloud auth print-access-token)"
export GOOGLE_OAUTH_ACCESS_TOKEN

printf 'terraform {\n  backend "local" {}\n}\n' > backend_override.tf # the state bucket does not exist yet
"$TF" init -input=false
"$TF" apply -input=false -auto-approve -target=google_billing_budget.project # 1. budget first
"$TF" apply -input=false -auto-approve                                       # 2. everything else
rm backend_override.tf
"$TF" init -input=false -migrate-state -force-copy -backend-config="bucket=${P}-tfstate" # 3. state into the bucket
echo "local state copies (terraform.tfstate*) can now be moved out of the repo; values for GitHub variables:"
"$TF" output
