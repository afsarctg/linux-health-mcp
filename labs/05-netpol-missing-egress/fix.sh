#!/usr/bin/env bash
# Lab 05 reference fix: add the missing egress policy for the client. NetworkPolicies are additive.
set -euo pipefail
cd "$(dirname "$0")"; source ../lib.sh
NS=lab-05; guard "$NS"
k apply -f allow-client-egress.yaml
