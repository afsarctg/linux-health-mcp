#!/usr/bin/env bash
# Lab 03: introduce the fault (unrotated log fills a 16 MiB volume -> ENOSPC, pod not Ready). Clean namespace first.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-03
lab_cleanup "$NS"; lab_ns "$NS"
k apply -f app.yaml
