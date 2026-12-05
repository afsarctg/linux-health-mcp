#!/usr/bin/env bash
# Lab 04 reference fix: add the missing DNS egress policy. NetworkPolicies are additive, so nothing else changes.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-04; guard "$NS"
k apply -f allow-dns.yaml
