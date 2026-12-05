#!/usr/bin/env bash
# Lab 07 reference fix: use the tag that exists. In real life, pin by digest (image@sha256:...) after checking it.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-07; guard "$NS"
k -n "$NS" set image deployment/web web=registry.k8s.io/pause:3.10
k -n "$NS" rollout status deployment/web --timeout=120s
