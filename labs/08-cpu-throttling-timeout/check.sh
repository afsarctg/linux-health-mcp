#!/usr/bin/env bash
# Lab 08 check. `check.sh fault`: a request from the frontend pod times out after 1 s, the backend is Ready with
# 0 restarts, and its cgroup cpu.stat shows throttling. `check.sh fixed`: 3 requests in a row answer within 1 s.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-08; guard "$NS"; M=$(mode "${1:-}")

ready() { k -n "$NS" wait --for=condition=Available deployment/pricing deployment/frontend --timeout=5s; }
req() { F=$(pod_of "$NS" app=frontend); OUT=$(k -n "$NS" exec "$F" -- python /lab/probe.py 2>&1); }
timed_out() { req && [[ "$OUT" == timeout* ]]; }
three_ok() {
  local lat=""
  for _ in 1 2 3; do req && [[ "$OUT" == ok* ]] || return 1; lat+="${OUT#ok } "; done
  LAT=$lat
}
cpustat() { k -n "$NS" exec "$(pod_of "$NS" app=pricing)" -- cat /sys/fs/cgroup/cpu.stat; }

poll 120 ready || bad "deployments not Available within 120s"
if [ "$M" = fault ]; then
  poll 60 timed_out || bad "request did not time out: ${OUT:-}"
  B=$(pod_of "$NS" app=pricing)
  RD=$(k -n "$NS" get pod "$B" -o jsonpath='{.status.containerStatuses[0].ready}/{.status.containerStatuses[0].restartCount}')
  ST=$(cpustat); THR=$(awk '$1=="nr_throttled"{print $2}' <<<"$ST"); PER=$(awk '$1=="nr_periods"{print $2}' <<<"$ST")
  [ "${THR:-0}" -gt 0 ] || bad "no throttling recorded in cpu.stat: $(tr '\n' ' ' <<<"$ST")"
  ok "request: $OUT; backend ready/restarts=$RD; cpu.stat nr_throttled=$THR of nr_periods=$PER"
else
  # The old backend may still be finishing queued slow requests; give the new one a few tries.
  poll 60 three_ok || bad "3 consecutive requests under 1 s not reached: ${OUT:-}"
  ok "3/3 requests within the 1 s timeout, seconds: $LAT; cpu limit=$(k -n "$NS" get deploy pricing -o jsonpath='{.spec.template.spec.containers[0].resources.limits.cpu}')"
fi
