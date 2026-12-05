#!/usr/bin/env bash
# Lab 08: introduce the fault (CPU limit 50m on a CPU-bound backend -> frontend timeouts). Starts from a clean namespace.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-08
lab_cleanup "$NS"; lab_ns "$NS"
k apply -f app.yaml
