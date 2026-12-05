# Lab 05: NetworkPolicy blocks traffic (default-deny, egress forgotten)

> Practice lab, written for this repository. Not a record of a real incident.

**Scenario.** Same client -> backend pair as lab 04, locked down with `default-deny-all`. This time DNS is
allowed and the backend has an ingress rule for the client. The client still cannot reach the backend: every request
hangs for 3 s and times out.

```bash
./break.sh            # namespace lab-05: backend + client, Service backend, 3 NetworkPolicies
./check.sh fault
```

## What you see
```
$ kubectl -n lab-05 logs deploy/client --tail=2
error: GET http://backend.lab-05.svc.cluster.local/: <urlopen error timed out>
error: GET http://backend.lab-05.svc.cluster.local/: <urlopen error timed out>
```

## Hypotheses
1. The backend is down or has no ready endpoints (a Service with no endpoints usually gives "connection refused").
2. DNS is broken (would give a resolution error, see lab 04).
3. A NetworkPolicy drops the packets (silent drop = timeout).

## Evidence
```
$ kubectl -n lab-05 exec <client-pod> -- python /lab/probe.py backend.lab-05.svc.cluster.local <service-ip>
DNS=ok 10.96.193.117                                       # DNS works: hypothesis 2 out
HTTP[backend.lab-05.svc.cluster.local]=fail <urlopen error timed out>
HTTP[10.96.193.117]=fail <urlopen error timed out>         # by IP too: it is the path, not the name

$ kubectl -n lab-05 get endpointslice -l kubernetes.io/service-name=backend
NAME            ADDRESSTYPE   PORTS   ENDPOINTS     AGE
backend-68vnl   IPv4          8080    10.244.0.177   28s    # the backend has an endpoint: hypothesis 1 out

$ kubectl -n lab-05 get networkpolicy
NAME                        POD-SELECTOR   AGE
allow-dns-egress            <none>         28s
backend-allow-from-client   app=backend    28s     # ingress at the destination: allowed
default-deny-all            <none>         28s     # egress at the source: nothing allows client -> backend
```
A timeout rather than "refused" points at a silent drop. With an ingress rule present, the missing piece is the
other side: under default-deny egress, the **client** also needs a rule allowing egress to the backend.

## Root cause
A connection between two pods that are both selected by policies must be allowed twice: as egress from the source
pod and as ingress to the destination pod. The ingress side was written; the egress side was forgotten.

## Fix
```bash
kubectl apply -f allow-client-egress.yaml   # client -> app=backend on TCP 8080
./check.sh fixed    # PASS: DNS=ok ...; HTTP[backend.lab-05.svc.cluster.local]= 200
```
Note the rule names the backend **pods** (port 8080), not the Service IP or port 80: policies are evaluated
after the Service's address translation.

## Prevention
- Write policies in pairs (egress at the source + ingress at the destination) and review them as a pair.
- Keep a connectivity test matrix (who must reach whom, who must not) and run it in CI after policy changes.
- `kubectl describe networkpolicy` shows the effective rules; read them for the pod that *sends* as well.

## Where the tools help
- Neither Prometheus nor Loki shows dropped packets in this stack (kindnet exposes no per-policy drop counter here);
  the evidence comes from the client's timeouts and the policy objects. CNIs such as Cilium (Hubble) can show
  verdicts per flow.
- **Health MCP server:** not applicable (host tool).
