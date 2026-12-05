# Lab 08: slow dependency from CPU throttling (timeouts with nothing "down")

> Practice lab, written for this repository. Not a record of a real incident.

**Scenario.** A frontend calls a pricing backend with a 1 s timeout. Every call times out. The backend is
`Running`, Ready, 0 restarts, no errors in its log. Its CPU limit is 50m.

Every request needs ~100 ms of CPU time (the handler measures `time.process_time()`, so the amount of work does not
depend on how fast the machine is). A 50m limit means 5 ms of CPU per 100 ms CFS period, so one request takes about
2 s of wall-clock time, most of it throttled.

```bash
./break.sh            # namespace lab-08: Deployments pricing + frontend, Service pricing
./check.sh fault
```

## What you see
```
$ kubectl -n lab-08 logs deploy/frontend --tail=2
error: GET http://pricing.lab-08.svc.cluster.local/price after 1.00s: timed out
error: GET http://pricing.lab-08.svc.cluster.local/price after 1.00s: timed out

$ kubectl -n lab-08 get pods
NAME                        READY   STATUS    RESTARTS   AGE
frontend-55b64d56d7-gjfr9   1/1     Running   0          20s
pricing-678df47f98-zcr9h    1/1     Running   0          20s
```

## Hypotheses
1. Network problem between the two (policy, DNS): would fail fast or fail by IP too; here the request is *accepted*
   and simply slow.
2. The backend is overloaded or starved (CPU limit, noisy neighbour, GC, lock contention).
3. The backend waits on its own dependency (database, external API).

## Evidence
```
$ kubectl -n lab-08 exec <frontend-pod> -- python -c "import time,urllib.request; t=time.monotonic(); \
    urllib.request.urlopen('http://pricing/price', timeout=30).read(); print(round(time.monotonic()-t,2),'s')"
1.94 s                     # it does answer, just slower than the 1 s timeout (hypothesis 1 out)

$ kubectl -n lab-08 exec <pricing-pod> -- cat /sys/fs/cgroup/cpu.max /sys/fs/cgroup/cpu.stat
5000 100000                # quota 5 ms per 100 ms period = 50m
usage_usec 910213
nr_periods 188
nr_throttled 163           # throttled in most periods it ran
throttled_usec 15132929    # 15 s spent waiting for quota
```
`cpu.max` is the limit as the kernel sees it; `nr_throttled / nr_periods` close to 1 means the process wanted more
CPU in nearly every period and was stopped. The handler has no I/O, so hypothesis 3 is out.

With the monitoring stack, `rate(container_cpu_usage_seconds_total{namespace="lab-08",container="pricing"}[1m])`
measured **0.025 cores**, half the limit: the frontend sends one request every 5 s, so the 1-minute average mixes
2-s bursts pinned at the limit with idle time. An average CPU graph can look healthy while every request is
throttled; that is why the throttling counters matter. cAdvisor also exports `container_cpu_cfs_throttled_periods_total`, but this stack's keep-list drops it; add
`cpu_cfs_throttled_periods_total|cpu_cfs_periods_total` to the regex in `observability/values/prometheus.yaml`
to graph the throttling ratio directly.

## Root cause
The CPU limit (50m) is far below what each request needs; CFS throttling stretches 100 ms of work into ~2 s,
past the caller's 1 s timeout. Nothing crashes, nothing logs an error on the backend: it is just slow.

## Fix
```bash
kubectl -n lab-08 set resources deployment/pricing -c pricing --requests=cpu=100m --limits=cpu=500m
kubectl -n lab-08 rollout status deployment/pricing
./check.sh fixed    # PASS: 3/3 requests within the 1 s timeout, seconds: 0.34 0.30 0.34; cpu limit=500m
```
Other valid fixes: make the handler cheaper, or add replicas. Raising the caller's timeout only hides the problem.

## Prevention
- Set CPU requests from measured usage; be deliberate with CPU limits on latency-sensitive services (many teams
  set requests only, and use limits for batch/untrusted work).
- Alert on throttling ratio (`rate(container_cpu_cfs_throttled_periods_total[5m]) / rate(container_cpu_cfs_periods_total[5m]) > 0.25`)
  and on client-side latency and timeout rates, not only on errors and restarts.
- Load-test with the production limits, not on an unconstrained laptop.

## Where the tools help
- **Prometheus/Grafana:** CPU usage flat at the limit; with the extra cAdvisor series, the throttling ratio.
- **Health MCP server:** `system_overview` flags sustained load per CPU (15-min load / CPUs >= 2) on a host, the
  node-wide version of CPU starvation. It cannot see per-container throttling.
