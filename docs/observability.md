# Observability on kind: Prometheus, Loki, Alloy, Grafana

Monitoring for the health-report workload on the local `lhm` kind cluster (see `docs/kubernetes.md`): metrics, logs, an
SLO-style dashboard and two alert rules, each alert forced to fire and to clear by a script that exits non-zero on any
failure. The same scripts run in GitHub Actions (`.github/workflows/observability.yml`) on a fresh kind cluster.

```bash
./k8s/verify.sh               # cluster + hardened namespace + image (prerequisite, from week 4)
./observability/up.sh         # install the stack (pinned charts + images), start the CronJob, one run now
./observability/verify.sh     # assert via the HTTP APIs, force each alert, print the PASS/FAIL table
./observability/down.sh       # remove the monitoring stack only (never the cluster or the lhm namespace)
```
Needs Docker, `kind`, `kubectl`, `helm` (v4.2.0 used; release binary, sha256 matched against the official
`helm-v4.2.0-linux-amd64.tar.gz.sha256sum`: tarball `97dbeb97...f4096`, binary `bf1e2f93...f869`).

## What is deployed, and why
| piece | chart (pinned) | image (pinned) | why |
|---|---|---|---|
| Prometheus server | `prometheus-community/prometheus` 31.0.2 | `quay.io/prometheus/prometheus:v3.16.0` | metrics store + **evaluates the alert rules** (no Alertmanager: alert state is read from `/api/v1/alerts`) |
| config reloader | (same chart) | `quay.io/prometheus-operator/prometheus-config-reloader:v0.95.2` | reloads rules when the ConfigMap changes |
| kube-state-metrics | subchart 9.1.1 | `registry.k8s.io/kube-state-metrics/kube-state-metrics:v2.20.0` | turns Kubernetes Job objects into metrics: success/failure, start and completion time |
| Loki | `grafana-community/loki` 21.6.6 | `docker.io/grafana/loki:3.7.11` | log store; monolithic (single binary), filesystem storage, 24 h retention |
| Grafana Alloy | `grafana/alloy` 1.16.0 | `docker.io/grafana/alloy:v1.22.0` (+ reloader `v0.94.2`) | ships the workload's container logs to Loki |
| Grafana | `grafana-community/grafana` 14.7.1 | `docker.io/grafana/grafana:13.3.2-distroless` | dashboard + Explore; datasources and dashboard provisioned from files |
| workload | `observability/workload/health-report-cronjob.yaml` | `linux-health-mcp:k8s` (local) | the thing being observed: a fixture health report every 5 minutes |

Charts are installed by URL + version (`helm upgrade --install --repo ... --version ...`), so no local `helm repo`
state is needed. All versions live in one place: `observability/lib.sh`.

**Where the charts come from (checked 2026-12-05):** the Grafana docs now install Grafana from
`grafana-community/grafana` ([Deploy Grafana using Helm Charts](https://grafana.com/docs/grafana/latest/setup-grafana/installation/helm/)),
and say "Grafana Community Champions now maintain the Loki Helm charts in the Grafana-community/helm-charts repo"
([Install the Loki Helm chart](https://grafana.com/docs/loki/latest/setup/install/helm/)). The `grafana/loki` chart
in the old repo now targets Grafana Enterprise Logs. Alloy is still published in `grafana/helm-charts`.

### Why Alloy and not Promtail
The Loki documentation states: "Promtail is end of life (EOL) as of March 2, 2026. Commercial support has ended. No
future support or updates will be provided. All future feature development will occur in Grafana Alloy." and "If you
are currently using Promtail, you must migrate to Alloy or another supported client."
Source: <https://grafana.com/docs/loki/latest/send-data/promtail/> (read 2026-12-05).

### Lighter than kube-prometheus-stack, on purpose
This runs on a shared workstation, so the stack is trimmed: no Prometheus Operator, no Alertmanager, no node-exporter,
no pushgateway; Prometheus scrapes 6 jobs only (itself, cAdvisor with a 3-metric keep-list, kube-state-metrics + CoreDNS via
service annotations, Grafana, Loki, Alloy); retention 6 h (Prometheus) and 24 h (Loki); emptyDir storage, no PVCs;
Loki without gateway, memcached caches or canary. kube-state-metrics only runs the collectors the rules need.

## What is measured (no invented metrics)
The server exports no metrics of its own and none were added. The honest signals are:
- **Kubernetes Job objects**, via kube-state-metrics: `kube_job_complete`, `kube_job_failed`,
  `kube_job_status_start_time`, `kube_job_status_completion_time` (Kubernetes sets completionTime only on success).
- **Log lines**, via Alloy -> Loki: a successful run prints its JSON report (`worst_severity` ...); a failed run prints
  `error: ...` (or a Python `Traceback`) and exits non-zero.

Three recording rules reduce the per-Job series to label-free numbers: `lhm_health_report:last_success_start_time`,
`lhm_health_report:last_failure_start_time`, `lhm_health_report:last_success_completion_time`
(`observability/values/prometheus.yaml`).

## Alert rules
| alert | fires when | clears when | forced test in verify.sh |
|---|---|---|---|
| `HealthReportFailed` (critical) | the most recent run failed: a failed run started after the last successful one (or runs failed and none succeeded) | a newer run succeeds | `observability/tests/failing-run.yaml`: same pod spec, fixture path that does not exist -> `error: fixture scenario not found`, exit 2 |
| `HealthReportStale` (warning, `for: 1m`) | no successful run for 15 minutes (CronJob runs every 5), or no successful run on record at all | a run succeeds | CronJob suspended + its Jobs deleted -> "no success on record" branch |

The live forced test reaches the "no success on record" branch of `HealthReportStale` in about 2 minutes. The
"last success older than 15 minutes" branch would need a 16-minute wait, so it is covered by **promtool unit tests**
(`observability/tests/rules-test.yaml`, 4 cases), run inside the Prometheus pod against the rule files actually
deployed. A mutation check then breaks each rule in a copy (threshold 900 -> 9000; `>` -> `<`) and asserts the unit
tests fail.

## Dashboard (provisioned, not clicked)
`observability/dashboards/health-report.json` -> ConfigMap `grafana-dashboard-health-report` -> Grafana file provider
(folder `linux-health-mcp`, uid `lhm-health-report`, read-only). Panels:
- success rate over the last 24 h, against a 95 % SLO;
- age of the last successful run (orange at 10 min, red at 15 min, matching `HealthReportStale`);
- duration of the last run, and duration per run;
- currently firing alerts;
- rolling 1 h success ratio with the SLO line;
- error log lines per run and all log lines per run (Loki);
- the latest error lines.

The success rate counts runs started in the window that completed successfully, divided by all runs started; a run
still in progress counts as not yet successful.

## Security posture of the monitoring namespace
- **Pod Security `restricted` is enforced in `monitoring` too** (`observability/namespace.yaml`). Nothing here needs
  host access: node-exporter (hostPID/hostNetwork/hostPath) is not installed, and Alloy reads logs **through the API
  server** (`loki.source.kubernetes`, `pods/log`) instead of mounting `/var/log` from the node. So no "baseline"
  exception was needed. Every container runs as non-root, with all capabilities dropped, no privilege escalation and
  the RuntimeDefault seccomp profile, on a read-only root filesystem (writes go to emptyDir volumes only).
- **Least-privilege RBAC:** Alloy gets a Role in namespace `lhm` only (get/list/watch pods and pods/log). The chart
  default is a ClusterRole that can also read Secrets and ConfigMaps cluster-wide. Grafana and Loki get no RBAC.
  Prometheus keeps the chart's read-only ClusterRole (service discovery + kubelet cAdvisor).
- **Caps:** ResourceQuota on `monitoring` (limits.memory 2 GiB, 10 pods), a LimitRange, and requests + limits on every container.
- **Network:** a NetworkPolicy admits ingress only from pods in `monitoring`. Nothing is exposed on the host: no
  NodePort, no hostPort, no Ingress. Grafana and Prometheus are reached only with `kubectl port-forward` on 127.0.0.1.
- **No phoning home:** usage reporting is off in Grafana (plus update checks and plugin preinstall), Loki and Alloy.
- The workload stays in `lhm` (restricted, default-deny NetworkPolicy, no service-account token, fixture mode only).

## Measured RAM (2026-12-05, one kind node, Kubernetes v1.37.0)
| measurement | before the stack (07:19 PM UTC+6) | with the stack (07:49 PM UTC+6) |
|---|---|---|
| kind node container, `docker stats` | 691 MiB | 2.21 GiB |
| node cgroup `memory.stat` (07:42 PM UTC+6) | | anon 1162 MiB, active_file 940 MiB, inactive_file 562 MiB |
| monitoring pods, working set (cAdvisor via Prometheus) | 0 | 527 MiB: Grafana 236, Prometheus 138, Loki 80, Alloy 53, kube-state-metrics 20 |
| sum of memory limits in `monitoring` | | 1664 MiB (ResourceQuota hard cap 2 GiB) |

`kubectl top` is not used: metrics-server is not installed (it would cost RAM too); cAdvisor numbers come from the
kubelet through Prometheus. Grafana's first limit (256 MiB) was OOMKilled at start-up and was raised to 384 MiB.

`docker stats` counts the node container's whole cgroup (it includes kubelet/containerd overhead and page cache from
extracting about 1 GB of new images), so it is higher than the sum of the pods' working sets. Both stay under the
2.5 GiB cap set for this workstation, so the stack is left running locally.

## Verify output
Run 2026-12-05 07:49 PM Bangladesh time (13:49 UTC), on the cluster after `./k8s/verify.sh` (10/10 PASS) and
`./observability/up.sh`:
```
== observability/verify.sh 2026-12-05T13:49Z  charts: prometheus 31.0.2, grafana 14.7.1, loki 21.6.6, alloy 1.16.0
RES  | CHECK                                  | EVIDENCE
PASS | Prometheus targets all up              | 9/9 up; jobs: alloy grafana kubernetes-nodes-cadvisor kubernetes-service-endpoints loki prometheus; kube-state-metrics up
PASS | Grafana healthy                        | database=ok, version 13.3.2
PASS | Grafana dashboard provisioned          | 'linux-health-mcp: health-report SLO', 9 panels, provisioned=True
PASS | Grafana datasources healthy            | prometheus=OK loki=OK 
PASS | Health-report run succeeds             | lhm-health-report-verify-1796478275
PASS | Job success in Prometheus (ksm)        | kube_job_complete{job_name="lhm-health-report-verify-1796478275",condition="true"}=1
PASS | Loki holds the run's logs              | 90 lines for job_name=lhm-health-report-verify-1796478275, incl. worst_severity
PASS | promtool test rules                    | 4 test cases: SUCCESS
PASS | promtool tests catch broken rules      | 2/2 mutations caught (stale 900->9000, failed '>'->'<')
PASS | HealthReportFailed inactive before     | state=inactive
PASS | HealthReportFailed fires (forced)      | job failed; firing after 50s in /api/v1/alerts
PASS | Loki error line from failed run        | 1 line(s) matching ^error: from pod lhm-health-report-forced-fail-pbtvb
PASS | HealthReportFailed clears              | after successful lhm-health-report-verify-1796478367: inactive after 50s
PASS | HealthReportStale inactive before      | state=inactive
PASS | HealthReportStale fires (forced)       | suspended, no success on record: firing after 95s
PASS | HealthReportStale clears               | after successful lhm-health-report-verify-1796478526: inactive after 35s
INFO | monitoring ns working set (cAdvisor)   | 527 MiB over 5 pods: alloy-6dc489dfb6-sjzrz=53, grafana-65b6d5c55f-mwgx4=236, loki-0=80, prometheus-kube-state-metrics-5cc88d44f5-xmmvm=20, prometheus-server-585d64bd5-v2z6l=138
INFO | kind node container (docker stats)     | 2.213GiB 
== 16/16 PASS
```
The same run also passed in sequence `k8s/verify.sh` -> `up.sh` -> `verify.sh` (the CI order) at 13:39 UTC, 16/16.
An earlier run with two broken checks exited with code 2 and printed both as FAIL (the exit code counts FAILs).

## Open Grafana locally
```bash
export KUBECONFIG=~/.kube/kind-lhm.yaml
kubectl --context kind-lhm -n monitoring get secret grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo
kubectl --context kind-lhm -n monitoring port-forward --address 127.0.0.1 svc/grafana 3300:80
# browse http://127.0.0.1:3300  (user admin) -> Dashboards -> linux-health-mcp -> "health-report SLO"
kubectl --context kind-lhm -n monitoring port-forward --address 127.0.0.1 svc/prometheus-server 9092:80
# http://127.0.0.1:9092/alerts ; stop each forward with Ctrl-C when done
```

## Practice exercises
1. **PromQL: duration percentile.** Write a query for the 90th percentile run duration over the last 24 h from
   `kube_job_status_completion_time` and `kube_job_status_start_time`. Hint: `quantile(0.9, max_over_time((... - ...)[24h:5m]))`
   or a subquery per `job_name`. Why does a `histogram_quantile` not apply here?
2. **PromQL: error budget.** With a 95 % SLO over 24 h and one run every 5 minutes (288 runs), how many failed runs
   does the budget allow? Write a query that returns the budget remaining as a fraction, reusing the dashboard's
   success-rate expression.
3. **LogQL: severity trend.** The report prints `"worst_severity": "critical"`. This query counts,
   per hour, the runs whose report was critical:
   ```logql
   sum(count_over_time({namespace="lhm", app="lhm-health-report"} |= `"worst_severity": "critical"` [1h]))
   ```
   Extend it to the SHARE of critical runs (divide by all runs). Then set the CronJob's `LHM_FIXTURE` to `/app/fixtures/healthy`, re-apply, and watch it drop.
4. **LogQL + alert design.** Add a third rule that fires when any run logs a `Traceback` (a crash, not a handled
   error). Should it live in Prometheus (from a recording rule over ksm) or in the Loki ruler? Write it as a LogQL
   expression and extend `observability/tests/rules-test.yaml`, or explain why promtool cannot test it.

## What stays unproven
- (Resolved 2026-12-05) The GitHub Actions workflow now passes on GitHub-hosted runners: run 47528209834,
  k8s/verify.sh 10/10 and observability/verify.sh 16/16, ~9 min end to end. Runner RAM is still unmeasured.
  Two CI-only bugs were found and fixed on the way: a `cmd | grep -q` false failure under pipefail (SIGPIPE) and a
  transient 403 on a tool download (curl now retries).
- Prometheus and Loki use emptyDir storage: data is lost when their pods restart (by design for a test bed).
- The dashboard's panels were checked by API (provisioned, 9 panels, both datasources healthy); their rendering was not screenshot-tested.
