#!/usr/bin/env bash
# Lab 04 check. `check.sh fault`: from the client pod, DNS fails but HTTP to the Service IP works (so it is DNS,
# not the network path or the backend). `check.sh fixed`: DNS resolves and HTTP by name returns 200.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-04; guard "$NS"; M=$(mode "${1:-}")
HOST=backend.lab-04.svc.cluster.local

probe() {
  P=$(pod_of "$NS" app=client); [ -n "$P" ] || return 1
  IP=$(k -n "$NS" get svc backend -o jsonpath='{.spec.clusterIP}')
  OUT=$(k -n "$NS" exec "$P" -- python /lab/probe.py "$HOST" "$IP" 2>&1) || return 1
}
faulty() { probe && grep -q '^DNS=fail' <<<"$OUT" && grep -q "^HTTP\[$IP\]= 200" <<<"$OUT"; }
fixed()  { probe && grep -q '^DNS=ok' <<<"$OUT" && grep -q "^HTTP\[$HOST\]= 200" <<<"$OUT"; }
ready()  { k -n "$NS" wait --for=condition=Available deployment/backend deployment/client --timeout=5s; }

poll 120 ready || bad "deployments not Available within 120s"
if [ "$M" = fault ]; then
  poll 60 faulty || bad "expected DNS=fail + HTTP by IP 200; got: $(tr '\n' ';' <<<"${OUT:-}")"
  ok "$(tr '\n' ';' <<<"$OUT")"
else
  poll 60 fixed || bad "expected DNS=ok + HTTP by name 200; got: $(tr '\n' ';' <<<"${OUT:-}")"
  ok "$(tr '\n' ';' <<<"$OUT")"
fi
