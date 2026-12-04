"""Executors run an allowlisted command by key and return its stdout.

- LocalExecutor: runs the fixed argv with subprocess (no shell, timeout, minimal env).
- FixtureExecutor: replays fixture outputs (generated in real Ubuntu formats) from fixtures/<scenario>/<key>.txt, so tests and
  evals never touch a live machine.
Both refuse unknown keys before doing anything (fail closed).
"""

from __future__ import annotations

import os
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from .commands import argv_for


@dataclass(frozen=True)
class CommandResult:
    key: str
    ok: bool
    stdout: str
    error: str = ""


class Executor(Protocol):
    def run(self, key: str) -> CommandResult: ...


class LocalExecutor:
    def __init__(self, timeout_s: float = 10.0) -> None:
        self.timeout_s = timeout_s

    def run(self, key: str) -> CommandResult:
        argv = argv_for(key)  # raises CommandNotAllowed first
        env = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LC_ALL": "C", "SYSTEMD_COLORS": "0"}
        try:
            p = subprocess.run(argv, capture_output=True, text=True, timeout=self.timeout_s, env=env, check=False)
        except FileNotFoundError:
            return CommandResult(key, False, "", f"{argv[0]} not found on this host")
        except subprocess.TimeoutExpired:
            return CommandResult(key, False, "", f"timed out after {self.timeout_s}s")
        # systemctl/journalctl return non-zero for "nothing found" in some cases; stdout is still valid.
        return CommandResult(key, p.returncode == 0 or bool(p.stdout), p.stdout, p.stderr.strip()[:500])


class FixtureExecutor:
    def __init__(self, scenario_dir: str | os.PathLike[str]) -> None:
        self.dir = Path(scenario_dir)
        if not self.dir.is_dir():
            raise FileNotFoundError(f"fixture scenario not found: {self.dir}")

    def run(self, key: str) -> CommandResult:
        argv_for(key)  # same allowlist gate as the real executor
        f = self.dir / f"{key}.txt"
        if not f.exists():
            return CommandResult(key, False, "", f"no fixture output for {key}")
        return CommandResult(key, True, f.read_text())


def executor_from_env() -> Executor:
    """LHM_FIXTURE=<scenario dir> replays a fixture; otherwise run on the local host."""
    fx = os.environ.get("LHM_FIXTURE")
    return FixtureExecutor(fx) if fx else LocalExecutor()
