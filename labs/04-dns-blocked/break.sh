#!/usr/bin/env bash
# Lab 04: introduce the fault (default-deny egress without a DNS exception). Starts from a clean namespace.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-04
lab_cleanup "$NS"; lab_ns "$NS"
k apply -f app.yaml
