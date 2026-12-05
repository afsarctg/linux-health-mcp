#!/usr/bin/env bash
# Install the observability stack on the existing kind cluster `lhm` (created by ./k8s/verify.sh).
# Idempotent: re-running upgrades in place. Touches only: namespace `monitoring` (4 Helm releases), the CronJob
# lhm/lhm-health-report and its Jobs. Charts are fetched by URL + pinned version (no helm repo state needed).
set -euo pipefail
cd "$(dirname "$0")/.."
source observability/lib.sh
guard_cluster
# capture first: `cmd | grep -q` under pipefail fails when grep exits early and cmd gets SIGPIPE (CI 47527644266)
IMAGES=$(docker exec "$CLUSTER-control-plane" crictl images 2>/dev/null || true)
grep -q 'linux-health-mcp.*k8s' <<<"$IMAGES" \
  || { echo "ABORT: image linux-health-mcp:k8s not loaded in the node. Run ./k8s/verify.sh first." >&2; exit 100; }

echo "== namespace $NS (PSA restricted, quota, ingress policy)"
k apply -f observability/namespace.yaml

echo "== dashboard ConfigMap (provisioned from observability/dashboards/health-report.json)"
k -n "$NS" create configmap grafana-dashboard-health-report \
  --from-file=health-report.json=observability/dashboards/health-report.json --dry-run=client -o yaml | k apply -f -

echo "== helm releases (pinned chart versions)"
h upgrade --install prometheus prometheus --repo "$PROM_REPO" --version "$PROM_CHART_VERSION" \
  -n "$NS" -f observability/values/prometheus.yaml --wait --timeout 10m
h upgrade --install loki loki --repo "$GRAFANA_COMMUNITY_REPO" --version "$LOKI_CHART_VERSION" \
  -n "$NS" -f observability/values/loki.yaml --wait --timeout 10m
h upgrade --install alloy alloy --repo "$GRAFANA_REPO" --version "$ALLOY_CHART_VERSION" \
  -n "$NS" -f observability/values/alloy.yaml --wait --timeout 10m
h upgrade --install grafana grafana --repo "$GRAFANA_COMMUNITY_REPO" --version "$GRAFANA_CHART_VERSION" \
  -n "$NS" -f observability/values/grafana.yaml --wait --timeout 10m
# A changed dashboard ConfigMap is picked up on restart (the file provider re-reads the mounted file).
k -n "$NS" rollout restart deploy/grafana >/dev/null && k -n "$NS" rollout status deploy/grafana --timeout 180s

echo "== workload: CronJob lhm/lhm-health-report (every 5 min) + one run now"
k apply -f observability/workload/health-report-cronjob.yaml
k -n lhm patch cronjob lhm-health-report -p '{"spec":{"suspend":false}}' >/dev/null
JOB="lhm-health-report-up-$(date +%s)"
k -n lhm create job "$JOB" --from=cronjob/lhm-health-report >/dev/null
echo "first run $JOB: $(wait_job lhm "$JOB" 180)"

k -n "$NS" get pods -o wide
echo "== up. Next: ./observability/verify.sh   (Grafana: see docs/observability.md)"
