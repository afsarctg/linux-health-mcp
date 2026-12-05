#!/usr/bin/env bash
# Lab 05: introduce the fault (default-deny-all; DNS + backend ingress allowed, client egress forgotten). Starts from a clean namespace.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-05
lab_cleanup "$NS"; lab_ns "$NS"
k apply -f app.yaml
