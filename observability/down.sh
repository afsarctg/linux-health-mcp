#!/usr/bin/env bash
# Remove the observability stack ONLY: the 4 Helm releases, namespace `monitoring`, the CronJob
# lhm/lhm-health-report and its Jobs. Never deletes the cluster, the lhm namespace or the image.
set -euo pipefail
cd "$(dirname "$0")/.."
source observability/lib.sh
guard_cluster
for r in grafana alloy loki prometheus; do
  h status "$r" -n "$NS" >/dev/null 2>&1 && h uninstall "$r" -n "$NS" --wait || echo "release $r not installed"
done
k delete -f observability/workload/health-report-cronjob.yaml --ignore-not-found
k -n lhm delete job -l app=lhm-health-report --ignore-not-found
k delete -f observability/namespace.yaml --ignore-not-found --wait=true
echo "monitoring stack removed; kind cluster '$CLUSTER' and namespace lhm untouched"
