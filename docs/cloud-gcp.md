# Cloud deploy: one Always Free VM on Google Cloud, with Terraform

The server checks the health of the machine it runs on. Here it is deployed to a real cloud VM: one Always Free
`e2-micro` that produces a health report on itself every 15 minutes, written to `/var/lib/lhm/report.json` and the
systemd journal. Terraform defines everything. A GitHub Actions workflow applies it through Workload Identity Federation, so no
service-account key exists anywhere (the workflow has not run on GitHub yet; its identities were proven locally, see Verify). The VM has no public IP and no open inbound port. Expected cost: **$0/month**
(see the table below).

## Architecture
```
GitHub Actions ──OIDC token──> Google STS (pool "github": repo id pinned; env "gcp" on main, or PRs)
   │                                │ short-lived token
   │ terraform plan/apply           v
   │                         lhm-deploy SA (env gcp, main only)   lhm-plan SA (PRs, read-only)
                             (VM runs as a third SA, lhm-vm: read the artifacts bucket only)
   v
GCS bucket <project>-tfstate (versioned, public access prevention enforced)
GCS bucket <project>-artifacts (hash-pinned wheels) ──Private Google Access──> VM lhm-1
                                                                  e2-micro, us-central1-a, Debian 13,
VPC "lhm", subnet 10.10.0.0/28                                    pd-standard 10 GB, Shielded VM,
  firewall: allow tcp/22 from 35.235.240.0/20 (IAP) only          no external IP, OS Login,
            deny all other ingress                                systemd timer -> report.json + journal
Billing budget USD 1, alerts at 50/90/100%
```

There are two stacks:
- `infra/bootstrap/` is applied once, **locally, by the project owner** (`bootstrap.sh`). It holds the budget (created
  before anything else), the APIs, the two buckets, the network and firewall, the three service accounts and the
  Workload Identity pool. The firewall lives here deliberately. The CI identity cannot create or change firewall rules,
  networks, addresses, routers (NAT), buckets, project IAM or service-account keys, so a compromised workflow cannot
  open a port or add a billable resource. Its VM rights are a custom role (`lhmVmDeployer`: create, get, delete,
  set metadata/labels/tags/service account, start and stop instances; create, get and delete disks), bound with an IAM
  condition to the instance and boot disk named `lhm-1`. It has no `addAccessConfig`, `setMachineType` or
  `attachDisk`. On the state bucket, CI can touch only objects under `main/`, never the bootstrap state.
- `infra/main/` is applied by CI (or locally): the VM, its startup script and the wheel objects. The cost guardrails
  are constants in code, not variables: `e2-micro`, `pd-standard`, 10 GB, STANDARD provisioning, no `access_config`.
  The zone and region are validated against the three Always Free regions.

How the VM installs the package with no internet route: `infra/main/build-wheelhouse.sh` downloads the exact wheels of
`linux-health-mcp==0.1.0` and its dependencies (CPython 3.13, x86_64) with `pip --require-hashes` against
`files/requirements.txt`, which was compiled with `uv pip compile --generate-hashes`. Terraform uploads them to the
artifacts bucket. At boot, the VM fetches them through Private Google Access. It refuses the `uv` wheel unless its
sha256 is pinned, and then runs `uv pip install --offline --no-index --require-hashes`. The requirements files travel
in the instance metadata, not in the bucket, so a wheel swapped in the bucket fails the hash check.

The report runs as an unprivileged `lhm` user (only extra group: systemd-journal) under systemd sandboxing: `PrivateNetwork=yes`,
`ProtectSystem=strict`, an empty capability set, `NoNewPrivileges` and `MemoryMax=256M`. It calls the package's
allowlisted, shell-free `LocalExecutor` through a real in-memory MCP client (`infra/main/files/lhm_report.py`).

## Cost (prices fetched 2026-12-06)
| Item | What we use | Free tier / price (source) | Expected |
|---|---|---|---|
| Compute | 1 x e2-micro, us-central1, non-preemptible | "1 non-preemptible e2-micro VM instance per month in one of the following US regions: Oregon: us-west1 . Iowa: us-central1 . South Carolina: us-east1" [1] | $0 |
| Boot disk | 10 GB pd-standard | "30 GB-months standard persistent disk" [1] | $0 |
| Image | Debian 13 (debian-cloud) | Premium (charged) images are RHEL, SLES, Ubuntu Pro, Windows Server, SQL Server; Debian is not one [3] | $0 |
| External IP | **none** | "Static and ephemeral IP addresses in use on standard VM instances $0.005 / 1 hour"; free tier "limited to one hour per month per account" [2] (about $3.60/month if we had one) | $0 |
| Cloud NAT | **none** | NAT IPs are $0.005/hour plus NAT charges [2] | $0 |
| Egress | VM has no internet route; IAP SSH only | "1 GB of outbound data transfer from North America ... per month" [1]. IAP TCP forwarding: "at no charge" [5] | $0 |
| Cloud Storage | state (KB) + wheels (27 MB); about 30 writes per apply, 30 reads per boot | "5 GB-months of regional storage (US regions only) ... 5,000 Class A ... 50,000 Class B Operations per month" [1]. Bucket-to-VM in the same region is free ("Data moves within the same location") [4] | $0 |
| WIF, IAM, service accounts | pool, provider, 3 SAs | "All use of Identity and Access Management API is free of charge" [6] | $0 |
| Budget | 1 alert-only budget | Budgets alert; they **do not cap spend** [7] | $0 |
| Cloud Logging | nothing shipped (the VM's scope is `devstorage.read_only`, so the guest agent cannot write logs) | n/a | $0 |

The budget is USD 1 at the billing-account level, scoped to this project, with alerts to the billing admins at 50%,
90% and 100%. **It alerts; it does not stop anything** [7]. The hard stop is `infra/destroy.sh`.

Sources (all fetched 2026-12-06):
[1] https://cloud.google.com/free/docs/free-cloud-features (redirects to docs.cloud.google.com; "Last updated 2026-12-04")
[2] https://cloud.google.com/vpc/network-pricing (External IP address pricing)
[3] https://cloud.google.com/compute/disks-image-pricing (Premium images)
[4] https://cloud.google.com/storage/pricing (Data transfer within Google Cloud)
[5] https://cloud.google.com/iap/pricing
[6] https://cloud.google.com/iam/pricing
[7] https://cloud.google.com/billing/docs/how-to/budgets ("Setting an alerts-only budget doesn't automatically cap ...")

Why there is no external IP: an ephemeral IPv4 address on a standard VM is billed beyond 1 hour per month [2], which
would exceed the USD 1 budget. Cloud NAT is billed too. Private Google Access (a subnet flag) reaches Cloud Storage and
OS Login without either. An external **IPv6** address on a VM is not charged [2] and would allow OS updates from the
internet. It is not used here because github.com has no IPv6 and the design goal was zero public addresses.

## Threat model (short)
| Threat | Control |
|---|---|
| Stolen CI credential | None to steal: OIDC tokens are short-lived and minted per job. 0 repository secrets, 0 SA keys (verify.sh checks every SA). |
| Another repo, fork or branch deploys | The pool condition pins the numeric `repository_id` and `repository_owner_id` (rename-proof) and accepts only two kinds of token: a `gcp` environment job whose `ref` is `refs/heads/main` (role `deploy`), or a pull-request job (role `plan`). The role is derived from the sub's suffix, which is the same in GitHub's classic `repo:OWNER/REPO:...` format and its newer `repo:OWNER@ID/REPO@ID:...` format (this repo uses the newer one). The service accounts are bound to `principalSet://.../attribute.ci_role/deploy` and `.../plan`. The CEL was tested against 10 sample tokens, including both formats, another branch, another environment, other IDs and an `xgcp` suffix trick. Environment `gcp` can be deployed only from `main`. Fork PRs get no OIDC token. |
| Malicious PR runs `terraform plan` code | The planner SA is read-only: `roles/compute.viewer`, artifacts read, and main-state read. It does not get `roles/viewer`, because the buckets' default convenience binding lets every project viewer read objects, which would include the bootstrap state. The plan runs with `-lock=false`. |
| CI reads or rewrites the bootstrap state (which defines CI's own rights) | State object grants are IAM-conditioned on `objects/main/`. A list-only custom role (`lhmStateList`) covers the backend's bucket-level list call. Tested: both SAs get 403 reading or writing `bootstrap/`, and 200 on `main/`. |
| Compromised workflow opens a port or adds cost | The deployer cannot touch the firewall, network, IPs, NAT, buckets or IAM. The subnet role is custom (`compute.subnetworks.use` only), so it cannot attach an external IP. Budget alerts are the backstop. |
| Internet attacks the VM | No public address. Ingress is allowed only from the IAP range on tcp/22; everything else is denied. SSH requires IAP + OS Login IAM. |
| Supply chain (PyPI, uv) | Every wheel is sha256-pinned and checked twice (CI download, VM install). The install runs offline from our bucket. Actions are pinned to full SHAs. Terraform 1.17.3 is pinned, and providers are pinned by `.terraform.lock.hcl`. |
| Report process abused | Allowlisted read-only commands, no shell, unprivileged user, no network access (empty network namespace), read-only filesystem. |
| Unpatched OS (no internet route) | Accepted risk, mitigated by zero inbound exposure. The image family `debian-13` is resolved on every apply, so a redeploy rebuilds the VM on the newest image. |

## Deploy
One-time setup (owner, locally; requires gcloud + terraform >= 1.10):
```bash
GCP_BILLING_ACCOUNT=<id> TERRAFORM=terraform ./infra/bootstrap/bootstrap.sh     # budget first, then the rest
```
Then set the repository variables from `terraform output` (in `infra/bootstrap`): `GCP_PROJECT_ID`, `GCP_REGION`,
`GCP_TF_STATE_BUCKET`, `GCP_WIF_PROVIDER`, `GCP_DEPLOY_SA`, `GCP_PLAN_SA`. Create the environment `gcp` with a
deployment branch policy that allows `main` only. No secrets are needed.

CI: a PR that touches `infra/main/` gets a read-only plan. To deploy, go to Actions > deploy-gcp > Run workflow on
`main` and check "apply".

Locally:
```bash
cd infra/main && ./build-wheelhouse.sh
export TF_VAR_project_id=<project> GOOGLE_OAUTH_ACCESS_TOKEN=$(gcloud auth print-access-token)
terraform init -backend-config="bucket=<project>-tfstate" && terraform plan -out=tfplan && terraform apply tfplan
```

## Verify
`GCP_PROJECT_ID=<project> ./infra/verify.sh` runs 16 checks through the APIs and one IAP SSH session, and prints a
PASS/FAIL table:
- the VM is running and is an e2-micro in an allowed zone, non-preemptible, with no GPU;
- it has one pd-standard disk of 30 GB or less;
- it has no external IPv4 or IPv6 address;
- the only ingress allow rule is IAP to tcp/22;
- a TCP probe from your machine to the VM's address on ports 22 and 80 fails;
- OS Login is enabled;
- the timer is active, and the report JSON is less than 20 minutes old and covers all 4 tools;
- report lines are in the journal;
- billing is linked;
- the USD 1 budget exists with alerts at 50/90/100%;
- there are 0 user-managed SA keys;
- the WIF condition is pinned to this repo.

Before CI had run (the workflow requires a push), the CI identities were proven locally by impersonation, a permission
granted only for the test and then removed:
- `terraform plan` as lhm-plan (`-lock=false`) and as lhm-deploy both returned "No changes".
- `terraform apply -replace` of the VM **as lhm-deploy** succeeded with the narrowed role (destroy 55 s, create 26 s).
- Negative, as lhm-deploy:
  - creating an instance named `lhm-2` got 403;
  - reading `bootstrap/default.tfstate` and writing under `bootstrap/` got 403;
  - creating a service-account key got 403;
  - `testIamPermissions` granted none of firewall create/update, network/address/router/forwarding-rule create,
    `useExternalIp`, `addAccessConfig`, `setMachineType`, `attachDisk`, bucket create, SA key create, or project
    `setIamPolicy`.

**First real finding.** On a fresh Debian 13 VM, the report said `critical: google-oslogin-cache.service is in failed
state`. The unit's log says "Failure getting users, quitting", and the unit still fails when re-run after boot. SSH
through OS Login works regardless, because the NSS module queries the metadata server live and the cache is only a
fallback. Google's OS Login troubleshooting page calls the sibling message ("Failure getting groups") harmless at VM
creation. The finding is left visible on purpose: the tool reports what is on the host and does not silence findings. On a later rebuild
(the third VM that day, after an OS Login user existed) the report was `worst=ok, findings=0`, which suggests the
failure happens only at first boot.

## Destroy
```bash
GCP_PROJECT_ID=<project> ./infra/destroy.sh            # destroys the VM + wheel objects (compute cost -> 0)
GCP_PROJECT_ID=<project> ./infra/destroy.sh --project  # also shuts down the whole project (asks you to type its id)
```
After `--project`, the budget remains on the billing account. Delete it in Billing > Budgets & alerts.
