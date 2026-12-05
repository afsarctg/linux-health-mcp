#!/usr/bin/env bash
# End-to-end proof for the observability stack (run ./observability/up.sh first). Asserts through the HTTP APIs
# (via kubectl port-forward on 127.0.0.1 only) and prints a PASS/FAIL table. Exit code = number of FAILs.
# Forces each alert to fire and to clear: a failing fixture run (HealthReportFailed), then a suspended CronJob
# with no successful run on record (HealthReportStale). Leaves the CronJob un-suspended with a fresh success.
# Set VERIFY_OUT=/path/file to also write the table to a file (CI uploads it as an artifact).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 100
source observability/lib.sh
guard_cluster

declare -a ROWS=()
FAILS=0
check() {  # check <name> <PASS|FAIL|INFO> <evidence>
  ROWS+=("$(printf '%-4s | %-38s | %s' "$2" "$1" "$3")")
  [ "$2" = FAIL ] && FAILS=$((FAILS + 1))
  echo "  -> $2 $1: $3"
}

# --- port-forwards (127.0.0.1 only), always stopped on exit
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; }
trap cleanup EXIT
pf() {  # pf <svc> <local> <remote>
  # exec kubectl directly (not via the k() function): $! must be the kubectl PID or kill would orphan it
  "$KUBECTL" --context "kind-$CLUSTER" -n "$NS" port-forward --address 127.0.0.1 "svc/$1" "$2:$3" >/dev/null 2>&1 &
  PIDS+=($!)
}
pf prometheus-server "$PF_PROM" 80
pf grafana "$PF_GRAFANA" 80
pf loki "$PF_LOKI" 3100
PROM="http://127.0.0.1:$PF_PROM"; GRAF="http://127.0.0.1:$PF_GRAFANA"; LOKI="http://127.0.0.1:$PF_LOKI"
for _ in $(seq 1 30); do
  curl -fsS "$PROM/-/ready" >/dev/null 2>&1 && curl -fsS "$GRAF/api/health" >/dev/null 2>&1 \
    && curl -fsS "$LOKI/ready" >/dev/null 2>&1 && break
  sleep 2
done

GPASS=$(k -n "$NS" get secret grafana -o jsonpath='{.data.admin-password}' | base64 -d)
GUSER=$(k -n "$NS" get secret grafana -o jsonpath='{.data.admin-user}' | base64 -d)

promq() {  # promq <promql> -> JSON result array
  curl -fsS --get "$PROM/api/v1/query" --data-urlencode "query=$1" | python3 -c 'import json,sys;print(json.dumps(json.load(sys.stdin)["data"]["result"]))'
}
alert_state() {  # alert_state <alertname> -> firing|pending|inactive
  curl -fsS "$PROM/api/v1/alerts" | python3 -c '
import json,sys
a=[x for x in json.load(sys.stdin)["data"]["alerts"] if x["labels"].get("alertname")==sys.argv[1]]
print(a[0]["state"] if a else "inactive")' "$1"
}
wait_alert() {  # wait_alert <alertname> <state> <timeout s> -> prints seconds waited, or "timeout(<last state>)"
  local t0=$SECONDS st
  while [ $((SECONDS - t0)) -lt "$3" ]; do
    st=$(alert_state "$1")
    [ "$st" = "$2" ] && { echo "$((SECONDS - t0))s"; return 0; }
    sleep 5
  done
  echo "timeout(last=$st)"; return 1
}
loki_count() {  # loki_count <logql log query> -> number of lines in the last 30 min
  curl -fsS --get "$LOKI/loki/api/v1/query_range" --data-urlencode "query=$1" \
    --data-urlencode "start=$(( $(date +%s) - 1800 ))000000000" --data-urlencode "limit=5000" \
    | python3 -c 'import json,sys;print(sum(len(s["values"]) for s in json.load(sys.stdin)["data"]["result"]))'
}
run_ok() {  # start a run from the CronJob template and wait; prints job name, returns 0 on success
  local j; j="lhm-health-report-verify-$(date +%s)"
  k -n lhm create job "$j" --from=cronjob/lhm-health-report >/dev/null
  RUN_RESULT=$(wait_job lhm "$j" 180); RUN_JOB=$j
  [ "$RUN_RESULT" = succeeded ]
}

echo "== 1. Prometheus targets"
EXPECT_JOBS="prometheus kubernetes-nodes-cadvisor kubernetes-service-endpoints grafana loki alloy"
for _ in $(seq 1 24); do
  T=$(curl -fsS "$PROM/api/v1/targets?state=active" | python3 -c '
import json,sys
t=json.load(sys.stdin)["data"]["activeTargets"]
up=sum(x["health"]=="up" for x in t); jobs=sorted({x["labels"]["job"] for x in t})
down=[x["labels"]["job"]+"/"+x["labels"].get("instance","") for x in t if x["health"]!="up"]
ksm=any("kube-state-metrics" in x["labels"].get("service","") and x["health"]=="up" for x in t)
print(str(up)+"/"+str(len(t))+"|"+" ".join(jobs)+"|"+" ".join(down)+"|"+str(ksm))')
  [ -n "$T" ] && [ -z "$(cut -d'|' -f3 <<<"$T")" ] && break
  sleep 5
done
IFS='|' read -r TUP TJOBS TDOWN TKSM <<<"$T"
MISSING=""; for j in $EXPECT_JOBS; do grep -qw "$j" <<<"$TJOBS" || MISSING+="$j "; done
if [ -z "$TDOWN" ] && [ -z "$MISSING" ] && [ "$TKSM" = True ]; then
  check "Prometheus targets all up" PASS "$TUP up; jobs: $TJOBS; kube-state-metrics up"
else
  check "Prometheus targets all up" FAIL "$TUP; down: '$TDOWN'; missing: '$MISSING'; ksm=$TKSM"
fi

echo "== 2. Grafana"
GH=$(curl -fsS "$GRAF/api/health" | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d.get("database"),d.get("version"))' 2>/dev/null)
[ "${GH%% *}" = ok ] && check "Grafana healthy" PASS "database=ok, version ${GH#* }" || check "Grafana healthy" FAIL "'$GH'"
DT=$(curl -fsS -u "$GUSER:$GPASS" "$GRAF/api/dashboards/uid/lhm-health-report" \
  | python3 -c 'import json,sys;d=json.load(sys.stdin);print(str(d["meta"]["provisioned"])+"|"+str(len(d["dashboard"]["panels"]))+"|"+d["dashboard"]["title"])' 2>/dev/null)
IFS='|' read -r DPROV DPAN DTITLE <<<"$DT"
[ "$DPROV" = True ] && [ "${DPAN:-0}" -ge 8 ] && check "Grafana dashboard provisioned" PASS "'$DTITLE', $DPAN panels, provisioned=$DPROV" \
  || check "Grafana dashboard provisioned" FAIL "'$DT'"
DSOK=""
for uid in prometheus loki; do
  st=$(curl -fsS -u "$GUSER:$GPASS" "$GRAF/api/datasources/uid/$uid/health" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("status"))' 2>/dev/null)
  DSOK+="$uid=$st "
done
grep -q 'prometheus=OK loki=OK' <<<"$DSOK" && check "Grafana datasources healthy" PASS "$DSOK" || check "Grafana datasources healthy" FAIL "$DSOK"

echo "== 3. a successful run: kube-state-metrics + Loki"
k -n lhm patch cronjob lhm-health-report -p '{"spec":{"suspend":false}}' >/dev/null
run_ok; OKJOB=$RUN_JOB
[ "$RUN_RESULT" = succeeded ] && check "Health-report run succeeds" PASS "$OKJOB" || check "Health-report run succeeds" FAIL "$OKJOB: $RUN_RESULT"
V=""; for _ in $(seq 1 24); do
  V=$(promq "kube_job_complete{namespace=\"lhm\",job_name=\"$OKJOB\",condition=\"true\"}" | python3 -c 'import json,sys;r=json.load(sys.stdin);print(r[0]["value"][1] if r else "")')
  [ "$V" = 1 ] && break; sleep 5
done
[ "$V" = 1 ] && check "Job success in Prometheus (ksm)" PASS "kube_job_complete{job_name=\"$OKJOB\",condition=\"true\"}=1" \
  || check "Job success in Prometheus (ksm)" FAIL "value='$V'"
N=0; for _ in $(seq 1 24); do
  N=$(loki_count "{namespace=\"lhm\",job_name=\"$OKJOB\"} |= \"worst_severity\"")
  [ "${N:-0}" -ge 1 ] && break; sleep 5
done
TOT=$(loki_count "{namespace=\"lhm\",job_name=\"$OKJOB\"}")
[ "${N:-0}" -ge 1 ] && check "Loki holds the run's logs" PASS "$TOT lines for job_name=$OKJOB, incl. worst_severity" \
  || check "Loki holds the run's logs" FAIL "lines=$TOT, worst_severity lines=$N"

echo "== 4. alert rules unit-tested with promtool (inside the Prometheus pod, against the deployed rule files)"
PPOD=$(k -n "$NS" get pod -l app.kubernetes.io/name=prometheus,app.kubernetes.io/component=server -o jsonpath='{.items[0].metadata.name}')
k -n "$NS" exec -i "$PPOD" -c prometheus-server -- sh -c 'cat > /data/rules-test.yaml' < observability/tests/rules-test.yaml
PT=$(k -n "$NS" exec "$PPOD" -c prometheus-server -- sh -c 'TMPDIR=/data promtool test rules /data/rules-test.yaml' 2>&1); PRC=$?
NT=$(grep -c '^  - name:' observability/tests/rules-test.yaml)
[ $PRC = 0 ] && grep -q SUCCESS <<<"$PT" && check "promtool test rules" PASS "$NT test cases: SUCCESS" \
  || check "promtool test rules" FAIL "$(tr '\n' ' ' <<<"$PT" | cut -c1-200)"
# Mutation check: the unit tests must FAIL when a rule is broken (stale threshold 900->9000; failed comparison flipped).
MUT=$(k -n "$NS" exec "$PPOD" -c prometheus-server -- sh -c '
  sed "s/> 900)/> 9000)/" /etc/config/alerting_rules.yml > /data/mut1.yml
  sed "s/> lhm_health_report:last_success_start_time/< lhm_health_report:last_success_start_time/" /etc/config/alerting_rules.yml > /data/mut2.yml
  for m in mut1 mut2; do
    cmp -s /etc/config/alerting_rules.yml /data/$m.yml && { echo "$m=unchanged"; continue; }
    sed "s#/etc/config/alerting_rules.yml#/data/$m.yml#" /data/rules-test.yaml > /data/t-$m.yaml
    if TMPDIR=/data promtool test rules /data/t-$m.yaml >/dev/null 2>&1; then echo "$m=missed"; else echo "$m=caught"; fi
  done
  rm -f /data/mut1.yml /data/mut2.yml /data/t-mut1.yaml /data/t-mut2.yaml' 2>&1 | tr '\n' ' ')
[ "$MUT" = "mut1=caught mut2=caught " ] && check "promtool tests catch broken rules" PASS "2/2 mutations caught (stale 900->9000, failed '>'->'<')" \
  || check "promtool tests catch broken rules" FAIL "$MUT"

echo "== 5. HealthReportFailed: forced failing run -> fires; next successful run -> clears"
st=$(alert_state HealthReportFailed)
[ "$st" = inactive ] && check "HealthReportFailed inactive before" PASS "state=inactive" || check "HealthReportFailed inactive before" FAIL "state=$st"
k -n lhm delete job lhm-health-report-forced-fail --ignore-not-found --wait=true >/dev/null
k apply -f observability/tests/failing-run.yaml >/dev/null
FR=$(wait_job lhm lhm-health-report-forced-fail 180)
if W=$(wait_alert HealthReportFailed firing 180) && [ "$FR" = failed ]; then
  check "HealthReportFailed fires (forced)" PASS "job failed; firing after $W in /api/v1/alerts"
else
  check "HealthReportFailed fires (forced)" FAIL "job=$FR, alert $W"
fi
# Query by THIS run's pod name: the Job name is reused across verify runs, so job_name alone could count an older run.
FPOD=$(k -n lhm get pods -l job-name=lhm-health-report-forced-fail -o jsonpath='{.items[0].metadata.name}')
E=0; for _ in $(seq 1 24); do
  E=$(loki_count "{namespace=\"lhm\",pod=\"$FPOD\"} |~ \"^(error:|Traceback)\"")
  [ "${E:-0}" -ge 1 ] && break; sleep 5
done
[ "${E:-0}" -ge 1 ] && check "Loki error line from failed run" PASS "$E line(s) matching ^error: from pod $FPOD" \
  || check "Loki error line from failed run" FAIL "count=$E"
run_ok
if [ "$RUN_RESULT" = succeeded ] && W=$(wait_alert HealthReportFailed inactive 180); then
  check "HealthReportFailed clears" PASS "after successful $RUN_JOB: inactive after $W"
else
  check "HealthReportFailed clears" FAIL "run=$RUN_RESULT, alert $W"
fi
k -n lhm delete job lhm-health-report-forced-fail --ignore-not-found >/dev/null

echo "== 6. HealthReportStale: CronJob suspended + no successful run on record -> fires; a new success -> clears"
st=$(alert_state HealthReportStale)
[ "$st" = inactive ] && check "HealthReportStale inactive before" PASS "state=inactive" || check "HealthReportStale inactive before" FAIL "state=$st"
k -n lhm patch cronjob lhm-health-report -p '{"spec":{"suspend":true}}' >/dev/null
k -n lhm delete job -l app=lhm-health-report --wait=true >/dev/null
if W=$(wait_alert HealthReportStale firing 300); then
  check "HealthReportStale fires (forced)" PASS "suspended, no success on record: firing after $W"
else
  check "HealthReportStale fires (forced)" FAIL "alert $W"
fi
k -n lhm patch cronjob lhm-health-report -p '{"spec":{"suspend":false}}' >/dev/null
run_ok
if [ "$RUN_RESULT" = succeeded ] && W=$(wait_alert HealthReportStale inactive 180); then
  check "HealthReportStale clears" PASS "after successful $RUN_JOB: inactive after $W"
else
  check "HealthReportStale clears" FAIL "run=$RUN_RESULT, alert $W"
fi

echo "== 7. footprint (informational)"
MEM=$(promq 'sum by (pod) (container_memory_working_set_bytes{namespace="monitoring",container!=""})' | python3 -c '
import json,sys
r=sorted(json.load(sys.stdin),key=lambda x:x["metric"]["pod"])
tot=sum(float(x["value"][1]) for x in r)/2**20
parts=[x["metric"]["pod"]+"="+str(round(float(x["value"][1])/2**20)) for x in r]
print(str(round(tot))+" MiB over "+str(len(r))+" pods: "+", ".join(parts))')
check "monitoring ns working set (cAdvisor)" INFO "$MEM"
NODE=$(docker stats --no-stream --format '{{.MemUsage}}' "$CLUSTER-control-plane" 2>/dev/null | cut -d/ -f1)
check "kind node container (docker stats)" INFO "${NODE:-n/a}"

OUT=$(
  echo "== observability/verify.sh $(date -u +%Y-%m-%dT%H:%MZ)  charts: prometheus $PROM_CHART_VERSION, grafana $GRAFANA_CHART_VERSION, loki $LOKI_CHART_VERSION, alloy $ALLOY_CHART_VERSION"
  printf '%-4s | %-38s | %s\n' RES CHECK EVIDENCE
  printf '%s\n' "${ROWS[@]}"
  NCHK=$(printf '%s\n' "${ROWS[@]}" | grep -cv '^INFO')
  echo "== $((NCHK - FAILS))/$NCHK PASS"
)
echo; echo "$OUT"
[ -n "${VERIFY_OUT:-}" ] && echo "$OUT" > "$VERIFY_OUT"
exit "$FAILS"
