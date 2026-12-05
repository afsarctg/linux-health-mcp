#!/usr/bin/env bash
# Lab 07 check. `check.sh fault`: the container is waiting in ErrImagePull/ImagePullBackOff and the kubelet's
# Failed event says why. `check.sh fixed`: the pod runs the corrected image and is Ready.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-07; guard "$NS"; M=$(mode "${1:-}")

field() { k -n "$NS" get pod "$P" -o jsonpath="{.status.containerStatuses[0].$1}"; }
pulling_fails() {
  P=$(pod_of "$NS" app=web); [ -n "$P" ] || return 1
  W=$(field state.waiting.reason)
  [ "$W" = ErrImagePull ] || [ "$W" = ImagePullBackOff ]
}
running() {
  P=$(pod_of "$NS" app=web); [ -n "$P" ] || return 1
  [ "$(field ready)" = true ] && [ "$(field image)" = registry.k8s.io/pause:3.10 ]
}

if [ "$M" = fault ]; then
  poll 120 pulling_fails || bad "no ErrImagePull/ImagePullBackOff within 120s"
  EV=$(k -n "$NS" get events --field-selector "involvedObject.name=$P,reason=Failed" -o jsonpath='{range .items[*]}{.message}{"\n"}{end}')
  MSG=$(grep -m1 -i 'failed to pull' <<<"$EV" || true)
  # "not found" = wrong name/tag. Other texts (dial tcp, unauthorized, toomanyrequests) are other root causes.
  grep -qi 'not found' <<<"$MSG" || bad "image pull fails, but not with 'not found' (network/auth?): ${MSG:0:160}"
  ok "waiting reason=$(field state.waiting.reason); event: ...${MSG##*failed to resolve reference }"
else
  poll 120 running || bad "pod not Ready with registry.k8s.io/pause:3.10 within 120s"
  ok "Ready, image=$(field image), restarts=$(field restartCount)"
fi
