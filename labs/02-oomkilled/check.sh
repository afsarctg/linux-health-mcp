#!/usr/bin/env bash
# Lab 02 check. `check.sh fault`: the worker was OOMKilled (exit 137) and keeps restarting.
# `check.sh fixed`: the worker finished warming its cache, has not restarted, and its cgroup recorded no OOM kill.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-02; guard "$NS"; M=$(mode "${1:-}")

field() { k -n "$NS" get pod "$P" -o jsonpath="{.status.containerStatuses[0].$1}"; }
oomed() {
  P=$(pod_of "$NS" app=worker); [ -n "$P" ] || return 1
  # The reason is in lastState after a restart, or in state while the dead container is still shown.
  REASON="$(field lastState.terminated.reason) $(field state.terminated.reason)"
  [[ "$REASON" == *OOMKilled* ]] && [ "$(field restartCount)" -ge 1 ]
}
warm() {
  P=$(pod_of "$NS" app=worker); [ -n "$P" ] || return 1
  L=$(k -n "$NS" logs "$P" 2>/dev/null || true)
  grep -q "cache warm: 96 MiB" <<<"$L" && [ "$(field restartCount)" = 0 ]
}

if [ "$M" = fault ]; then
  poll 120 oomed || bad "no OOMKilled worker within 120s"
  CODE="$(field lastState.terminated.exitCode)$(field state.terminated.exitCode)"
  LIM=$(k -n "$NS" get pod "$P" -o jsonpath='{.spec.containers[0].resources.limits.memory}')
  ok "OOMKilled, exitCode=${CODE:0:3}, restarts=$(field restartCount), limit=$LIM"
else
  poll 120 warm || bad "worker did not log 'cache warm: 96 MiB' with 0 restarts within 120s"
  EV=$(k -n "$NS" exec "$P" -- cat /sys/fs/cgroup/memory.events)
  OOMK=$(awk '$1=="oom_kill"{print $2}' <<<"$EV")
  CUR=$(k -n "$NS" exec "$P" -- cat /sys/fs/cgroup/memory.current)
  [ "$OOMK" = 0 ] || bad "cgroup memory.events oom_kill=$OOMK"
  ok "cache warm, restarts=0, cgroup memory.current=$((CUR / 1048576)) MiB, oom_kill=0, limit=$(k -n "$NS" get pod "$P" -o jsonpath='{.spec.containers[0].resources.limits.memory}')"
fi
