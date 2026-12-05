#!/usr/bin/env bash
# Lab 03 reference fix: turn on size-based rotation (4 MiB x 2 files = at most 8 MiB on a 16 MiB volume).
# Changing the pod template rolls out a new pod, and a new pod gets a new, empty emptyDir.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-03; guard "$NS"
k -n "$NS" set env deployment/logger MAX_LOG_BYTES=4194304
k -n "$NS" rollout status deployment/logger --timeout=120s
