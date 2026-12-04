#!/usr/bin/env bash
# Local release gate (until the repo is on GitHub). Fails closed: any step failing stops the release.
#   1. unit + scenario + security tests   2. same tests in the locked-down sandbox   3. agent evals vs baseline
set -euo pipefail
cd "$(dirname "$0")"
echo "== 1/3 tests";   uv run pytest -q
echo "== 2/3 sandbox"; ./sandbox.sh
echo "== 2b mutation checks"; uv run python evals/mutation_check.py
echo "== 3/3 agent evals (gate)"; uv run python evals/run_evals.py --runs "${RUNS:-1}" --gate
echo "GATE PASSED"
