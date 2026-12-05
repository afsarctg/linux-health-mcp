#!/usr/bin/env bash
# Tear down. Default: destroy the main stack (the VM and the wheel objects): billable compute goes to zero.
#   GCP_PROJECT_ID=<project> ./infra/destroy.sh
# --project: ALSO shut down the whole project (stops all billing in it; Google keeps it recoverable for ~30 days).
#   Asks you to type the project id. This is the operator's call, never run it from CI.
set -euo pipefail
P="${GCP_PROJECT_ID:?set GCP_PROJECT_ID}"
TF="${TERRAFORM:-terraform}"
export CLOUDSDK_CORE_PROJECT="$P" TF_VAR_project_id="$P" TF_IN_AUTOMATION=1
GOOGLE_OAUTH_ACCESS_TOKEN="$(gcloud auth print-access-token)"
export GOOGLE_OAUTH_ACCESS_TOKEN
cd "$(dirname "$0")/main"
[ -d wheelhouse ] || ./build-wheelhouse.sh # the config reads the wheel list even when destroying
"$TF" init -input=false -backend-config="bucket=${P}-tfstate" >/dev/null
"$TF" destroy -input=false -auto-approve
left=$(gcloud compute instances list --format='value(name)')
echo "instances left in $P: ${left:-none}"
if [ "${1:-}" = "--project" ]; then
  read -r -p "Type the project id to SHUT DOWN the whole project: " typed
  [ "$typed" = "$P" ] || { echo "mismatch, nothing deleted"; exit 1; }
  gcloud projects delete "$P" --quiet
  echo "project $P scheduled for deletion; the budget remains on the billing account (delete it in Billing > Budgets)"
fi
