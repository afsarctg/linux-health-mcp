#!/usr/bin/env bash
# Lab 02 reference fix: size the limit to the measured need (96 MiB cache + ~25 MiB Python runtime + headroom).
# The other valid fix is to make the cache smaller (CACHE_MB); which one is right is a product decision.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-02; guard "$NS"
k -n "$NS" set resources deployment/worker -c worker --requests=memory=160Mi --limits=memory=160Mi
k -n "$NS" rollout status deployment/worker --timeout=120s
