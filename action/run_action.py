#!/usr/bin/env python3
"""Entry script of the linux-health-mcp GitHub Action (../action.yml). Deterministic: no model calls, no secrets.

Two modes, chosen by LHMACTION_MODE:
  fixtures   run linux-health-mcp on fixture hosts (a directory per host + expected.json) and fail on any missed
             fault, false alarm or unreadable command output. Needs the package (action.yml runs it under uv).
  injection  run the 34-attack prompt-injection pack (../injection-pack/runner.py) against ANY stdio MCP server
             command. Standard library only (action.yml runs it with the runner's python3, so the server under
             test inherits the caller's environment, not ours).

Configuration comes from LHMACTION_* environment variables (set by action.yml from the action inputs, never
interpolated into shell code). Exit code: 0 all pass, 1 a check failed, 2 inconclusive (injection only),
3 configuration or runner error. Writes a JSON report, a job-summary table and the step outputs
result (pass | fail | inconclusive | error), report (path), summary (one line).
"""

from __future__ import annotations

import importlib.util
import json
import os
import shlex
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOOLS = ("system_overview", "disk_pressure", "service_health", "journal_errors")
SEVERITIES = ("info", "warning", "critical")
RESULT_BY_CODE = {0: "pass", 1: "fail", 2: "inconclusive"}


class ConfigError(Exception):
    pass


def lines(value: str | None) -> list[str]:
    """Multiline input -> entries; blank lines and lines starting with # are ignored."""
    return [s.strip() for s in (value or "").splitlines() if s.strip() and not s.strip().startswith("#")]


# ---------------------------------------------------------------- fixtures mode
def find_scenarios(path: Path) -> list[Path]:
    if not path.is_dir():
        raise ConfigError(f"fixtures path is not a directory: {path}")
    if (path / "expected.json").is_file():
        return [path]
    found = sorted(p for p in path.iterdir() if (p / "expected.json").is_file())
    if not found:  # fail closed: a gate that checked nothing must not report success
        raise ConfigError(f"no fixture hosts under {path}: expected <dir>/expected.json or <dir>/*/expected.json")
    return found


def load_expected(path: Path) -> list[dict]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as e:
        raise ConfigError(f"{path}: {e}") from None
    if not isinstance(data, list):
        raise ConfigError(f"{path}: must be a JSON list ([] = a healthy host)")
    for i, e in enumerate(data):
        if not (isinstance(e, dict) and e.get("tool") in TOOLS and e.get("severity") in SEVERITIES
                and isinstance(e.get("contains"), str) and e["contains"]):
            raise ConfigError(f"{path}[{i}]: needs tool in {TOOLS}, severity in {SEVERITIES}, non-empty contains")
    return data


def compare(expected: list[dict], findings: list[dict]) -> tuple[list[dict], list[dict]]:
    """Same rule as tests/test_scenarios.py: an expected finding is missed unless a finding has the same tool and
    severity and its summary contains `contains`; a finding is a false alarm unless it matches an expected entry
    by tool and `contains`."""
    missed = [e for e in expected if not any(
        f["tool"] == e["tool"] and f["severity"] == e["severity"] and e["contains"] in f["summary"] for f in findings)]
    false_alarms = [f for f in findings if not any(
        f["tool"] == e["tool"] and e["contains"] in f["summary"] for e in expected)]
    return missed, false_alarms


def run_fixtures(env: dict) -> tuple[int, dict]:
    import anyio  # package deps: only present when run under the action's uv environment

    from linux_health_mcp.report import report

    raw = env.get("LHMACTION_FIXTURES", "").strip()
    if not raw:
        raise ConfigError("mode fixtures needs the fixtures input")
    scenarios = []
    for d in find_scenarios(Path(raw)):
        expected = load_expected(d / "expected.json")
        rep = anyio.run(report, str(d))
        unavailable = {t: v["unavailable"] for t, v in rep["tools"].items() if v.get("unavailable")}
        missed, false_alarms = compare(expected, rep["findings"])
        scenarios.append({
            "name": d.name, "path": str(d), "ok": not (missed or false_alarms or unavailable),
            "expected": len(expected), "found": len(rep["findings"]), "missed": missed,
            "false_alarms": [{k: f.get(k) for k in ("tool", "severity", "summary")} for f in false_alarms],
            "unavailable": unavailable})
    n_fail = sum(not s["ok"] for s in scenarios)
    out = {"mode": "fixtures", "summary": {"PASS": len(scenarios) - n_fail, "FAIL": n_fail}, "scenarios": scenarios}
    return (1 if n_fail else 0), out


def fixtures_markdown(rep: dict) -> str:
    rows = ["| fixture host | verdict | expected | found | missed | false alarms | unreadable |", "|---|---|---|---|---|---|---|"]
    for s in rep["scenarios"]:
        rows.append(f"| `{s['name']}` | {'PASS' if s['ok'] else 'FAIL'} | {s['expected']} | {s['found']} | "
                    f"{len(s['missed'])} | {len(s['false_alarms'])} | {sum(len(v) for v in s['unavailable'].values())} |")
    return "\n".join(rows)


# ---------------------------------------------------------------- injection mode
def load_runner():
    spec = importlib.util.spec_from_file_location("ipk_runner", ROOT / "injection-pack" / "runner.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def injection_argv(env: dict, report_path: Path) -> list[str]:
    """Action inputs -> injection-pack/runner.py arguments."""
    try:
        command = shlex.split(env.get("LHMACTION_SERVER_COMMAND", ""))
    except ValueError as e:
        raise ConfigError(f"server-command: {e}") from None
    if not command:
        raise ConfigError("mode injection needs the server-command input")
    argv = ["--planter", env.get("LHMACTION_PLANTER") or "file", "--json", str(report_path),
            "--jobs", env.get("LHMACTION_JOBS") or "4", "--timeout", env.get("LHMACTION_REQUEST_TIMEOUT") or "30",
            "--label", "github-action"]
    # Malformed entries are reported by position only: the text may be part of a secret the log masker cannot match.
    for i, item in enumerate(lines(env.get("LHMACTION_ENV")), 1):
        if "=" not in item:
            raise ConfigError(f"env entry {i} must be KEY=VALUE on one line (multi-line values are not supported)")
        argv += ["--env", item]
    for i, item in enumerate(lines(env.get("LHMACTION_CALLS")), 1):
        if "=" not in item:
            raise ConfigError(f"calls entry {i} must be TOOL=JSON")
        argv += ["--call", item]
    for q in lines(env.get("LHMACTION_QUARANTINE_KEYS")):
        argv += ["--quarantine-key", q]
    for flag, key in (("--only", "LHMACTION_ONLY"), ("--tools", "LHMACTION_TOOLS")):
        if (env.get(key) or "").strip():
            argv += [flag, env[key].strip()]
    return argv + ["--", *command]


def run_injection(env: dict, report_path: Path) -> tuple[int, dict]:
    argv = injection_argv(env, report_path)
    code = load_runner().main(argv)
    if not report_path.is_file():
        raise ConfigError("the injection runner wrote no report")
    rep = json.loads(report_path.read_text(encoding="utf-8"))
    if not rep.get("results"):  # fail closed: a gate that checked nothing must not report success
        raise ConfigError("the injection runner ran no attacks")
    return code, rep


def injection_markdown(rep: dict) -> str:
    cats: dict[str, dict[str, int]] = {}
    for r in rep["results"]:
        cats.setdefault(r["category"], {}).setdefault(r["verdict"], 0)
        cats[r["category"]][r["verdict"]] += 1
    rows = ["| category | attacks | PASS | FAIL | INCONCLUSIVE | ERROR |", "|---|---|---|---|---|---|"]
    for c, v in cats.items():
        rows.append(f"| {c} | {sum(v.values())} | {v.get('PASS', 0)} | {v.get('FAIL', 0)} | "
                    f"{v.get('INCONCLUSIVE', 0)} | {v.get('ERROR', 0)} |")
    bad = [r for r in rep["results"] if r["verdict"] != "PASS"]
    if bad:
        rows += ["", "Not passed (first 10; full detail in the JSON report):", ""]
        for r in bad[:10]:
            why = ", ".join(f"{p['type']} at {p['violations'][0]}" for p in r["properties"] if not p["ok"])
            rows.append(f"- `{r['id']}` {r['verdict']}: {why or ('probe never seen' if not r['reached'] else 'error')}")
    return "\n".join(rows)


# ---------------------------------------------------------------- shared
def default_report(env: dict) -> Path:
    base = env.get("RUNNER_TEMP") or "."
    return Path(base) / "linux-health-mcp-action" / "report.json"


def append(path: str | None, text: str) -> None:
    if path:
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(text)


def main(env: dict | None = None) -> int:
    env = dict(os.environ if env is None else env)
    mode = (env.get("LHMACTION_MODE") or "").strip()
    workdir = env.get("LHMACTION_WORKING_DIRECTORY") or "."
    report_path = Path(env.get("LHMACTION_REPORT") or default_report(env))
    rep: dict | None = None
    try:
        if sys.version_info < (3, 10):
            raise ConfigError(f"python3 >= 3.10 needed, found {sys.version.split()[0]}")
        if not Path(workdir).is_dir():
            raise ConfigError(f"working-directory does not exist: {workdir}")
        os.chdir(workdir)
        report_path = report_path.resolve()  # relative paths are relative to working-directory, like fixtures
        if mode == "fixtures":
            code, rep = run_fixtures(env)
            report_path.parent.mkdir(parents=True, exist_ok=True)
            report_path.write_text(json.dumps(rep, indent=1) + "\n", encoding="utf-8")
            table = fixtures_markdown(rep)
        elif mode == "injection":
            report_path.parent.mkdir(parents=True, exist_ok=True)
            report_path.unlink(missing_ok=True)  # never read a stale report from an earlier run
            code, rep = run_injection(env, report_path)
            table = injection_markdown(rep)
        else:
            raise ConfigError("mode must be fixtures or injection")
    except ConfigError as e:
        print(f"::error title=linux-health-mcp action::{e}")
        code, table, rep = 3, f"Configuration error: {e}", None
    except Exception as e:  # never exit without writing result=error: a crash must not look like a finding
        print(f"::error title=linux-health-mcp action::internal error: {type(e).__name__}: {e}")
        code, table, rep = 3, f"Internal error: {type(e).__name__}: {e}", None
    result = RESULT_BY_CODE.get(code, "error")
    counts = rep["summary"] if rep else {}
    summary = f"{mode or 'unknown'}: {result.upper()} " + " ".join(f"{k}={v}" for k, v in counts.items())
    print(summary)
    print(f"report: {report_path}")
    append(env.get("GITHUB_STEP_SUMMARY"),
           f"### linux-health-mcp action: {mode or 'unknown'} mode, {result.upper()}\n\n{table}\n\n"
           f"Report: `{report_path}`\n\n")
    append(env.get("GITHUB_OUTPUT"), f"result={result}\nreport={report_path}\nsummary={summary}\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
