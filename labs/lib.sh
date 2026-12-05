# shellcheck shell=bash disable=SC2034
# Shared helpers for labs/*/{break,check,fix}.sh and labs/run-all.sh. Sourced, not executed.
# Safety model (fails closed):
#   - only the loopback-only kind cluster `lhm` (API on 127.0.0.1:16443), checked before anything runs;
#   - only namespaces named lab-NN, each created here with Pod Security `restricted`, a ResourceQuota and a LimitRange;
#   - only the local image linux-health-mcp:k8s (imagePullPolicy: Never), except lab 07 which pulls on purpose.
CLUSTER=lhm
API_EXPECT="127.0.0.1:16443"
IMAGE=linux-health-mcp:k8s
export KUBECONFIG="${KUBECONFIG_LHM:-$HOME/.kube/kind-lhm.yaml}"
KUBECTL="${KUBECTL:-$HOME/.local/bin/kubectl}"
[ -x "$KUBECTL" ] || KUBECTL="$(command -v kubectl)"
k() { "$KUBECTL" --context "kind-$CLUSTER" "$@"; }

die() { echo "ABORT: $*" >&2; exit 100; }

# guard <namespace>: refuse to run unless the cluster is the loopback kind cluster and the namespace is lab-NN.
guard() {
  [[ "${1:-}" =~ ^lab-[0-9]{2}$ ]] || die "namespace '${1:-}' is not lab-NN; labs act only in their own namespace"
  local api
  api=$(docker port "$CLUSTER-control-plane" 6443/tcp 2>/dev/null | head -1 || true)
  [ "$api" = "$API_EXPECT" ] || die "kind cluster '$CLUSTER' not found with API on $API_EXPECT (got '$api'). Run ./k8s/verify.sh first."
}

# lab_ns <namespace>: (re)create the lab namespace with PSA restricted + caps. Idempotent.
lab_ns() {
  guard "$1"
  k apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: $1
  labels:
    lhm-lab: "true"
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: latest
    pod-security.kubernetes.io/warn: restricted
---
apiVersion: v1
kind: ResourceQuota
metadata: {name: lab-quota, namespace: $1}
spec:
  hard: {pods: "6", requests.cpu: 500m, requests.memory: 512Mi, limits.cpu: "1", limits.memory: 768Mi}
---
apiVersion: v1
kind: LimitRange
metadata: {name: lab-limits, namespace: $1}
spec:
  limits:
    - type: Container
      default: {cpu: 100m, memory: 64Mi}
      defaultRequest: {cpu: 10m, memory: 32Mi}
      max: {cpu: 500m, memory: 256Mi}
EOF
}

# lab_cleanup <namespace>: delete the lab namespace (and everything in it) and wait until it is gone.
lab_cleanup() {
  guard "$1"
  k delete namespace "$1" --ignore-not-found --wait=true --timeout=180s >/dev/null
}

# poll <timeout s> <command...>: run command every 2 s until it succeeds; return 1 on timeout.
poll() {
  local end=$((SECONDS + $1)); shift
  while [ $SECONDS -lt $end ]; do
    "$@" >/dev/null 2>&1 && return 0
    sleep 2
  done
  "$@" >/dev/null 2>&1
}

# Result helpers for check.sh: print one line, set the exit code.
ok()  { echo "PASS: $*"; exit 0; }
bad() { echo "FAIL: $*"; exit 1; }

# mode <arg>: check.sh takes exactly "fault" or "fixed".
mode() {
  case "${1:-}" in fault|fixed) echo "$1" ;; *) echo "usage: check.sh fault|fixed" >&2; exit 2 ;; esac
}

# pod_of <namespace> <label selector>: newest pod name (or empty).
pod_of() {
  k -n "$1" get pods -l "$2" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null || true
}
