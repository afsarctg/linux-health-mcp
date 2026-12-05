# Lab 06: probe misconfiguration restarts a healthy app and blocks its traffic

> Practice lab, written for this repository. Not a record of a real incident.

**Scenario.** A web app was moved to port 8080. Its probe block was copied from another service and still says
port 9000. The app works when you test it from inside the pod, yet it restarts every ~10 s and the Service never
sends it traffic.

```bash
./break.sh            # namespace lab-06: ConfigMap web-code, Deployment web, Service web
./check.sh fault
```

## What you see
```
$ kubectl -n lab-06 get pods
NAME                 READY   STATUS    RESTARTS     AGE
web-8675d68d-5kbrk   0/1     Running   1 (7s ago)   22s
```

## Hypotheses
1. The app crashes (would show exit code 1 and a traceback in `logs --previous`).
2. The kubelet kills it because the liveness probe fails (probe misconfigured, or the app really hangs).
3. OOM (would show `OOMKilled`, exit 137).

## Evidence
```
$ kubectl -n lab-06 get events --field-selector involvedObject.name=<pod> --sort-by=.lastTimestamp
Warning  Unhealthy  Readiness probe failed: Get "http://10.244.0.179:9000/healthz": dial tcp 10.244.0.179:9000: connect: connection refused
Warning  Unhealthy  Liveness probe failed: Get "http://10.244.0.179:9000/healthz": dial tcp 10.244.0.179:9000: connect: connection refused
Normal   Killing    Container web failed liveness probe, will be restarted

$ kubectl -n lab-06 exec <pod> -- python -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').status)"
200                                                   # the app itself is fine on 8080

$ kubectl -n lab-06 get pod <pod> -o jsonpath='{.spec.containers[0].ports} {.spec.containers[0].livenessProbe.httpGet}'
[{"containerPort":8080,"name":"http","protocol":"TCP"}] {"path":"/healthz","port":9000,"scheme":"HTTP"}

$ kubectl -n lab-06 get endpointslice -l kubernetes.io/service-name=web
NAME        ADDRESSTYPE   PORTS   ENDPOINTS      AGE
web-kccfg   IPv4          8080    10.244.0.179   23s     # listed, but ready=false: the Service sends it nothing
```
"Connection refused" on 9000 while 8080 answers is conclusive: the probe asks the wrong port. "Killing ... failed
liveness probe" explains the restarts (hypothesis 2); there is no traceback (1) and no OOMKilled (3).

## Root cause
Both probes target port 9000; the container listens on 8080. Readiness never passes (no endpoints, no traffic);
liveness fails three times in a row (`periodSeconds: 3`, `failureThreshold: 3`) and the kubelet restarts the
container, in a loop.

## Fix
```bash
kubectl -n lab-06 patch deployment web --type json -p '[
  {"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/port","value":"http"},
  {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/httpGet/port","value":"http"}]'
kubectl -n lab-06 rollout status deployment/web
./check.sh fixed    # PASS: Ready, restarts=0 after 15s, endpoints ready=[true], GET via Service IP: 200
```

## Prevention
- Reference the **named** container port (`port: http`) in probes and Services, so a port change cannot leave them
  behind.
- Liveness should be stricter about *what* it checks and more lenient about *when*: use a `startupProbe` for slow
  starts, a higher `failureThreshold` for liveness than readiness, and never point liveness at a dependency.
- Alert on `increase(kube_pod_container_status_restarts_total[15m])` and on Deployments with
  `kube_deployment_status_replicas_available` below desired.

## Where the tools help
- **Prometheus:** restarts (kube-state-metrics) climb every ~10 s; `kube_deployment_status_replicas_available{namespace="lab-06"}`
  stays 0.
- **Health MCP server:** the host-level analogue is a systemd watchdog restarting a unit; `service_health` counts
  restarts in the last hour.
