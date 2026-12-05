#!/usr/bin/env bash
# Delete ONLY the `lhm` kind cluster (one docker container) and its kubeconfig. Nothing else.
set -euo pipefail
export KUBECONFIG="${KUBECONFIG_LHM:-$HOME/.kube/kind-lhm.yaml}"
KIND="${KIND:-$(command -v kind || echo "$HOME/.local/bin/kind")}"
"$KIND" delete cluster --name lhm
echo "deleted kind cluster lhm. The image linux-health-mcp:k8s is kept (remove with: docker rmi linux-health-mcp:k8s)"
