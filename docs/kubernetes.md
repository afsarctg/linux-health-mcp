# Running on Kubernetes (kind)

Week 4: the server's test suite and a fixture health report run as a hardened Kubernetes Job on a local
[kind](https://kind.sigs.k8s.io/) cluster. `k8s/verify.sh` builds everything and **asserts** each security property;
it exits non-zero if any check fails.

```bash
./k8s/verify.sh                               # create cluster if missing, build, load, apply, run, assert
export KUBECONFIG=~/.kube/kind-lhm.yaml       # then use kubectl --context kind-lhm ...
./k8s/teardown.sh                             # delete the lhm cluster (one container) and nothing else
```
Needs: Docker, `kind` (v0.33.0 used; release binary, sha256 checked against the official `.sha256sum`), `kubectl`.

## Why kind, not k3s
k3s installs a system-wide systemd service and changes host networking (iptables, its own CNI) on the machine. kind runs
the whole cluster inside one Docker container: no system-wide install, no service, nothing on the host network except
the API server on `127.0.0.1:16443`, and `kind delete cluster --name lhm` removes it completely. For a test bed on a
shared workstation, that is the safer choice. The Kubernetes API and manifests are the same.

## What is deployed
| file | object | why |
|---|---|---|
| `k8s/kind-config.yaml` | 1-node cluster `lhm` | API server pinned to `127.0.0.1:16443` (loopback only); no port mappings |
| `k8s/00-namespace.yaml` | Namespace `lhm` | Pod Security Admission `enforce: restricted`: the API server refuses non-compliant pods |
| `k8s/10-serviceaccount.yaml` | ServiceAccount `lhm-runner` | `automountServiceAccountToken: false` and **no** Role/RoleBinding: the pod holds no API credential |
| `k8s/20-limits.yaml` | ResourceQuota + LimitRange | the namespace can never use more than 1 CPU / 1 GiB; every container gets defaults, max 250m / 256Mi |
| `k8s/30-networkpolicy.yaml` | NetworkPolicy `default-deny-all` | no ingress, no egress (not even DNS); the workload needs no network |
| `k8s/40-job.yaml` | Job `lhm-selftest` | runs pytest, proves its own uid + read-only root, then `python -m linux_health_mcp.report /app/fixtures/disk_full` |
| `k8s/tests/*` | test objects | privileged pod (must be rejected), egress probe, control namespace without a policy |

The image is the existing sandbox `Dockerfile`, tagged `linux-health-mcp:k8s`, loaded with `kind load docker-image`
and run with `imagePullPolicy: Never` (no registry involved). The Job uses fixture mode (`LHM_FIXTURE`) only: it never
inspects the node it runs on.

## Why each securityContext field matters
| field | value | what it prevents |
|---|---|---|
| `runAsNonRoot` + `runAsUser` | `true`, `65534` | running as root. The image says `USER nobody` (a name); the kubelet can only verify non-root from a numeric uid, so the uid is set explicitly |
| `readOnlyRootFilesystem` | `true` | an attacker writing tools or changing code inside the container. Writable space is only `/tmp` |
| `emptyDir /tmp` `sizeLimit` | `64Mi` | filling the node's disk through the one writable path; the pod is evicted past the limit |
| `allowPrivilegeEscalation` | `false` | setuid binaries or file capabilities raising privileges (sets the `no_new_privs` flag) |
| `capabilities.drop` | `[ALL]` | any root-like kernel power (raw sockets, chown, mount, ...) |
| `seccompProfile` | `RuntimeDefault` | the container runtime's syscall filter blocks rarely needed, risky syscalls |
| `privileged` | `false` | full access to host devices; PSA `restricted` rejects it anyway |
| `resources.limits` | 250m CPU / 256Mi | a runaway process starving the node (killed at the memory limit) |
| `activeDeadlineSeconds` / `backoffLimit` | 1800 / 0 | a hung or crash-looping Job running forever |
| `automountServiceAccountToken` | `false` | a compromised pod reading a token and calling the Kubernetes API |
| `enableServiceLinks` | `false` | leaking other services' addresses into the environment |

## NetworkPolicy: is it actually enforced? (measured, not assumed)
NetworkPolicy objects do nothing unless the CNI enforces them. kind's default CNI here is
`kindest/kindnetd:v20260820-69b56db7` (kind v0.33.0). Measured 2026-12-05 with a pod that opens one TCP connection to
`1.1.1.1:443` (an IP, so DNS is not involved):

| where | policy | result |
|---|---|---|
| namespace `lhm-control` | none | `EGRESS=open` (connected) |
| namespace `lhm` | policy deleted | `EGRESS=open` (connected) |
| namespace `lhm` | `default-deny-all` | `TimeoutError: timed out` (blocked) |

So kindnet in this version **does enforce** NetworkPolicy egress. `verify.sh` re-checks this on every run, and treats
"control pod could not connect either" as a FAIL (inconclusive), so a machine with no internet cannot produce a false PASS.
Enforcement depends on the kindnet release, so re-measure after changing the kind version.

## Measured result (2026-12-05, kind v0.33.0, Kubernetes v1.37.0)
```
RES  | CHECK                              | EVIDENCE
PASS | API server loopback only           | 127.0.0.1:16443
PASS | Job succeeded                      | succeeded=1
PASS | Runs as non-root                   | runAsNonRoot=true, UID=65534
PASS | Root FS read-only                  | / mounted ro; write: Read-only file system
PASS | pytest inside pod                  | 85 passed in 20.99s
PASS | Fixture report (disk_full)         | critical: / space 97%
PASS | No SA token mounted                | mounts: /tmp
PASS | No RBAC for workload SA            | bindings=0, can-i get pods=no
PASS | PSA rejects privileged pod         | forbidden: violates PodSecurity "restricted:latest"
PASS | Egress blocked by NetworkPolicy    | control: EGRESS=open; lhm: TimeoutError: timed out
== 10/10 PASS
```
Node footprint after the run: ~750 MiB RAM (`docker stats`, one container `lhm-control-plane`).

**The checks can fail (negative tests, same day):** with `readOnlyRootFilesystem: false` the root-FS check FAILED
(`ROOTFS=rw`); with the policy reduced to `policyTypes: [Ingress]` the egress check FAILED (`lhm: EGRESS=open`).
The first version of the root-FS check only tried to write to `/app` and passed even with a writable root, because
`/app` is owned by root and uid 65534 got "Permission denied". It now reads the mount flag from `/proc/mounts` and
requires the error to be "Read-only file system".

## CKA practice on this cluster
Run `export KUBECONFIG=~/.kube/kind-lhm.yaml` first. Answers are in comments; try before reading.
1. **Inspect a Job's pod and its logs.** Find the pod the Job created and print the fixture report.
   `# kubectl -n lhm get pods -l job-name=lhm-selftest; kubectl -n lhm logs job/lhm-selftest | tail -30`
2. **Pod Security Admission.** Try to run a root pod in `lhm` and read the rejection; then check which labels cause it.
   `# kubectl -n lhm run root --image=linux-health-mcp:k8s --image-pull-policy=Never --dry-run=server -- sleep 1`
   `# kubectl get ns lhm --show-labels`
3. **RBAC.** Prove the workload identity has no rights, then grant read-only pod access with a Role + RoleBinding,
   test it, and delete both.
   `# kubectl auth can-i list pods -n lhm --as=system:serviceaccount:lhm:lhm-runner`
   `# kubectl -n lhm create role pod-reader --verb=get,list --resource=pods; kubectl -n lhm create rolebinding r --role=pod-reader --serviceaccount=lhm:lhm-runner`
4. **NetworkPolicy.** Delete `default-deny-all`, rerun `k8s/tests/egress-probe.yaml` in `lhm`, see it connect; re-apply
   the policy and see it time out. Then write a policy that allows egress only to UDP/TCP 53 on kube-dns.
5. **Limits and quota.** Create a pod asking for 2 CPUs in `lhm` and read why it is refused (LimitRange max); then
   `kubectl describe limitrange,quota -n lhm` and work out how many 250m pods fit under the quota.
6. **CronJob.** Turn the Job into a CronJob that runs every 15 minutes (`kubectl create cronjob --dry-run=client -o yaml`
   as a starting point, then paste the Job's pod template), trigger one run manually with
   `kubectl -n lhm create job --from=cronjob/<name> manual-1`.
7. **Troubleshooting.** Edit a copy of `40-job.yaml` to use `imagePullPolicy: Always`, apply it under a new name, and
   find the reason it never starts (`kubectl describe pod`, `kubectl get events -n lhm --sort-by=.lastTimestamp`).
8. **Node and control plane.** List the static pod manifests on the node:
   `# docker exec lhm-control-plane ls /etc/kubernetes/manifests` and find the API server's `--enable-admission-plugins`.
