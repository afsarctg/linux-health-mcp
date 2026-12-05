# Lab 03: volume full (ENOSPC) takes a pod out of service

> Practice lab, written for this repository. Not a record of a real incident.

**Scenario.** A service writes its own log file to a 16 MiB volume and never rotates it. About 15 s after start
the Service stops sending it traffic. The pod is `Running`, 0 restarts, but `0/1` Ready.

The volume is an `emptyDir` with `medium: Memory` and `sizeLimit: 16Mi`: the kubelet mounts a tmpfs with
`size=16M`, so it fills deterministically and never touches the node's real disk. A disk-backed `emptyDir` or a
PersistentVolume fails the same way at the application level (`ENOSPC`).

```bash
./break.sh            # namespace lab-03: ConfigMap logger-code, Deployment logger, Service logger
./check.sh fault
```

## What you see
```
$ kubectl -n lab-03 get pods
NAME                      READY   STATUS    RESTARTS   AGE
logger-7bd4459d7b-mwwcv   0/1     Running   0          30s

$ kubectl -n lab-03 get endpointslice -l kubernetes.io/service-name=logger
NAME           ADDRESSTYPE   PORTS   ENDPOINTS      AGE
logger-zdd46   IPv4          8080    10.244.0.174   33s      # listed, but its ready condition is false
```

## Hypotheses
1. The app is up but reports itself unhealthy (readiness fails): find out why it says so.
2. The probe is misconfigured (wrong port/path, see lab 06): the probe event would say "connection refused" or 404.
3. Something it depends on is down.

## Evidence
```
$ kubectl -n lab-03 describe pod <pod> | tail -2
  Warning  Unhealthy  28s (x2 over 29s)  kubelet  Readiness probe failed: Get "http://10.244.0.174:8080/healthz": dial tcp ...: connect: connection refused
  Warning  Unhealthy  1s (x5 over 10s)   kubelet  Readiness probe failed: HTTP probe failed with statuscode: 503

$ kubectl -n lab-03 logs <pod> | tail -2
error: write to /data/app.log failed: [Errno 28] No space left on device

$ kubectl -n lab-03 exec <pod> -- df -h /data
Filesystem      Size  Used Avail Use% Mounted on
tmpfs            16M   16M     0 100% /data

$ kubectl -n lab-03 exec <pod> -- df -i /data      # always check inodes too: "No space left" also means 0 free inodes
Filesystem      Inodes IUsed   IFree IUse% Mounted on
tmpfs          3075989     2 3075987    1% /data

$ kubectl -n lab-03 exec <pod> -- du -sh /data/app.log
16M     /data/app.log
```
A 503 (not "connection refused") means the probe reaches the app and the app answers "not ready": hypothesis 2 is
out (the two "connection refused" were the first second of start-up). `df` says the volume is full of bytes, not inodes, and `du` names the file.

## Root cause
The app appends to `/data/app.log` with no size cap. When the 16 MiB volume is full every write fails with
`ENOSPC` (errno 28); the app marks itself unhealthy, readiness fails, and the endpoint is removed from the Service.

Two traps worth knowing:
- **A container restart does not help:** an `emptyDir` lives as long as the pod, not the container. Only a new pod
  gets a new, empty volume, and the problem returns as soon as it fills again.
- **tmpfs counts as memory:** pages in a `medium: Memory` volume are charged to the container's memory limit
  (`shmem` in `memory.stat`: measured `shmem 16777216`, exactly the full 16 MiB, next to `anon 13213696` for Python). A sizeLimit larger than the memory limit turns "disk full" into OOMKilled.

## Fix
```bash
kubectl -n lab-03 set env deployment/logger MAX_LOG_BYTES=4194304   # rotate at 4 MiB, keep one old file
kubectl -n lab-03 rollout status deployment/logger
./check.sh fixed    # PASS: /data at ~31% after 15s of writing, files: app.log app.log.1, pod Ready, no ENOSPC
```
In a real system the better fix is usually to log to stdout and let the node's log pipeline rotate (the kubelet
rotates container logs by `containerLogMaxSize`), and to keep only data that must be on disk in the volume.

## Prevention
- Every file an app writes needs an owner and a size cap (rotation, retention, or a TTL).
- Alert on volume usage: for PVCs `kubelet_volume_stats_used_bytes / kubelet_volume_stats_capacity_bytes > 0.85`
  (and the `_inodes` pair); for emptyDir, set `sizeLimit` so the kubelet evicts a runaway pod instead of filling
  the node.
- Make readiness reflect real ability to serve (as this app does), so a broken replica leaves the load balancer.

## Where the tools help
- **Health MCP server:** `disk_pressure` is exactly this check at the host level: space or inodes >= 85 % warn,
  >= 95 % critical, with the numbers as evidence (try `uv run python -m linux_health_mcp.report fixtures/disk_full`).
- **Prometheus:** this stack does not scrape kubelet volume stats (it keeps only 3 cAdvisor series); for PVCs add
  the kubelet `/metrics` endpoint. **Loki** would surface the `Errno 28` line once the namespace is in Alloy's scope.
