# Lab 01: crash loop from a bad config value

> Practice lab, written for this repository. Not a record of a real incident.

**Scenario.** A small API reads its listen port from a ConfigMap (`envFrom`). After a "config-only" change the
pod never becomes Ready and its restart count keeps climbing. Nothing in the image changed.

```bash
./break.sh            # namespace lab-01: ConfigMap api-config, ConfigMap api-code, Deployment api
./check.sh fault      # exit 0 = the fault is present
```

## What you see
```
$ kubectl -n lab-01 get pods
NAME                  READY   STATUS    RESTARTS      AGE
api-9449d4465-s2pnr   0/1     Running   2 (17s ago)   26s
```
On this cluster (Kubernetes v1.37) the STATUS column showed `Running` or `Error` between restarts (seen in
different runs), not `CrashLoopBackOff`. Do not wait for the word: a rising RESTARTS count plus a `BackOff` event is the crash loop.

## Hypotheses
1. The process exits by itself (bad config, missing dependency, code bug): look at the previous container's logs and
   exit code.
2. The kubelet kills it (liveness probe, OOM): look at `lastState.terminated.reason` and the events.
3. It never starts (image, mounts, missing ConfigMap key): the pod would be `Waiting` with `CreateContainerConfigError`
   or `ErrImagePull`, not restarting.

## Evidence
```
$ kubectl -n lab-01 describe pod <pod>          # trimmed
    Last State:     Terminated
      Reason:       Error
      Exit Code:    1
Events:
  Warning  BackOff    17s   kubelet  Back-off restarting failed container api in pod api-9449d4465-s2pnr_lab-01(...)
  Warning  Unhealthy  0s (x9 over 25s)  kubelet  Readiness probe failed: dial tcp 10.244.0.171:8080: connect: connection refused

$ kubectl -n lab-01 logs <pod> --previous
unable to retrieve container logs for containerd://21d015adfc64...
$ kubectl -n lab-01 logs <pod>                 # between restarts the "current" container IS the dead one
starting api, LISTEN_PORT='8080/tcp'
Traceback (most recent call last):
  File "/lab/app.py", line 4, in <module>
    port = int(raw)                      # ValueError on anything that is not a plain number
ValueError: invalid literal for int() with base 10: '8080/tcp'

$ kubectl -n lab-01 get configmap api-config -o jsonpath='{.data}'
{"LISTEN_PORT":"8080/tcp","LOG_LEVEL":"info"}
```
Exit code 1 (not 137) and reason `Error` (not `OOMKilled`) rule out hypothesis 2. The traceback names the value.
The readiness failure ("connection refused") is a consequence, not the cause: nothing listens because the process
died. Tip: `--previous` failed in this run while plain `logs` showed the dead container; always try both.

## Root cause
`LISTEN_PORT` was set to `8080/tcp` (Docker port notation). The app calls `int()` on it at start-up and exits 1;
the kubelet restarts it with exponential back-off (10 s, 20 s, 40 s ... capped at 5 min).

## Fix
```bash
kubectl -n lab-01 patch configmap api-config --type merge -p '{"data":{"LISTEN_PORT":"8080"}}'
kubectl -n lab-01 rollout restart deployment/api    # env from a ConfigMap is read only when the container starts
kubectl -n lab-01 rollout status deployment/api
./check.sh fixed    # PASS: api Ready, restarts=0, log: listening on 8080
```
Editing the ConfigMap alone does not fix running pods: environment variables are copied at container start.
(Volume-mounted ConfigMaps do update in place, after a delay, but the app must re-read the file.)

## Prevention
- Validate configuration before it ships: a schema check in CI, or the app validating all settings at start and
  printing one clear error line (this app does fail fast, which is why the log is so readable).
- Generate ConfigMaps with a content hash in the name (kustomize `configMapGenerator`): a change then rolls out new
  pods automatically, and a bad value fails a rollout instead of waiting for the next restart.
- Alert on restarts, not on the STATUS text: `increase(kube_pod_container_status_restarts_total[15m]) > 3`.

## Where the tools help
- **Prometheus** (observability stack): `kube_pod_container_status_restarts_total{namespace="lab-01"}` rises with
  each restart (kube-state-metrics, pods collector; measured value 3 about a minute in).
- **Loki** would show the traceback without `--previous` gymnastics, once the lab namespace is added to Alloy's
  scope (see `docs/labs.md`).
- **Health MCP server:** the host-level equivalent is a systemd unit in a restart loop, which `service_health`
  reports (restarts in the last hour >= 3 warn, >= 10 critical).
