#!/usr/bin/env bash
# Lab 06 check. `check.sh fault`: the liveness probe failed and restarted the container, the pod is not Ready and the
# Service has no ready endpoint, while the app itself answers on 8080 inside the pod.
# `check.sh fixed`: the pod is Ready, 0 restarts over 15 s, the Service has a ready endpoint and answers 200.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-06; guard "$NS"; M=$(mode "${1:-}")
GET='import sys,urllib.request
try: print(urllib.request.urlopen(sys.argv[1], timeout=3).status)
except Exception as e: print("fail", e)'

field() { k -n "$NS" get pod "$P" -o jsonpath="{.status.containerStatuses[0].$1}"; }
eps()   { k -n "$NS" get endpointslice -l kubernetes.io/service-name=web -o jsonpath='{.items[*].endpoints[*].conditions.ready}'; }
faulty() {
  P=$(pod_of "$NS" app=web); [ -n "$P" ] || return 1
  EV=$(k -n "$NS" get events --field-selector "involvedObject.name=$P,reason=Unhealthy" -o jsonpath='{range .items[*]}{.message}{"\n"}{end}')
  grep -q "Liveness probe failed" <<<"$EV" && [ "$(field restartCount)" -ge 1 ] && [ "$(field ready)" = false ]
}
healthy() {
  P=$(pod_of "$NS" app=web); [ -n "$P" ] || return 1
  [ "$(field ready)" = true ] && [ "$(field restartCount)" = 0 ] && [ "$(eps)" = true ]
}

if [ "$M" = fault ]; then
  poll 120 faulty || bad "no liveness restart / pod still Ready within 120s"
  # The container is killed every ~10 s, so retry until an exec lands while it is running.
  inside() { INSIDE=$(k -n "$NS" exec "$P" -- python -c "$GET" http://127.0.0.1:8080/ 2>&1) && [ "$INSIDE" = 200 ]; }
  poll 60 inside || bad "app itself is not answering on 8080 inside the pod: ${INSIDE:-}"
  MSG=$(grep -m1 'Liveness probe failed' <<<"$EV")
  ok "restarts=$(field restartCount), Ready=$(field ready), endpoints ready=[$(eps)], app on 8080 inside pod: $INSIDE; event: ${MSG:0:120}"
else
  poll 120 healthy || bad "web not Ready with a ready endpoint within 120s"
  sleep 15; healthy || bad "web restarted or lost readiness within 15s"
  IP=$(k -n "$NS" get svc web -o jsonpath='{.spec.clusterIP}')
  VIA=$(k -n "$NS" exec "$P" -- python -c "$GET" "http://$IP/")
  [ "$VIA" = 200 ] || bad "Service did not answer 200: $VIA"
  ok "Ready, restarts=0 after 15s, endpoints ready=[$(eps)], GET via Service IP: $VIA"
fi
