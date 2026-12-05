# Lab 07: image pull failure (wrong tag)

> Practice lab, written for this repository. Not a record of a real incident.

**Scenario.** A Deployment was bumped to `registry.k8s.io/pause:v3.10`. The pod never starts.

This is the only lab that contacts a registry (`registry.k8s.io`), on purpose. The fixed image (`pause:3.10`)
is already on every kind node, so the fix needs no download.

```bash
./break.sh            # namespace lab-07: Deployment web
./check.sh fault
```

## What you see
```
$ kubectl -n lab-07 get pods
NAME                   READY   STATUS         RESTARTS   AGE
web-84f496fd78-ng5l5   0/1     ErrImagePull   0          5s     # alternates with ImagePullBackOff
```

## Hypotheses
1. The image name or tag does not exist (typo, wrong prefix, tag deleted).
2. The node cannot reach the registry (DNS, proxy, firewall, outage).
3. The registry refuses us (private image without `imagePullSecrets`, expired credentials, rate limit).

All three look identical in `get pods`. The kubelet's event text tells them apart.

## Evidence
```
$ kubectl -n lab-07 describe pod <pod> | sed -n '/Events/,$p'     # trimmed
  Normal   Pulling  Pulling image "registry.k8s.io/pause:v3.10"
  Warning  Failed   Failed to pull image "registry.k8s.io/pause:v3.10": rpc error: code = NotFound desc = failed
                    to pull and unpack image "registry.k8s.io/pause:v3.10": failed to resolve reference
                    "registry.k8s.io/pause:v3.10": registry.k8s.io/pause:v3.10: not found
  Warning  Failed   Error: ErrImagePull
  Normal   BackOff  Back-off pulling image "registry.k8s.io/pause:v3.10"
  Warning  Failed   Error: ImagePullBackOff
```
How to read the message:
| text in the event | meaning |
|---|---|
| `code = NotFound` ... `not found` | the registry answered: this name:tag does not exist (hypothesis 1) |
| `dial tcp ...: i/o timeout`, `no such host` | the node cannot reach the registry (2) |
| `401 Unauthorized`, `403 Forbidden`, `pull access denied` | credentials / permissions (3) |
| `429 Too Many Requests`, `toomanyrequests` | registry rate limit (3) |

To confirm which tags exist, list them from a machine with registry access (for example `crane ls
registry.k8s.io/pause` or `skopeo list-tags docker://registry.k8s.io/pause`), or check the image on the node:
`docker exec lhm-control-plane crictl images | grep pause` shows `3.10`.

## Root cause
The tag is `3.10`; `v3.10` does not exist. Many projects prefix tags with `v`, this one does not.

## Fix
```bash
kubectl -n lab-07 set image deployment/web web=registry.k8s.io/pause:3.10
kubectl -n lab-07 rollout status deployment/web
./check.sh fixed    # PASS: Ready, image=registry.k8s.io/pause:3.10, restarts=0
```

## Prevention
- Pin images by digest (`image@sha256:...`) after resolving the tag once, in CI; a digest cannot be mistyped into
  something that exists but is wrong, and it cannot move.
- Validate image references in CI before deploy (`crane digest <ref>` fails on a missing tag).
- Use `imagePullPolicy: IfNotPresent` with immutable tags; mirror critical images to a registry you control.

## Where the tools help
- **Prometheus:** `kube_pod_container_status_waiting_reason{namespace="lab-07", reason=~"ErrImagePull|ImagePullBackOff"}`
  (kube-state-metrics pods collector) is the alertable signal.
- **Health MCP server:** not applicable (no host fault involved).
