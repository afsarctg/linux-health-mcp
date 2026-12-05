# Lab 02: OOMKilled (memory limit too low)

> Practice lab, written for this repository. Not a record of a real incident.

**Scenario.** A worker warms a 96 MiB in-memory cache at start. It runs with `limits.memory: 64Mi`. It restarts
every few seconds and never logs "cache warm".

```bash
./break.sh            # namespace lab-02: ConfigMap worker-code, Deployment worker
./check.sh fault
```

## What you see
```
$ kubectl -n lab-02 get pods
NAME                      READY   STATUS      RESTARTS      AGE
worker-6b86ffb7c9-cvtll   0/1     OOMKilled   2 (25s ago)   31s
```

## Hypotheses
1. The kernel killed it for exceeding its cgroup memory limit (OOMKilled).
2. The app crashed on its own (exception, exit 1).
3. The node ran out of memory and the kubelet evicted the pod (that shows as `Evicted`, a new pod, and a node
   condition `MemoryPressure`, not a restart in place).

## Evidence
```
$ kubectl -n lab-02 describe pod <pod>      # trimmed
    State:          Terminated
      Reason:       OOMKilled
      Exit Code:    137
    Last State:     Terminated
      Reason:       OOMKilled
      Exit Code:    137
    Limits:
      memory:  64Mi

$ kubectl -n lab-02 logs <pod> | tail -3    # --previous failed here ("unable to retrieve container logs")
cache warm-up: 40 MiB
cache warm-up: 48 MiB
cache warm-up: 56 MiB
```
Exit code 137 = 128 + 9 (SIGKILL). The last log line before the kill shows how far it got: the Python runtime plus
56 MiB of cache reached 64 MiB. The process never sees the kill coming, so there is no error in its log.

To size the limit you need the real working set. Raise the limit temporarily (or run the workload elsewhere) and
measure:
```
$ kubectl -n lab-02 exec <pod> -- cat /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.events
105906176            # ~100 MiB after warm-up (measured after the fix below)
...
oom_kill 0
```
With the monitoring stack running, Prometheus has the same story (cAdvisor + kube-state-metrics), measured here:
```promql
kube_pod_container_status_last_terminated_reason{namespace="lab-02", reason="OOMKilled"}       # 1 for the broken pod
max_over_time(container_memory_working_set_bytes{namespace="lab-02", container="worker"}[5m]) / 2^20
#   broken pod: 3.3 (!)   fixed pod: 100.4
container_spec_memory_limit_bytes{namespace="lab-02", container="worker"} / 2^20                # fixed pod: 160
```
Note the 3.3 MiB for the broken pod: each container lived ~2 s, shorter than the scrape interval, so Prometheus
only ever sampled it just after a start. Sampled metrics can miss a spike entirely; the kernel's verdict
(`OOMKilled`, `memory.events`) cannot.

## Root cause
The container needs ~100 MiB (measured) and is limited to 64 MiB, so the kernel's OOM killer ends it inside its
cgroup each time the cache grows past the limit.

## Fix
```bash
kubectl -n lab-02 set resources deployment/worker -c worker --requests=memory=160Mi --limits=memory=160Mi
kubectl -n lab-02 rollout status deployment/worker
./check.sh fixed    # PASS: cache warm, restarts=0, cgroup memory.current=100 MiB, oom_kill=0, limit=160Mi
```
The alternative fix is a smaller cache (`CACHE_MB`): whether the limit or the app is wrong is a product decision,
not a Kubernetes one. Setting request = limit for memory gives predictable scheduling (no overcommit on memory).

## Prevention
- Size limits from measured peak working set plus headroom, not from guesses; re-measure after data or version
  changes (a limit is a measurement with an expiry date).
- Alert on `kube_pod_container_status_last_terminated_reason{reason="OOMKilled"}` combined with restart increases,
  and on working set approaching the limit (e.g. > 90 % for 10 min).
- For runtimes with their own heap (JVM, Node.js), set the heap cap from the container limit, or the runtime will
  happily grow past it.

## Where the tools help
- **Prometheus/Grafana**: the three queries above; plot working set against the limit line.
- **Health MCP server:** `system_overview` reports low available memory on a host (< 15 % warn, < 5 % critical),
  the node-level view of the same pressure. It runs in fixture mode here.
