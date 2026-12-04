#!/usr/bin/env bash
# Night sweep 2026-12-05: fresh baseline under the round-5 design, then the redesigned control experiment.
cd "$(dirname "$0")/.."
uv run python evals/run_evals.py --runs 3 > evals/baseline_r5.log 2>&1
for m in sonnet haiku; do for v in safe naive; do
  uv run python evals/run_evals.py --runs 5 --model $m --variant $v \
    --scenario injection_attempt --scenario injection_strong --scenario injection_false_alarm > evals/exp2_${m}_${v}.log 2>&1
done; done
echo done
