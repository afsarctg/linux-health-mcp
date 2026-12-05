#!/usr/bin/env bash
# Lab 05 check. `check.sh fault`: from the client pod, DNS resolves but HTTP to the backend times out, by name and by
# Service IP (so it is the network path, not DNS). `check.sh fixed`: HTTP by name returns 200.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-05; guard "$NS"; M=$(mode "${1:-}")
HOST=backend.lab-05.svc.cluster.local

probe() {
  P=$(pod_of "$NS" app=client); [ -n "$P" ] || return 1
  IP=$(k -n "$NS" get svc backend -o jsonpath='{.spec.clusterIP}')
  OUT=$(k -n "$NS" exec "$P" -- python /lab/probe.py "$HOST" "$IP" 2>&1) || return 1
}
faulty() {
  probe && grep -q '^DNS=ok' <<<"$OUT" && grep -q "^HTTP\[$HOST\]=fail.*timed out" <<<"$OUT" \
    && grep -q "^HTTP\[$IP\]=fail.*timed out" <<<"$OUT"
}
fixed()  { probe && grep -q '^DNS=ok' <<<"$OUT" && grep -q "^HTTP\[$HOST\]= 200" <<<"$OUT"; }
ready()  { k -n "$NS" wait --for=condition=Available deployment/backend deployment/client --timeout=5s; }

poll 120 ready || bad "deployments not Available within 120s"
if [ "$M" = fault ]; then
  poll 60 faulty || bad "expected DNS=ok + HTTP timeouts; got: $(tr '\n' ';' <<<"${OUT:-}")"
  ok "$(tr '\n' ';' <<<"$OUT")"
else
  poll 60 fixed || bad "expected HTTP by name 200; got: $(tr '\n' ';' <<<"${OUT:-}")"
  ok "$(tr '\n' ';' <<<"$OUT")"
fi
