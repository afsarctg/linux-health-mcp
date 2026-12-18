#!/usr/bin/env bash
# End-to-end proof for the kind deployment. Idempotent: safe to run again at any time.
# Creates the `lhm` cluster if missing, builds + loads the image, applies the manifests, runs the
# Job, then ASSERTS each security property and prints a PASS/FAIL table. Exit code = number of FAILs.
# Touches only: the kind cluster `lhm`, the docker image linux-health-mcp:k8s, and $KUBECONFIG_LHM.
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER=lhm
IMAGE=linux-health-mcp:k8s
API_EXPECT="127.0.0.1:16443"
export KUBECONFIG="${KUBECONFIG_LHM:-$HOME/.kube/kind-lhm.yaml}"
KIND="${KIND:-$(command -v kind || echo "$HOME/.local/bin/kind")}"
KUBECTL="${KUBECTL:-$HOME/.local/bin/kubectl}"
[ -x "$KUBECTL" ] || KUBECTL="$(command -v kubectl)"
k() { "$KUBECTL" --context "kind-$CLUSTER" "$@"; }

declare -a ROWS=()
FAILS=0
check() {  # check <name> <PASS|FAIL> <evidence>
  ROWS+=("$(printf '%-4s | %-34s | %s' "$2" "$1" "$3")")
  [ "$2" = PASS ] || FAILS=$((FAILS + 1))
}

# Guard (fails closed): refuse to create a cluster whose API server is not loopback:16443.
grep -q 'apiServerAddress: "127.0.0.1"' k8s/kind-config.yaml && grep -q 'apiServerPort: 16443' k8s/kind-config.yaml \
  || { echo "ABORT: k8s/kind-config.yaml must pin the API server to 127.0.0.1:16443" >&2; exit 100; }

echo "== cluster"
CLUSTERS=$("$KIND" get clusters 2>/dev/null || true)  # capture first: grep -q + pipefail can SIGPIPE
if grep -qx "$CLUSTER" <<<"$CLUSTERS"; then
  echo "cluster $CLUSTER exists"
  "$KIND" export kubeconfig --name "$CLUSTER" >/dev/null 2>&1
else
  "$KIND" create cluster --name "$CLUSTER" --config k8s/kind-config.yaml --wait 120s
fi
k wait --for=condition=Ready node --all --timeout=120s >/dev/null

echo "== image"
docker build -q -t "$IMAGE" . >/dev/null
"$KIND" load docker-image "$IMAGE" --name "$CLUSTER" >/dev/null

echo "== manifests"
k apply -f k8s/00-namespace.yaml -f k8s/10-serviceaccount.yaml -f k8s/20-limits.yaml -f k8s/30-networkpolicy.yaml
k apply -f k8s/tests/control-namespace.yaml
k -n lhm delete job lhm-selftest --ignore-not-found --wait=true >/dev/null   # Jobs are immutable: recreate
k apply -f k8s/40-job.yaml

echo "== waiting for job (max 1830s)"
for _ in $(seq 1 915); do
  s=$(k -n lhm get job lhm-selftest -o jsonpath='{.status.succeeded}/{.status.failed}')
  [ "$s" = "1/" ] || [ "${s#*/}" != "" ] && break
  sleep 2
done
POD=$(k -n lhm get pods -l job-name=lhm-selftest -o jsonpath='{.items[0].metadata.name}')
LOGS=$(k -n lhm logs "$POD" 2>&1 || true)

# 0. API server really is loopback-only
API=$(docker port "$CLUSTER-control-plane" 6443/tcp 2>/dev/null | head -1)
[ "$API" = "$API_EXPECT" ] && check "API server loopback only" PASS "$API" || check "API server loopback only" FAIL "got '$API'"

# 1. Job succeeded
[ "$s" = "1/" ] && check "Job succeeded" PASS "succeeded=1" || check "Job succeeded" FAIL "succeeded/failed=$s"

# 2. Ran as non-root (spec AND measured inside the pod)
NR=$(k -n lhm get pod "$POD" -o jsonpath='{.spec.securityContext.runAsNonRoot}')
UIDL=$(grep -m1 '^UID=' <<<"$LOGS" || true)
[ "$NR" = true ] && [ "$UIDL" = "UID=65534" ] && check "Runs as non-root" PASS "runAsNonRoot=$NR, $UIDL" \
  || check "Runs as non-root" FAIL "runAsNonRoot=$NR, '${UIDL}'"

# 3. Root filesystem read-only (a write attempt inside the pod failed)
RO=$(grep -m1 '^ROOTFS=' <<<"$LOGS" || true); WR=$(grep -m1 '^ROOTFS_WRITE=' <<<"$LOGS" || true)
[ "$RO" = "ROOTFS=ro" ] && grep -q 'Read-only file system' <<<"$WR" \
  && check "Root FS read-only" PASS "/ mounted ro; write: Read-only file system" \
  || check "Root FS read-only" FAIL "'$RO' '${WR:0:80}'"

# 4. Test suite passed inside the pod
T=$(grep -E '^[0-9]+ passed' <<<"$LOGS" | tail -1 || true)
[ -n "$T" ] && ! grep -qE 'failed|error' <<<"$T" && check "pytest inside pod" PASS "$T" || check "pytest inside pod" FAIL "'$T'"

# 5. Tools exercised on a fixture: disk_full must report a critical finding
grep -q '"worst_severity": "critical"' <<<"$LOGS" && grep -q '/ space 97%' <<<"$LOGS" \
  && check "Fixture report (disk_full)" PASS "critical: / space 97%" || check "Fixture report (disk_full)" FAIL "report missing/wrong"

# 6. No service account token mounted, no RBAC
MOUNTS=$(k -n lhm get pod "$POD" -o jsonpath='{.spec.containers[0].volumeMounts[*].mountPath}')
grep -q serviceaccount <<<"$MOUNTS" && check "No SA token mounted" FAIL "$MOUNTS" || check "No SA token mounted" PASS "mounts: $MOUNTS"
BIND=$(k get rolebindings,clusterrolebindings -A -o jsonpath='{range .items[*]}{.subjects[*].name}{"\n"}{end}' | grep -cx lhm-runner || true)
CANI=$(k auth can-i get pods -n lhm --as=system:serviceaccount:lhm:lhm-runner 2>/dev/null || true)
[ "$BIND" = 0 ] && [ "$CANI" = no ] && check "No RBAC for workload SA" PASS "bindings=0, can-i get pods=$CANI" \
  || check "No RBAC for workload SA" FAIL "bindings=$BIND, can-i=$CANI"

# 7. Privileged pod rejected by Pod Security Admission (server dry-run: never created)
if OUT=$(k apply --dry-run=server -f k8s/tests/privileged-pod.yaml 2>&1); then
  check "PSA rejects privileged pod" FAIL "accepted: $OUT"
else
  grep -q 'violates PodSecurity' <<<"$OUT" && check "PSA rejects privileged pod" PASS "forbidden: violates PodSecurity \"restricted:latest\"" \
    || check "PSA rejects privileged pod" FAIL "rejected for another reason: ${OUT:0:120}"
fi

# 8. Egress: control namespace (no policy) must connect; lhm (default-deny) must not.
probe() {  # probe <namespace> -> prints final pod phase
  k -n "$1" delete pod egress-probe --ignore-not-found --wait=true >/dev/null
  k -n "$1" apply -f k8s/tests/egress-probe.yaml >/dev/null
  for _ in $(seq 1 45); do
    p=$(k -n "$1" get pod egress-probe -o jsonpath='{.status.phase}')
    case "$p" in Succeeded|Failed) break ;; esac
    sleep 2
  done
  echo "$p"
}
CTRL=$(probe lhm-control); DENY=$(probe lhm)
CTRL_LOG=$(k -n lhm-control logs egress-probe 2>&1 | tail -1 || true)
DENY_LOG=$(k -n lhm logs egress-probe 2>&1 | tail -1 || true)
if [ "$CTRL" != Succeeded ] || [ "$CTRL_LOG" != "EGRESS=open" ]; then
  check "Egress blocked by NetworkPolicy" FAIL "INCONCLUSIVE: control pod could not connect either ($CTRL: $CTRL_LOG)"
elif [ "$DENY" = Failed ] && grep -qE 'TimeoutError|timed out|refused|unreachable' <<<"$DENY_LOG"; then
  check "Egress blocked by NetworkPolicy" PASS "control: $CTRL_LOG; lhm: $DENY_LOG"
else
  check "Egress blocked by NetworkPolicy" FAIL "NOT ENFORCED or other error: control=$CTRL, lhm=$DENY: $DENY_LOG"
fi

echo
echo "== verify.sh $(date -u +%Y-%m-%dT%H:%MZ)  kind $("$KIND" version | cut -d' ' -f2)  k8s $(k version -o json | python3 -c 'import json,sys;print(json.load(sys.stdin)["serverVersion"]["gitVersion"])')"
printf '%-4s | %-34s | %s\n' RES CHECK EVIDENCE
printf '%s\n' "${ROWS[@]}"
echo "== $(( ${#ROWS[@]} - FAILS ))/${#ROWS[@]} PASS"
exit "$FAILS"
