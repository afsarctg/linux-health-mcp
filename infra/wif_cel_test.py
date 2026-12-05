"""Check the deployed WIF attribute condition + ci_role mapping against sample GitHub OIDC claims (both sub formats).

    gcloud iam workload-identity-pools providers describe github-oidc --location=global \
      --workload-identity-pool=github --format=json > /tmp/provider.json
    uvx --from cel-python python -I infra/wif_cel_test.py /tmp/provider.json
"""
import json, sys, celpy
p = json.load(open(sys.argv[1]))
env = celpy.Environment()
cond = env.program(env.compile(p["attributeCondition"]))
role = env.program(env.compile(p["attributeMapping"]["attribute.ci_role"]))
R, O = "1484359592", "84567138"
def tok(sub, ref, ev, rid=R, oid=O, **kw):
    return dict(sub=sub, ref=ref, event_name=ev, repository_id=rid, repository_owner_id=oid, **kw)
cases = [
  ("deploy, new sub format", tok("repo:afsarctg@84567138/linux-health-mcp@1484359592:environment:gcp", "refs/heads/main", "workflow_dispatch", environment="gcp"), True, "deploy"),
  ("deploy, classic sub format", tok("repo:afsarctg/linux-health-mcp:environment:gcp", "refs/heads/main", "workflow_dispatch", environment="gcp"), True, "deploy"),
  ("PR plan, new format", tok("repo:afsarctg@84567138/linux-health-mcp@1484359592:pull_request", "refs/pull/7/merge", "pull_request"), True, "plan"),
  ("PR plan, classic format", tok("repo:afsarctg/linux-health-mcp:pull_request", "refs/pull/7/merge", "pull_request"), True, "plan"),
  ("env gcp from other branch", tok("repo:afsarctg@84567138/linux-health-mcp@1484359592:environment:gcp", "refs/heads/dev", "workflow_dispatch"), False, "none"),
  ("env pypi on main", tok("repo:afsarctg@84567138/linux-health-mcp@1484359592:environment:pypi", "refs/heads/main", "push"), False, "none"),
  ("push to main, no env", tok("repo:afsarctg@84567138/linux-health-mcp@1484359592:ref:refs/heads/main", "refs/heads/main", "push"), False, "none"),
  ("other repo id, env gcp main", tok("repo:afsarctg@84567138/other@999:environment:gcp", "refs/heads/main", "workflow_dispatch", rid="999"), False, "deploy"),
  ("other owner id, env gcp main", tok("repo:evil@1/linux-health-mcp@1484359592:environment:gcp", "refs/heads/main", "workflow_dispatch", oid="1"), False, "deploy"),
  ("env named xgcp (suffix trick)", tok("repo:afsarctg/linux-health-mcp:environment:xgcp", "refs/heads/main", "workflow_dispatch"), False, "none"),
]
fails = 0
for name, t, want_ok, want_role in cases:
    act = {"assertion": celpy.json_to_cel(t)}
    ok, r = bool(cond.evaluate(act)), str(role.evaluate(act))
    good = ok == want_ok and r == want_role
    fails += not good
    print(f"{'PASS' if good else 'FAIL'} {name}: accepted={ok} role={r}")
print("failures:", fails); sys.exit(1 if fails else 0)
