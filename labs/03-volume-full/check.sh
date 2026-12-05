#!/usr/bin/env bash
# Lab 03 check. `check.sh fault`: /data is 100% used, the app logged ENOSPC (Errno 28) and the pod is not Ready.
# `check.sh fixed`: after 15 s of writing (enough to fill 16 MiB without rotation) /data stays < 80% and the pod is Ready.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-03; guard "$NS"; M=$(mode "${1:-}")

usage() { k -n "$NS" exec "$P" -- df -P /data | awk 'NR==2{gsub("%","",$5); print $5}'; }
ready() { k -n "$NS" get pod "$P" -o jsonpath='{.status.containerStatuses[0].ready}'; }
full() {
  P=$(pod_of "$NS" app=logger); [ -n "$P" ] || return 1
  L=$(k -n "$NS" logs "$P" 2>/dev/null || true)
  grep -q "Errno 28" <<<"$L" && [ "$(usage)" = 100 ] && [ "$(ready)" = false ]
}
running_ok() {
  P=$(pod_of "$NS" app=logger); [ -n "$P" ] || return 1
  [ "$(ready)" = true ]
}

if [ "$M" = fault ]; then
  poll 120 full || bad "volume not full / no ENOSPC / pod still Ready within 120s"
  L=$(k -n "$NS" logs "$P")
  EP=$(k -n "$NS" get endpointslice -l kubernetes.io/service-name=logger -o jsonpath='{.items[*].endpoints[*].conditions.ready}')
  ok "/data 100% used, pod Ready=false, endpoint ready=[$EP]; log: $(grep -m1 'Errno 28' <<<"$L")"
else
  poll 120 running_ok || bad "logger pod not Ready within 120s"
  sleep 15
  U=$(usage); L=$(k -n "$NS" logs "$P")
  ROT=$(k -n "$NS" exec "$P" -- ls /data)
  [ "$U" -lt 80 ] || bad "/data at ${U}% after 15s"
  ! grep -q "Errno 28" <<<"$L" || bad "ENOSPC still logged"
  [ "$(ready)" = true ] || bad "pod not Ready after 15s"
  ok "/data at ${U}% after 15s of writing, files: $(tr '\n' ' ' <<<"$ROT")pod Ready, no ENOSPC"
fi
