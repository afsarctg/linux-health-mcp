#!/usr/bin/env bash
# Lab 02: introduce the fault (96 MiB working set under a 64Mi limit -> OOMKilled). Starts from a clean namespace.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-02
lab_cleanup "$NS"; lab_ns "$NS"
k apply -f app.yaml
