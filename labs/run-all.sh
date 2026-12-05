#!/usr/bin/env bash
# Run every lab end to end: break -> check fault -> fix -> check fixed -> cleanup, then print a PASS/FAIL table.
# Usage: labs/run-all.sh [NN ...]   (default: all labs). Exit code = number of labs that did not PASS.
# Needs the kind cluster `lhm` and the image linux-health-mcp:k8s on its node: run ./k8s/verify.sh first.
# Touches only namespaces lab-NN (each deleted at the end of its lab). RUN_OUT=<file> also writes the table there.
set -euo pipefail
cd "$(dirname "$0")"; source ./lib.sh

guard lab-00   # cluster check only (lab-00 is never created)
IMGS=$(docker exec "$CLUSTER-control-plane" crictl images -o json 2>/dev/null || true)  # capture first, then grep
grep -q "docker.io/library/$IMAGE" <<<"$IMGS" || die "image $IMAGE not loaded in the kind node. Run ./k8s/verify.sh first."

if [ $# -gt 0 ]; then
  LABS=(); for n in "$@"; do d=$(ls -d "${n}"-*/ 2>/dev/null | head -1); [ -n "$d" ] || die "no lab $n"; LABS+=("${d%/}"); done
else
  mapfile -t LABS < <(ls -d [0-9][0-9]-*/ | sed 's#/$##')
fi

LOGDIR=$(mktemp -d); trap 'rm -rf "$LOGDIR"' EXIT
node_mem() { docker stats --no-stream --format '{{.MemUsage}}' "$CLUSTER-control-plane" 2>/dev/null | cut -d/ -f1 | tr -d ' '; }
MEM_BEFORE=$(node_mem)
declare -a ROWS=(); FAILS=0

step() {  # step <lab> <name> <command...> -> prints PASS|FAIL, keeps the output for the report
  local lab=$1 name=$2; shift 2
  if timeout 300 "$@" >"$LOGDIR/$lab.$name.log" 2>&1; then echo PASS; else echo FAIL; fi
}

for lab in "${LABS[@]}"; do
  ns="lab-${lab%%-*}"
  echo "== $lab" >&2
  t0=$SECONDS
  B=$(step "$lab" break "./$lab/break.sh")
  CF=$(step "$lab" fault "./$lab/check.sh" fault)
  FX=$(step "$lab" fix "./$lab/fix.sh")
  CX=$(step "$lab" fixed "./$lab/check.sh" fixed)
  CL=$(step "$lab" cleanup bash -c "source ./lib.sh && lab_cleanup $ns")
  GONE=$(k get ns "$ns" -o name 2>/dev/null || true)
  [ -z "$GONE" ] || CL=FAIL
  RES=PASS
  for s in "$B" "$CF" "$FX" "$CX" "$CL"; do [ "$s" = PASS ] || RES=FAIL; done
  [ "$RES" = PASS ] || FAILS=$((FAILS + 1))
  ROWS+=("$(printf '%-4s | %-30s | %-5s | %-5s | %-5s | %-5s | %-7s | %4ss' "$RES" "$lab" "$B" "$CF" "$FX" "$CX" "$CL" $((SECONDS - t0)))")
  for s in fault fixed; do echo "   $s: $(tail -1 "$LOGDIR/$lab.$s.log")" >&2; done
  if [ "$RES" != PASS ]; then
    for s in break fault fix fixed cleanup; do echo "--- $lab $s (last 15 lines)" >&2; tail -15 "$LOGDIR/$lab.$s.log" >&2; done
  fi
done
MEM_AFTER=$(node_mem)

{
  echo "== labs/run-all.sh $(date -u +%Y-%m-%dT%H:%MZ)  k8s $(k version -o json | python3 -c 'import json,sys;print(json.load(sys.stdin)["serverVersion"]["gitVersion"])')  node RAM before=$MEM_BEFORE after=$MEM_AFTER"
  printf '%-4s | %-30s | %-5s | %-5s | %-5s | %-5s | %-7s | %s\n' RES LAB BREAK FAULT FIX FIXED CLEANUP TIME
  printf '%s\n' "${ROWS[@]}"
  LEFT=$(k get ns -l lhm-lab=true -o name 2>/dev/null || true)
  echo "== $(( ${#ROWS[@]} - FAILS ))/${#ROWS[@]} PASS; lab namespaces left: ${LEFT:-none}"
} | tee "${RUN_OUT:-/dev/null}"
exit "$FAILS"
