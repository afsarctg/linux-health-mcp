#!/usr/bin/env bash
# Lab 06 reference fix: point both probes at the NAMED container port `http`, so a port change can never again
# leave the probes behind.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-06; guard "$NS"
k -n "$NS" patch deployment web --type json -p '[
  {"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/port","value":"http"},
  {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/httpGet/port","value":"http"}]'
k -n "$NS" rollout status deployment/web --timeout=120s
