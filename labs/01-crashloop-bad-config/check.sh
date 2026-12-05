#!/usr/bin/env bash
# Lab 01 check. `check.sh fault`: the container is crash-looping because of the bad value.
# `check.sh fixed`: the Deployment is available and the current pod has not restarted.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-01; guard "$NS"; M=$(mode "${1:-}")

crashing() {
  P=$(pod_of "$NS" app=api); [ -n "$P" ] || return 1
  R=$(k -n "$NS" get pod "$P" -o jsonpath='{.status.containerStatuses[0].restartCount}')
  BO=$(k -n "$NS" get events --field-selector "involvedObject.name=$P,reason=BackOff" -o name)
  # Kubernetes v1.37 often shows STATUS "Error" between restarts, not "CrashLoopBackOff"; the BackOff event is reliable.
  [ "${R:-0}" -ge 2 ] && [ -n "$BO" ]
}
healthy() {
  P=$(pod_of "$NS" app=api); [ -n "$P" ] || return 1
  RD=$(k -n "$NS" get pod "$P" -o jsonpath='{.status.containerStatuses[0].ready}')
  R=$(k -n "$NS" get pod "$P" -o jsonpath='{.status.containerStatuses[0].restartCount}')
  [ "$RD" = true ] && [ "$R" = 0 ]
}

if [ "$M" = fault ]; then
  poll 120 crashing || bad "api pod not restarting with BackOff within 120s"
  P=$(pod_of "$NS" app=api)
  # Between restarts the "current" container is the dead one, so read both current and previous logs.
  PREV=$( { k -n "$NS" logs "$P" --previous 2>/dev/null; k -n "$NS" logs "$P" 2>/dev/null; } || true)
  grep -q "invalid literal for int()" <<<"$PREV" || bad "crash-looping, but not for the planted reason: $(tail -1 <<<"$PREV")"
  ok "crash loop (BackOff event), restarts=$(k -n "$NS" get pod "$P" -o jsonpath='{.status.containerStatuses[0].restartCount}'); log: $(grep -m1 'invalid literal' <<<"$PREV")"
else
  poll 120 healthy || bad "api pod not Ready with 0 restarts within 120s"
  sleep 6; healthy || bad "api pod restarted after becoming Ready"
  P=$(pod_of "$NS" app=api)
  ok "api Ready, restarts=0, log: $(k -n "$NS" logs "$P" | tail -1)"
fi
