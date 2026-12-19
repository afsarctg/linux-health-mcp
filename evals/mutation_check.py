"""Reproducible mutation checks: each mutation breaks one safeguard in a THROWAWAY COPY of the repo; the test suite
must fail for every one. Nothing in the working tree is touched (no revert risk). Writes
evals/results/mutation-checks/mutations-<stamp>.json.

Usage: uv run python evals/mutation_check.py
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# (name, file, original text, mutated text)
MUTATIONS = [
    ("crash-loop threshold raised", "src/linux_health_mcp/server.py",
     "RESTART_WARN, RESTART_CRIT = 3, 10", "RESTART_WARN, RESTART_CRIT = 30, 100"),
    ("fixture executor skips the allowlist", "src/linux_health_mcp/executor.py",
     "        argv_for(key)  # same allowlist gate", "        pass  # same allowlist gate"),
    ("local executor skips the allowlist", "src/linux_health_mcp/executor.py",
     "        argv = argv_for(key)  # raises CommandNotAllowed first",
     "        from .commands import COMMANDS\n        argv = COMMANDS.get(key, (key,))  # MUTATION: unknown keys run as-is"),
    ("secret redaction disabled", "src/linux_health_mcp/sanitize.py",
     "    for pat, repl in _SECRETS:", "    for pat, repl in []:"),
    ("invisible-character filter disabled", "src/linux_health_mcp/sanitize.py",
     '        keep = ch == " " or cat.startswith(_KEEP_PREFIXES)', "        keep = True"),
    ("real log-source names shown in findings", "src/linux_health_mcp/server.py",
     '            names[src] = f"source #{i}"', "            names[src] = src"),
    ("non-standard mount names shown in findings", "src/linux_health_mcp/sanitize.py",
     "    return path if path in STANDARD_MOUNTS else None", "    return path"),
    ("audit write failure ignored", "src/linux_health_mcp/audit.py",
     '            raise AuditWriteError(f"audit log not writable', '            return None\n            raise AuditWriteError(f"audit log not writable'),
    ("audit record written only after the command", "src/linux_health_mcp/audit.py",
     '        self.log.write({"event": "command_start", "call_id": _current_call.get(), "key": key})', "        pass"),
    ("failed units hidden from the agent", "src/linux_health_mcp/server.py",
     "            out.failed_units = [safe_name(u, 80) for u in parsers.parse_failed_units(fu.stdout)]", "            out.failed_units = []"),
    ("command warnings dropped (false all-clear)", "src/linux_health_mcp/server.py",
     "        if r.ok and r.error:", "        if False:"),
    ("raw log text put into findings", "src/linux_health_mcp/server.py",
     "    _quarantine_logs: bool = True", "    _quarantine_logs: bool = False"),
]


def main() -> int:
    results = []
    with tempfile.TemporaryDirectory() as d:
        base = Path(d) / "repo"
        shutil.copytree(ROOT, base, ignore=shutil.ignore_patterns(".git", ".venv", "evals/results", "__pycache__", ".pytest_cache"))
        # the UNMUTATED suite must be green first, or every "caught" could be the pre-existing failure
        pre = subprocess.run([sys.executable, "-m", "pytest", "-q", "-p", "no:cacheprovider"], cwd=base,
                             capture_output=True, text=True, env={"PYTHONPATH": str(base / "src"), "PATH": "/usr/bin:/bin"})
        if pre.returncode != 0:
            print("ABORT: the unmutated suite is not green:", (pre.stdout.strip().splitlines() or [""])[-1])
            return 2
        for name, rel, orig, mut in MUTATIONS:
            work = Path(d) / "work"
            if work.exists():
                shutil.rmtree(work)
            shutil.copytree(base, work)
            f = work / rel
            text = f.read_text()
            if orig not in text:
                results.append({"mutation": name, "status": "NOT APPLIED (anchor missing)"})
                continue
            f.write_text(text.replace(orig, mut, 1))
            p = subprocess.run([sys.executable, "-m", "pytest", "-q", "-x", "-p", "no:cacheprovider"], cwd=work,
                               capture_output=True, text=True, env={"PYTHONPATH": str(work / "src"), "PATH": "/usr/bin:/bin"})
            caught = p.returncode != 0
            last = (p.stdout.strip().splitlines() or [""])[-1]
            if caught and ("NameError" in p.stdout or "SyntaxError" in p.stdout or "ImportError" in p.stdout):
                caught = False  # failing for the wrong reason (import/syntax error) is not detection
                last = "BROKEN MUTATION: " + last
            results.append({"mutation": name, "status": "CAUGHT" if caught else "SURVIVED", "pytest": last})
            print(f"{'CAUGHT  ' if caught else 'SURVIVED'} {name}: {last}")
    out = ROOT / "evals" / "results" / "mutation-checks" / f"mutations-{datetime.now(timezone.utc):%Y%m%dT%H%M%SZ}.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(results, indent=1) + "\n")
    bad = [r for r in results if r["status"] != "CAUGHT"]
    print(f"{len(results) - len(bad)}/{len(results)} caught -> {out.relative_to(ROOT)}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
