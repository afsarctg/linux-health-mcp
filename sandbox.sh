#!/usr/bin/env bash
# Build and run the test suite inside the locked-down sandbox container.
set -euo pipefail
cd "$(dirname "$0")"
docker build -q -t linux-health-mcp:test . >/dev/null
docker run --rm --network none --read-only --tmpfs /tmp:size=64m --cpus 1 --memory 256m \
  --cap-drop ALL --security-opt no-new-privileges linux-health-mcp:test
