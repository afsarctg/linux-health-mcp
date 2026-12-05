#!/usr/bin/env bash
# Lab 07: introduce the fault (image tag that does not exist). Starts from a clean namespace.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-07
lab_cleanup "$NS"; lab_ns "$NS"
k apply -f app.yaml
