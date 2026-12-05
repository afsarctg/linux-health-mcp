#!/usr/bin/env bash
# Lab 01 reference fix: correct the value, then restart the rollout (env from a ConfigMap is read only at start).
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-01; guard "$NS"
k -n "$NS" patch configmap api-config --type merge -p '{"data":{"LISTEN_PORT":"8080"}}'
k -n "$NS" rollout restart deployment/api
k -n "$NS" rollout status deployment/api --timeout=120s
