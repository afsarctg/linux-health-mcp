#!/usr/bin/env bash
# Lab 08 reference fix: give the backend the CPU its requests need (500m -> ~0.2 s per request) and request what
# it really uses so the scheduler places it honestly. Alternatives: make the handler cheaper, or scale out.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-08; guard "$NS"
k -n "$NS" set resources deployment/pricing -c pricing --requests=cpu=100m --limits=cpu=500m
k -n "$NS" rollout status deployment/pricing --timeout=120s
