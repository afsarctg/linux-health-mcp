#!/usr/bin/env bash
# Lab 06: introduce the fault (probes target port 9000, app listens on 8080). Starts from a clean namespace.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-06
lab_cleanup "$NS"; lab_ns "$NS"
k apply -f app.yaml
