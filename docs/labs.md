# Troubleshooting labs (R1)

Eight hands-on Linux/Kubernetes troubleshooting labs on the local `lhm` kind cluster. Each lab breaks something on
purpose in its own namespace, gives you the symptom, and asks you to find the root cause with evidence, then fix it.
They are **practice labs written for this repository**, not records of real incidents.

Every lab follows the same method: **symptom -> hypotheses -> evidence commands -> root cause -> fix -> prevention.**
The README in each lab folder walks through it with the real (trimmed) output measured on this cluster.

| # | lab | symptom you start from | root cause | skill practised |
|---|---|---|---|---|
| 01 | [crashloop-bad-config](../labs/01-crashloop-bad-config/README.md) | pod restarts over and over | `LISTEN_PORT="8080/tcp"` in a ConfigMap | logs of the previous container, env from ConfigMaps, rollouts |
| 02 | [oomkilled](../labs/02-oomkilled/README.md) | pod restarts, exit code 137 | 96 MiB working set under a 64Mi limit | `lastState`, cgroup memory files, PromQL on working set vs limit |
| 03 | [volume-full](../labs/03-volume-full/README.md) | pod Running but 0/1 Ready, Service has no endpoints | unrotated log filled a 16 MiB volume (ENOSPC) | `df`/`du` in a container, readiness, emptyDir lifetime |
| 04 | [dns-blocked](../labs/04-dns-blocked/README.md) | client logs "Temporary failure in name resolution" | default-deny egress without a DNS (53) exception | separating DNS from connectivity, NetworkPolicy, resolv.conf/ndots |
| 05 | [netpol-missing-egress](../labs/05-netpol-missing-egress/README.md) | client times out, DNS fine | ingress allowed at the backend, egress never allowed at the client | both sides of a NetworkPolicy connection |
| 06 | [probe-wrong-port](../labs/06-probe-wrong-port/README.md) | healthy app restarted every ~10 s, no traffic | liveness/readiness probes on port 9000, app on 8080 | probe events, endpoints, named ports |
| 07 | [image-pull-wrong-tag](../labs/07-image-pull-wrong-tag/README.md) | pod never starts: ErrImagePull | tag `v3.10` does not exist (it is `3.10`) | reading pull errors: not found vs network vs auth |
| 08 | [cpu-throttling-timeout](../labs/08-cpu-throttling-timeout/README.md) | frontend times out; backend Ready, 0 restarts | CPU limit 50m on a CPU-bound handler (CFS throttling) | `cpu.max`/`cpu.stat`, latency vs limits |

## Run them
```bash
./k8s/verify.sh                        # once: cluster + image (prerequisite)
export KUBECONFIG=~/.kube/kind-lhm.yaml
./labs/01-crashloop-bad-config/break.sh       # break one lab
./labs/01-crashloop-bad-config/check.sh fault # confirms the fault is really there (exit 0)
#   ... investigate and fix it yourself ...
./labs/01-crashloop-bad-config/check.sh fixed # exit 0 only when your fix works
./labs/01-crashloop-bad-config/fix.sh         # or apply the reference fix
kubectl delete namespace lab-01               # clean up (break.sh also starts from a clean namespace)
./labs/run-all.sh                      # self-test: every lab broken, checked, fixed, checked, cleaned; PASS/FAIL table
./labs/run-all.sh 03 04                # only some labs
```
`check.sh` is the referee: it does not trust that `fix.sh` ran, it measures the result (the app answers, the
pod has not restarted, the volume stays under 80 %, three requests in a row return within the timeout ...).

## Measured result (2026-12-05, kind v0.33.0, Kubernetes v1.37.0)
Three consecutive full runs, 8/8 PASS each (the second and third back to back, showing the labs are idempotent). The third:
```
== labs/run-all.sh 2026-12-05T19:31Z  k8s v1.37.0  node RAM before=1.846GiB after=1.854GiB
RES  | LAB                            | BREAK | FAULT | FIX   | FIXED | CLEANUP | TIME
PASS | 01-crashloop-bad-config        | PASS  | PASS  | PASS  | PASS  | PASS    |   59s
PASS | 02-oomkilled                   | PASS  | PASS  | PASS  | PASS  | PASS    |   35s
PASS | 03-volume-full                 | PASS  | PASS  | PASS  | PASS  | PASS    |   75s
PASS | 04-dns-blocked                 | PASS  | PASS  | PASS  | PASS  | PASS    |   79s
PASS | 05-netpol-missing-egress       | PASS  | PASS  | PASS  | PASS  | PASS    |   47s
PASS | 06-probe-wrong-port            | PASS  | PASS  | PASS  | PASS  | PASS    |   71s
PASS | 07-image-pull-wrong-tag        | PASS  | PASS  | PASS  | PASS  | PASS    |   17s
PASS | 08-cpu-throttling-timeout      | PASS  | PASS  | PASS  | PASS  | PASS    |   52s
== 8/8 PASS; lab namespaces left: none
```
`node RAM` is the kind node container in `docker stats` (it includes the monitoring stack, which was running).
The labs add no lasting memory: each namespace is deleted at the end of its lab. A full run takes about 7 minutes.

## How to practise (timed, without notes)
1. Pick a lab number at random (`shuf -i 1-8 -n 1`) and do **not** open its README or `app.yaml`.
2. Run `break.sh`, then start a timer. Allowed: `kubectl`, `kubectl exec`, the Kubernetes docs. Not allowed: the
   lab folder.
3. Write down, before you fix anything: the symptom, at least two hypotheses, the command that ruled each one in or
   out, and the root cause in one sentence.
4. Fix it with `kubectl` only (patch, set, apply), never by re-running `break.sh` with edits.
5. Stop the timer when `check.sh fixed` exits 0. Then read the README and compare your path with the method there.
6. Targets: 15 minutes per lab on the first pass, under 5 minutes after a few rounds. Repeat the slowest ones.

Interview variant: explain your investigation out loud while you do it; the hypotheses you rule out matter as much
as the fix.

## Safety design
- **Only the loopback kind cluster `lhm`** (API server on `127.0.0.1:16443`), checked by `labs/lib.sh` before any
  command; anything else aborts with exit 100.
- **Only namespaces `lab-NN`**, created by `lib.sh` with Pod Security `restricted` enforced, a ResourceQuota
  (6 pods, 1 CPU, 768 MiB of limits) and a LimitRange (max 500m / 256Mi per container); every container also
  declares its own requests and limits. Nothing touches `lhm`, `monitoring` or `kube-system`.
- Every pod runs as uid 65534, read-only root filesystem, all capabilities dropped, RuntimeDefault seccomp, no
  service-account token. The app code is plain Python in a ConfigMap, run by the image the repository already builds
  (`linux-health-mcp:k8s`, `imagePullPolicy: Never`); lab 07 pulls from `registry.k8s.io` on purpose.
- The disk-full lab uses a size-limited tmpfs volume (16 MiB), so it never fills the node's real disk.
- Ports used inside pods: 8080 only.

## What was left out, and why
- **Inode exhaustion:** without privileges a pod cannot create a filesystem with few inodes, and the only small
  volume type available (tmpfs via `emptyDir.medium: Memory`) has about 3 million inodes on this node regardless of
  `sizeLimit` (measured with `df -i`). Exhausting that would cost gigabytes of memory, so lab 03 covers space only;
  its README shows the `df -i` check to run in real life.
- **MTU / packet-size faults:** reproducing them honestly needs control of interface MTUs or the CNI, i.e. host
  networking changes. Not done on a shared workstation.
- **Slow dependency** is covered by lab 08 with a real mechanism (CFS throttling), not an artificial `sleep`.

## Where the other tools in this repository help
- **Prometheus** (`observability/`, if installed) already scrapes kube-state-metrics (pods collector) and cAdvisor
  for all namespaces: restart counts, `kube_pod_container_status_last_terminated_reason` (OOMKilled), memory working
  set vs limit, CPU usage. The lab READMEs give the PromQL. cAdvisor's throttling counter is dropped by this stack's
  keep-list; lab 08 says how to add it.
- **Loki** in this stack only collects logs from namespace `lhm` (Alloy's Role and discovery are scoped to it on
  purpose). To search lab logs in Grafana, add the lab namespace to `observability/values/alloy.yaml` (both the Role
  and the discovery block).
- **The health MCP server** inspects a Linux host (systemd units, disks, journal, memory/load), not Kubernetes
  objects. It helps at the node layer underneath these labs: `disk_pressure` is the host-level version of lab 03,
  `system_overview` the host-level view of memory pressure (lab 02), `service_health` the systemd analogue of a crash
  loop (lab 01). In this repository it runs in fixture mode only; it was not pointed at the kind node.
