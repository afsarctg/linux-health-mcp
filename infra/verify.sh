#!/usr/bin/env bash
# Verify the deployed GCP stack from outside, through the APIs and an IAP SSH session. Prints a PASS/FAIL table and
# exits non-zero if any check fails. Read-only except for the SSH login itself (gcloud adds your OS Login key).
#   GCP_PROJECT_ID=<project> ./infra/verify.sh
set -uo pipefail
P="${GCP_PROJECT_ID:?set GCP_PROJECT_ID}"
ZONE="${GCP_ZONE:-us-central1-a}"
VM="${LHM_VM:-lhm-1}"
REPO="afsarctg/linux-health-mcp"
REPO_ID="1484359592"
OWNER_ID="84567138"
export CLOUDSDK_CORE_PROJECT="$P"
rows=() ; fails=0
check() { # name, PASS|FAIL, detail
  rows+=("$(printf '%-4s | %-38s | %s' "$2" "$1" "$3")")
  [ "$2" = PASS ] || fails=$((fails + 1))
}
j() { python3 -I -c "import json,sys; d=json.load(sys.stdin); $1"; }

inst=$(gcloud compute instances describe "$VM" --zone "$ZONE" --format=json 2>&1) || { echo "cannot describe $VM: $inst"; exit 1; }

st=$(j 'print(d["status"])' <<<"$inst")
[ "$st" = RUNNING ] && check "VM running" PASS "$st" || check "VM running" FAIL "$st"

mt=$(j 'print(d["machineType"].rsplit("/",1)[-1])' <<<"$inst")
[ "$mt" = e2-micro ] && check "machine type e2-micro" PASS "$mt" || check "machine type e2-micro" FAIL "$mt"

z=$(j 'print(d["zone"].rsplit("/",1)[-1])' <<<"$inst")
case "$z" in us-central1-?|us-west1-?|us-east1-?) check "zone in Always Free regions" PASS "$z";; *) check "zone in Always Free regions" FAIL "$z";; esac

prov=$(j 's=d["scheduling"]; print(s.get("provisioningModel","STANDARD"), "preemptible" if s.get("preemptible") else "standard", "gpus=%d" % len(d.get("guestAccelerators",[])))' <<<"$inst")
[ "$prov" = "STANDARD standard gpus=0" ] && check "non-preemptible, no GPU" PASS "$prov" || check "non-preemptible, no GPU" FAIL "$prov"

disk_src=$(j 'print(d["disks"][0]["source"].rsplit("/",1)[-1]); assert len(d["disks"])==1' <<<"$inst")
disk=$(gcloud compute disks describe "$disk_src" --zone "$ZONE" --format=json | j 'print(d["type"].rsplit("/",1)[-1], d["sizeGb"])')
read -r dtype dsize <<<"$disk"
{ [ "$dtype" = pd-standard ] && [ "$dsize" -le 30 ]; } && check "1 disk, pd-standard <= 30 GB" PASS "$dtype ${dsize} GB" || check "1 disk, pd-standard <= 30 GB" FAIL "$disk"

ext=$(j 'n=d["networkInterfaces"]; print(sum(len(i.get("accessConfigs",[]))+len(i.get("ipv6AccessConfigs",[])) for i in n))' <<<"$inst")
[ "$ext" = 0 ] && check "no external IP (v4 or v6)" PASS "access configs: 0" || check "no external IP (v4 or v6)" FAIL "access configs: $ext"

net=$(j 'print(d["networkInterfaces"][0]["network"].rsplit("/",1)[-1])' <<<"$inst")
ip=$(j 'print(d["networkInterfaces"][0]["networkIP"])' <<<"$inst")
fw=$(gcloud compute firewall-rules list --format=json)
fwres=$(NET="$net" j '
import os
d=[r for r in d if r["network"].rsplit("/",1)[-1]==os.environ["NET"] and r["direction"]=="INGRESS" and not r.get("disabled")]
allow=[r for r in d if r.get("allowed")]
ok = len(allow)==1 and allow[0]["sourceRanges"]==["35.235.240.0/20"] and allow[0]["allowed"]==[{"IPProtocol":"tcp","ports":["22"]}] and not allow[0].get("sourceTags")
print(("OK " if ok else "BAD ") + "; ".join("%s %s<-%s" % (r["name"], r["allowed"], r["sourceRanges"]) for r in allow))' <<<"$fw")
case "$fwres" in OK*) check "ingress: only IAP 35.235.240.0/20:22" PASS "net=$net ${fwres#OK }";; *) check "ingress: only IAP 35.235.240.0/20:22" FAIL "${fwres}";; esac

# External TCP probe from this machine. The VM has no public address, so probe the only address it has.
probe() { timeout 5 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null && echo open || echo closed; }
p22=$(probe "$ip" 22); p80=$(probe "$ip" 80)
{ [ "$p22" = closed ] && [ "$p80" = closed ]; } && check "external probe tcp/22, tcp/80 fail" PASS "$ip: 22 $p22, 80 $p80" || check "external probe tcp/22, tcp/80 fail" FAIL "$ip: 22 $p22, 80 $p80"

osl=$(j 'm={i["key"]:i["value"] for i in d["metadata"].get("items",[])}; print(m.get("enable-oslogin"), m.get("block-project-ssh-keys"))' <<<"$inst")
[ "$osl" = "TRUE TRUE" ] && check "OS Login on, project keys blocked" PASS "$osl" || check "OS Login on, project keys blocked" FAIL "$osl"

# On the VM, through IAP (no public IP needed): timer state and the newest report.
remote='echo LHM-BEGIN; systemctl is-active lhm-report.timer; systemctl show lhm-report.service -p Result --value; python3 -I -c "import json,time; d=json.load(open(\"/var/lib/lhm/report.json\")); print(int(time.time())-d[\"generated_at\"], d[\"worst_severity\"], len(d[\"findings\"]), \",\".join(sorted(d[\"tools\"])))"; sudo -n journalctl -u lhm-report.service -o cat -n 50 --no-pager | python3 -I -c "import sys; print(sum(1 for l in sys.stdin if l.startswith(\"{\")))"'
out=$(gcloud compute ssh "$VM" --zone "$ZONE" --tunnel-through-iap --quiet --command "$remote" -- -o ConnectTimeout=30 2>/dev/null) ; rc=$?
mapfile -t L <<<"${out#*LHM-BEGIN$'\n'}"
[ $rc = 0 ] && [ "${L[0]:-}" = active ] && check "timer active (via IAP SSH)" PASS "lhm-report.timer ${L[0]}, last run ${L[1]:-?}" || check "timer active (via IAP SSH)" FAIL "rc=$rc ${L[0]:-no output}"
read -r age sev nf tools <<<"${L[2]:-}"
{ [ -n "${age:-}" ] && [ "$age" -lt 1200 ] && [ "$tools" = "disk_pressure,journal_errors,service_health,system_overview" ]; } \
  && check "report JSON present, < 20 min old" PASS "age ${age}s, worst=$sev, findings=$nf, 4 tools" || check "report JSON present, < 20 min old" FAIL "${L[2]:-missing}"
{ [ -n "${L[3]:-}" ] && [ "${L[3]}" -ge 1 ]; } && check "report lines in journal" PASS "${L[3]} JSON line(s)" || check "report lines in journal" FAIL "${L[3]:-0}"

num=$(gcloud projects describe "$P" --format='value(projectNumber)')
bill=$(gcloud billing projects describe "$P" --format=json)
ba=$(j 'print(d.get("billingAccountName","").split("/")[-1], d.get("billingEnabled"))' <<<"$bill")
read -r acct enabled <<<"$ba"
[ "$enabled" = True ] && check "billing linked" PASS "billingEnabled=True" || check "billing linked" FAIL "$ba"
bud=$(gcloud billing budgets list --billing-account="$acct" --format=json 2>&1)
budres=$(j "
m=[b for b in d if 'projects/$num' in b.get('budgetFilter',{}).get('projects',[])]
ok=[b for b in m if b['amount'].get('specifiedAmount',{}).get('units')=='1' and b['amount']['specifiedAmount'].get('currencyCode')=='USD' and sorted(t['thresholdPercent'] for t in b['thresholdRules'])==[0.5,0.9,1.0]]
print(('OK ' if ok else 'BAD ')+(ok[0]['name'].rsplit('/',1)[-1] if ok else str(len(m))+' budget(s) for project'))" <<<"$bud" 2>&1)
case "$budres" in OK*) check "budget USD 1 at 50/90/100%" PASS "${budres#OK }";; *) check "budget USD 1 at 50/90/100%" FAIL "$budres";; esac

keys=0
for sa in $(gcloud iam service-accounts list --format='value(email)'); do
  n=$(gcloud iam service-accounts keys list --iam-account "$sa" --managed-by=user --format='value(name)' | wc -l)
  keys=$((keys + n))
done
[ "$keys" = 0 ] && check "no user-managed SA keys" PASS "0 keys" || check "no user-managed SA keys" FAIL "$keys keys"

cond=$(gcloud iam workload-identity-pools providers describe github-oidc --location=global --workload-identity-pool=github --format='value(attributeCondition)')
case "$cond" in *"assertion.repository_id == '$REPO_ID'"*"repository_owner_id == '$OWNER_ID'"*"endsWith(':environment:gcp')"*"refs/heads/main"*) check "WIF limited to repo + env gcp/PR" PASS "$REPO (id $REPO_ID)";; *) check "WIF limited to repo + env gcp/PR" FAIL "$cond";; esac

printf '%-4s | %-38s | %s\n' RES CHECK DETAIL; printf -- '-----+----------------------------------------+---------\n'
printf '%s\n' "${rows[@]}"
echo "checks: ${#rows[@]}, failed: $fails"
[ "$fails" = 0 ]
