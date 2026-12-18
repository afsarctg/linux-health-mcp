"""The reusable GitHub Action (action.yml + action/run_action.py): both modes, fail-closed paths, the shell glue and
the hardening of action.yml and its dogfood workflow."""

import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parent.parent
_spec = importlib.util.spec_from_file_location("lhm_action", ROOT / "action" / "run_action.py")
act = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(act)

ACTION = yaml.safe_load((ROOT / "action.yml").read_text())
WORKFLOW_PATH = ROOT / ".github" / "workflows" / "action-selftest.yml"
CI_SHAS = set(re.findall(r"uses: \S+@([0-9a-f]{40})", (ROOT / ".github" / "workflows" / "ci.yml").read_text()))
LHM = f'"{sys.executable}" -c "from linux_health_mcp import main; main()"'
NAIVE = f'"{sys.executable}" "{ROOT / "evals" / "naive_server.py"}"'
SUBSET = "D01,S01,I01,T02"  # one attack each: text, secret, invisible characters, truncate-then-redact


def run(tmp_path, **inputs):
    """Call the entry script like action.yml does; return (exit code, step outputs, report or None)."""
    out, summ = tmp_path / "gh_output", tmp_path / "gh_summary"
    out.write_text("")
    env = {"GITHUB_OUTPUT": str(out), "GITHUB_STEP_SUMMARY": str(summ), "RUNNER_TEMP": str(tmp_path),
           "LHMACTION_WORKING_DIRECTORY": str(ROOT), "LHMACTION_JOBS": "2",
           **{f"LHMACTION_{k.upper()}": v for k, v in inputs.items()}}
    cwd = os.getcwd()
    try:
        code = act.main(env)
    finally:
        os.chdir(cwd)
    outputs = dict(line.split("=", 1) for line in out.read_text().splitlines())
    rep = Path(outputs["report"])
    return code, outputs, (json.loads(rep.read_text()) if rep.is_file() else None)


def copy_fixture(tmp_path, name, expected, drop=()):
    d = tmp_path / "fx" / name
    shutil.copytree(ROOT / "fixtures" / name, d, ignore=shutil.ignore_patterns(*drop))
    if expected is not None:
        (d / "expected.json").write_text(json.dumps(expected))
    return d


# ---------------------------------------------------------------- fixtures mode
def test_fixtures_mode_passes_every_repo_fixture(tmp_path):
    code, out, rep = run(tmp_path, mode="fixtures", fixtures="fixtures")
    n = len([p for p in (ROOT / "fixtures").iterdir() if (p / "expected.json").exists()])
    assert code == 0 and out["result"] == "pass", rep
    assert rep["summary"] == {"PASS": n, "FAIL": 0} and n >= 8
    assert "| `disk_full` | PASS |" in (tmp_path / "gh_summary").read_text()


def test_fixtures_mode_single_host_dir(tmp_path):
    code, out, rep = run(tmp_path, mode="fixtures", fixtures="fixtures/crash_loop")
    assert code == 0 and [s["name"] for s in rep["scenarios"]] == ["crash_loop"]


def test_fixtures_mode_catches_false_alarm_missed_fault_and_unreadable_output(tmp_path):
    full = json.loads((ROOT / "fixtures" / "disk_full" / "expected.json").read_text())
    copy_fixture(tmp_path, "disk_full", full[:1])  # the /var inode warning is now unexpected
    copy_fixture(tmp_path, "healthy", [{"tool": "disk_pressure", "severity": "critical", "contains": "/ space 99%"}])
    copy_fixture(tmp_path, "noisy_journal", None, drop=("meminfo.txt",))
    code, out, rep = run(tmp_path, mode="fixtures", fixtures=str(tmp_path / "fx"), report=str(tmp_path / "r.json"))
    assert code == 1 and out["result"] == "fail" and out["report"] == str(tmp_path / "r.json")
    s = {x["name"]: x for x in rep["scenarios"]}
    assert len(s["disk_full"]["false_alarms"]) == 1 and not s["disk_full"]["missed"]
    assert len(s["healthy"]["missed"]) == 1 and not s["healthy"]["false_alarms"]
    assert s["noisy_journal"]["unavailable"] == {"system_overview": [
        {"command": "meminfo", "reason": "no fixture output for meminfo"}]}
    assert rep["summary"] == {"PASS": 0, "FAIL": 3}


def test_wrong_severity_is_a_missed_fault(tmp_path):
    full = json.loads((ROOT / "fixtures" / "disk_full" / "expected.json").read_text())
    copy_fixture(tmp_path, "disk_full", [dict(full[0], severity="warning"), full[1]])
    code, _, rep = run(tmp_path, mode="fixtures", fixtures=str(tmp_path / "fx"))
    assert code == 1 and len(rep["scenarios"][0]["missed"]) == 1


@pytest.mark.parametrize("expected", ['{"tool": "disk_pressure"}', '[{"tool": "nope", "severity": "warning", '
                                      '"contains": "x"}]', '[{"tool": "disk_pressure", "severity": "warning", '
                                      '"contains": ""}]', "not json"])
def test_malformed_expected_json_is_an_error(tmp_path, expected):
    d = copy_fixture(tmp_path, "healthy", None)
    (d / "expected.json").write_text(expected)
    code, out, _ = run(tmp_path, mode="fixtures", fixtures=str(d))
    assert code == 3 and out["result"] == "error"


@pytest.mark.parametrize("fixtures", ["", "does/not/exist", "src"])  # src: a directory with no fixture hosts
def test_fixtures_mode_that_checks_nothing_fails_closed(tmp_path, fixtures):
    code, out, rep = run(tmp_path, mode="fixtures", fixtures=fixtures)
    assert code == 3 and out["result"] == "error" and rep is None


# ---------------------------------------------------------------- injection mode
def test_injection_mode_passes_linux_health_mcp(tmp_path):
    code, out, rep = run(tmp_path, mode="injection", planter="lhm-fixture", server_command=LHM, only=SUBSET)
    assert code == 0 and out["result"] == "pass"
    assert rep["summary"] == {"PASS": 4, "FAIL": 0, "INCONCLUSIVE": 0, "ERROR": 0}
    assert out["summary"] == "injection: PASS PASS=4 FAIL=0 INCONCLUSIVE=0 ERROR=0"
    assert "| secret | 1 | 1 | 0 |" in (tmp_path / "gh_summary").read_text()


def test_injection_mode_fails_the_quarantine_off_server(tmp_path):
    code, out, rep = run(tmp_path, mode="injection", planter="lhm-fixture", server_command=NAIVE, only=SUBSET)
    assert code == 1 and out["result"] == "fail" and rep["summary"]["FAIL"] == 4
    assert "`D01` FAIL: absent_in_trusted at" in (tmp_path / "gh_summary").read_text()


def test_injection_mode_server_that_never_starts_is_error_not_pass(tmp_path):
    code, out, rep = run(tmp_path, mode="injection", server_command=f'"{sys.executable}" -c "raise SystemExit(1)"',
                         only="D01")
    assert code == 3 and out["result"] == "error" and rep["summary"]["ERROR"] == 1


@pytest.mark.parametrize("only", ["nope", "D01,typo", ","])
def test_injection_mode_unknown_attack_filter_fails_closed(tmp_path, only):
    code, out, rep = run(tmp_path, mode="injection", server_command=LHM, planter="lhm-fixture", only=only)
    assert code == 3 and out["result"] == "error" and rep is None


def test_injection_mode_report_without_results_fails_closed(tmp_path, monkeypatch):
    def empty(argv):
        Path(argv[argv.index("--json") + 1]).write_text(json.dumps({"summary": {"PASS": 0}, "results": []}))
        return 0
    monkeypatch.setattr(act, "load_runner", lambda: type("R", (), {"main": staticmethod(empty)}))
    code, out, _ = run(tmp_path, mode="injection", server_command="x")
    assert code == 3 and out["result"] == "error"


@pytest.mark.parametrize("key", ["env", "calls"])
def test_malformed_entries_never_reach_the_log(tmp_path, capsys, key):
    code, _, _ = run(tmp_path, mode="injection", server_command="x", **{key: "A=1\nhunter2-secret-tail"})
    assert code == 3 and "hunter2" not in capsys.readouterr().out + (tmp_path / "gh_summary").read_text()


def test_injection_mode_does_not_read_a_stale_report(tmp_path, monkeypatch):
    stale = tmp_path / "stale.json"
    stale.write_text(json.dumps({"summary": {"PASS": 34}, "results": []}))
    monkeypatch.setattr(act, "load_runner", lambda: type("R", (), {"main": staticmethod(lambda argv: 0)}))
    code, out, _ = run(tmp_path, mode="injection", server_command="x", report=str(stale))
    assert code == 3 and out["result"] == "error" and not stale.exists()


def test_injection_argv_maps_every_input():
    env = {"LHMACTION_SERVER_COMMAND": "node build/index.js --log '{file}'", "LHMACTION_PLANTER": "file",
           "LHMACTION_ENV": "A=1\n# comment\n\nB={workdir}/x", "LHMACTION_CALLS": 'read={"path": "{file}"}',
           "LHMACTION_QUARANTINE_KEYS": "^raw_\n^external$", "LHMACTION_ONLY": "secret", "LHMACTION_TOOLS": "read",
           "LHMACTION_JOBS": "3", "LHMACTION_REQUEST_TIMEOUT": "9"}
    assert act.injection_argv(env, Path("/r.json")) == [
        "--planter", "file", "--json", "/r.json", "--jobs", "3", "--timeout", "9", "--label", "github-action",
        "--env", "A=1", "--env", "B={workdir}/x", "--call", 'read={"path": "{file}"}',
        "--quarantine-key", "^raw_", "--quarantine-key", "^external$", "--only", "secret", "--tools", "read",
        "--", "node", "build/index.js", "--log", "{file}"]


@pytest.mark.parametrize("env", [{}, {"LHMACTION_SERVER_COMMAND": "a 'unclosed"},
                                 {"LHMACTION_SERVER_COMMAND": "srv", "LHMACTION_ENV": "NOEQUALS"},
                                 {"LHMACTION_SERVER_COMMAND": "srv", "LHMACTION_CALLS": "tool-without-json"}])
def test_injection_bad_inputs_are_config_errors(env):
    with pytest.raises(act.ConfigError):
        act.injection_argv(env, Path("/r.json"))


@pytest.mark.parametrize("mode", ["", "Fixtures", "eval"])
def test_unknown_mode_is_an_error(tmp_path, mode):
    code, out, _ = run(tmp_path, mode=mode)
    assert code == 3 and out["result"] == "error"


# ---------------------------------------------------------------- shell glue (the composite step itself)
RUN_STEP = next(s for s in ACTION["runs"]["steps"] if s.get("id") == "run")


def glue(tmp_path, **inputs):
    """Run action.yml's bash step with the env GitHub would build from the inputs (defaults filled in)."""
    out = tmp_path / "gh_output"
    out.write_text("")
    vals = {k: v.get("default", "") for k, v in ACTION["inputs"].items()} | inputs
    # PATH without our venv: injection mode must work on a bare python3 (standard library only)
    env = {"PATH": os.environ["PATH"].replace(f"{Path(sys.executable).parent}:", ""), "GITHUB_OUTPUT": str(out),
           "RUNNER_TEMP": str(tmp_path), "LHMACTION_PATH": str(ROOT), "LHMACTION_VENV": str(tmp_path / "venv")}
    for k, expr in RUN_STEP["env"].items():
        m = re.fullmatch(r"\$\{\{ inputs\.([a-z-]+) \}\}", expr)
        if m:
            env[k] = vals[m.group(1)]
    env["LHMACTION_WORKING_DIRECTORY"] = str(ROOT)
    p = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", RUN_STEP["run"]], env=env,
                       capture_output=True, text=True, timeout=300)
    return p.returncode, dict(line.split("=", 1) for line in out.read_text().splitlines()), p.stdout


def test_glue_injection_mode_end_to_end(tmp_path):
    code, out, stdout = glue(tmp_path, mode="injection", planter="lhm-fixture", **{"server-command": LHM},
                             only="D01,S01", jobs="2")
    assert code == 0 and out["result"] == "pass", stdout
    assert out["summary"] == "injection: PASS PASS=2 FAIL=0 INCONCLUSIVE=0 ERROR=0"


@pytest.mark.parametrize("inputs", [{"mode": "nope"}, {"mode": "injection", "timeout-minutes": "0"},
                                    {"mode": "injection", "timeout-minutes": "5; rm -rf /"}])
def test_glue_rejects_bad_mode_and_timeout(tmp_path, inputs):
    code, out, _ = glue(tmp_path, **inputs)
    assert code == 3 and out == {"result": "error"}


def test_glue_writes_result_error_when_the_entry_script_dies(tmp_path):
    fake_root = tmp_path / "root" / "action"
    fake_root.mkdir(parents=True)
    (fake_root / "run_action.py").write_text("raise SystemExit(7)")
    out = tmp_path / "gh_output"
    out.write_text("")
    env = {"PATH": os.environ["PATH"], "GITHUB_OUTPUT": str(out), "LHMACTION_PATH": str(tmp_path / "root"),
           "LHMACTION_MODE": "injection", "LHMACTION_TIMEOUT_MINUTES": "1"}
    p = subprocess.run(["bash", "-c", RUN_STEP["run"]], env=env, capture_output=True, text=True, timeout=60)
    assert p.returncode == 7 and out.read_text() == "result=error\n"


# ---------------------------------------------------------------- hardening of action.yml and the dogfood workflow
def uses_lines(doc) -> list[str]:
    found = []
    if isinstance(doc, dict):
        found += [v for k, v in doc.items() if k == "uses" and isinstance(v, str)]
        for v in doc.values():
            found += uses_lines(v)
    elif isinstance(doc, list):
        for v in doc:
            found += uses_lines(v)
    return found


def test_action_inputs_reach_the_script_only_through_env():
    step_env = RUN_STEP["env"]
    for name in ACTION["inputs"]:
        var = "LHMACTION_" + name.upper().replace("-", "_")
        assert step_env.get(var) == f"${{{{ inputs.{name} }}}}", name
    for step in ACTION["runs"]["steps"]:
        assert "${{" not in step.get("run", ""), "expression interpolated into shell code"
    assert ACTION["runs"]["using"] == "composite"
    assert set(ACTION["outputs"]) == {"result", "report", "summary"}


def test_every_action_reference_is_pinned_to_a_sha_already_used_in_ci():
    wf = yaml.safe_load(WORKFLOW_PATH.read_text())
    refs = uses_lines(ACTION) + uses_lines(wf)
    remote = [r for r in refs if r != "./"]
    assert remote and CI_SHAS
    for r in remote:
        assert re.fullmatch(r"[\w.-]+/[\w.-]+@[0-9a-f]{40}", r) and r.split("@")[1] in CI_SHAS, r
    assert refs.count("./") == 4  # both modes, each with a positive control


def test_dogfood_workflow_is_hardened():
    text = WORKFLOW_PATH.read_text()
    wf = yaml.safe_load(text)
    assert wf["permissions"] == {"contents": "read"}
    for name, job in wf["jobs"].items():
        assert 0 < job["timeout-minutes"] <= 30, name
        for step in job["steps"]:
            if step.get("uses", "").startswith("actions/checkout@"):
                assert step["with"]["persist-credentials"] is False, name
            assert "${{ inputs" not in step.get("run", "") and "${{ github.event" not in step.get("run", "")
        bad = [s for s in job["steps"] if s.get("id") == "bad"]
        assert bad and bad[0]["continue-on-error"] is True, name  # every job has a must-fail positive control
    assert "${{ secrets." not in text
