# shellcheck shell=bash disable=SC2034
# Shared settings for observability/{up,verify,down}.sh. Sourced, not executed.
# Pinned versions: change them here only (and re-run verify.sh).
CLUSTER=lhm
NS=monitoring
API_EXPECT="127.0.0.1:16443"
PROM_CHART_VERSION=31.0.2     # prometheus-community/prometheus  (app v3.16.0, kube-state-metrics chart 9.1.1 / v2.20.0)
GRAFANA_CHART_VERSION=14.7.1  # grafana-community/grafana        (app 13.3.2)
LOKI_CHART_VERSION=21.6.6     # grafana-community/loki           (app 3.7.11)
ALLOY_CHART_VERSION=1.16.0    # grafana/alloy                    (app v1.22.0)
PROM_REPO=https://prometheus-community.github.io/helm-charts
GRAFANA_COMMUNITY_REPO=https://grafana-community.github.io/helm-charts
GRAFANA_REPO=https://grafana.github.io/helm-charts
# Local port-forward ports (127.0.0.1 only). Never 8091-8099.
PF_GRAFANA=${PF_GRAFANA:-3300}
PF_PROM=${PF_PROM:-9092}
PF_LOKI=${PF_LOKI:-3310}

export KUBECONFIG="${KUBECONFIG_LHM:-$HOME/.kube/kind-lhm.yaml}"
KUBECTL="${KUBECTL:-$HOME/.local/bin/kubectl}"
[ -x "$KUBECTL" ] || KUBECTL="$(command -v kubectl)"
HELM="${HELM:-$HOME/.local/bin/helm}"
[ -x "$HELM" ] || HELM="$(command -v helm)"
k() { "$KUBECTL" --context "kind-$CLUSTER" "$@"; }
h() { "$HELM" --kube-context "kind-$CLUSTER" "$@"; }

for p in "$PF_GRAFANA" "$PF_PROM" "$PF_LOKI"; do
  if [ "$p" -ge 8091 ] && [ "$p" -le 8099 ]; then echo "ABORT: port $p is in the forbidden range 8091-8099" >&2; exit 100; fi
done

# Guard (fails closed): only ever operate on the loopback-only kind cluster `lhm`.
guard_cluster() {
  local api
  api=$(docker port "$CLUSTER-control-plane" 6443/tcp 2>/dev/null | head -1 || true)
  if [ "$api" != "$API_EXPECT" ]; then
    echo "ABORT: kind cluster '$CLUSTER' not found with API server on $API_EXPECT (got '$api'). Run ./k8s/verify.sh first." >&2
    exit 100
  fi
  k get ns lhm >/dev/null 2>&1 || { echo "ABORT: namespace lhm missing. Run ./k8s/verify.sh first." >&2; exit 100; }
}

# wait_job <namespace> <job> <timeout s> -> prints "succeeded" | "failed" | "timeout"
wait_job() {
  local s f end=$((SECONDS + $3))
  while [ $SECONDS -lt $end ]; do
    s=$(k -n "$1" get job "$2" -o jsonpath='{.status.succeeded}' 2>/dev/null || true)
    f=$(k -n "$1" get job "$2" -o jsonpath='{.status.failed}' 2>/dev/null || true)
    [ "${s:-0}" -ge 1 ] && { echo succeeded; return; }
    [ "${f:-0}" -ge 1 ] && { echo failed; return; }
    sleep 2
  done
  echo timeout
}
