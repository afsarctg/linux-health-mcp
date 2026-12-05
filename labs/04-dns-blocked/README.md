# Lab 04: DNS fails inside the cluster (NetworkPolicy blocks port 53)

> Practice lab, written for this repository. Not a record of a real incident.

**Scenario.** A team locked their namespace down: default-deny for ingress and egress, then explicit allows for
client -> backend on TCP 8080. Since then the client logs name-resolution errors. The backend is healthy.

```bash
./break.sh            # namespace lab-04: backend + client Deployments, Service backend, 3 NetworkPolicies
./check.sh fault
```

## What you see
```
$ kubectl -n lab-04 logs deploy/client --tail=2
error: GET http://backend.lab-04.svc.cluster.local/: <urlopen error [Errno -3] Temporary failure in name resolution>
error: GET http://backend.lab-04.svc.cluster.local/: <urlopen error [Errno -3] Temporary failure in name resolution>
```

## Hypotheses
1. DNS is broken for this pod (CoreDNS down, wrong resolv.conf, or DNS traffic blocked).
2. The Service does not exist / has a different name (that gives "Name or service not known", NXDOMAIN, quickly).
3. The network path to the backend is blocked (that gives timeouts or "connection refused", not a resolution error).

The trick is to test DNS and connectivity **separately**: resolve the name, then connect to the Service IP directly.

## Evidence
```
$ kubectl -n lab-04 exec <client-pod> -- python /lab/probe.py backend.lab-04.svc.cluster.local <service-ip>
DNS=fail [Errno -3] Temporary failure in name resolution
HTTP[backend.lab-04.svc.cluster.local]=fail <urlopen error [Errno -3] Temporary failure in name resolution>
HTTP[10.96.75.184]= 200       # by IP the backend answers: the path client -> backend is fine

$ kubectl -n kube-system get pods -l k8s-app=kube-dns
coredns-559f6c778d-bkdcc   1/1     Running   0          12h     # CoreDNS itself is up
coredns-559f6c778d-svktr   1/1     Running   0          12h

$ kubectl -n lab-04 exec <client-pod> -- cat /etc/resolv.conf
search lab-04.svc.cluster.local svc.cluster.local cluster.local
nameserver 10.96.0.10
options ndots:5

$ kubectl -n lab-04 get networkpolicy
NAME                        POD-SELECTOR   AGE
backend-allow-from-client   app=backend    106s
client-allow-to-backend     app=client     106s
default-deny-all            <none>         106s

$ kubectl -n lab-04 describe networkpolicy client-allow-to-backend | sed -n '/Spec/,$p'
Spec:
  PodSelector:     app=client
  Not affecting ingress traffic
  Allowing egress traffic:
    To Port: 8080/TCP
    To:
      PodSelector: app=backend
  Policy Types: Egress
```
"Temporary failure" (EAI_AGAIN) means the resolver got no answer at all, unlike NXDOMAIN. CoreDNS is running and
resolv.conf is normal, so the queries are not getting there. `client-allow-to-backend` allows egress only to
`app=backend` on TCP 8080; nothing allows UDP/TCP 53 to kube-dns, and `default-deny-all` blocks the rest.

Why each failing request takes so long: with `ndots:5` the name `backend.lab-04.svc.cluster.local` (4 dots) is
first tried with every search suffix, and every unanswered query waits for the resolver timeout (5 s by default,
with retries). Measured here: the probe above (two lookups of the name) took 49.7 s. A trailing dot
(`backend.lab-04.svc.cluster.local.`) skips the search list.

## Root cause
Default-deny egress also denies DNS. The allow-list covered the application port but not UDP/TCP 53 to CoreDNS.

## Fix
```bash
kubectl apply -f allow-dns.yaml     # egress to k8s-app=kube-dns in kube-system on UDP and TCP 53, for all pods
./check.sh fixed    # PASS: DNS=ok 10.96.75.184; HTTP[backend...]= 200
```
NetworkPolicies are additive (a union of allows), so adding one never breaks another. Allow TCP 53 too: DNS falls
back to TCP for large responses.

## Prevention
- Ship a DNS-allow policy in the same template as every default-deny egress policy.
- Test policies with a probe that separates DNS from connectivity (this lab's `probe.py`), in CI on kind: kindnet
  enforces NetworkPolicy, as measured in `docs/kubernetes.md`.
- Know your resolver: `ndots`, search domains and timeouts turn one blocked port into minute-long hangs.

## Where the tools help
- **Prometheus:** CoreDNS metrics are scraped by this stack (`kubernetes-service-endpoints`); blocked queries
  never reach CoreDNS, so the useful signal is the *absence* of requests from the namespace. Client-side errors are
  in the logs.
- **Health MCP server:** not applicable (it inspects hosts, not cluster networking); a host-level DNS failure would
  show up in `journal_errors` as a noisy source.
