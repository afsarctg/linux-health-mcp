#!/usr/bin/env bash
# Lab 01: introduce the fault (bad LISTEN_PORT in a ConfigMap -> CrashLoopBackOff). Starts from a clean namespace.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-01
lab_cleanup "$NS"; lab_ns "$NS"
k apply -f app.yaml
