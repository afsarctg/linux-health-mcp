"""Audit trail: one JSON line per tool call and per command the server ran on the host.

Enabled with LHM_AUDIT=/path/to/audit.jsonl. Fail closed: if auditing is configured and the log cannot be
written, the tool call fails instead of running unaudited. Log lines never contain raw command output
(only sizes, outcomes, sanitised error text and finding summaries). It is designed not to store log content,
but treat it as sensitive anyway.
"""

from __future__ import annotations

import contextvars
import json
import os
import time
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

from .executor import CommandResult, Executor
from .sanitize import safe_excerpt

_current_call: contextvars.ContextVar[str | None] = contextvars.ContextVar("lhm_call", default=None)


class AuditWriteError(RuntimeError):
    pass


@dataclass
class AuditLog:
    path: Path

    def write(self, event: dict) -> None:
        event = {"ts": datetime.now(timezone.utc).isoformat(timespec="milliseconds"), **event}
        try:
            with self.path.open("a", encoding="utf-8") as f:
                f.write(json.dumps(event, ensure_ascii=True) + "\n")
        except OSError as e:
            raise AuditWriteError(f"audit log not writable ({e}); refusing to run unaudited") from e


def audit_from_env() -> AuditLog | None:
    p = os.environ.get("LHM_AUDIT")
    return AuditLog(Path(p)) if p else None


class AuditingExecutor:
    """Wraps an executor; records every command run under the current tool call."""

    def __init__(self, inner: Executor, log: AuditLog) -> None:
        self.inner, self.log = inner, log

    def run(self, key: str) -> CommandResult:
        # record BEFORE running: if the audit log can't be written, nothing runs (fail closed)
        self.log.write({"event": "command_start", "call_id": _current_call.get(), "key": key})
        t0 = time.monotonic()
        try:
            r = self.inner.run(key)
        except Exception as e:
            self.log.write({"event": "command", "call_id": _current_call.get(), "key": key,
                            "refused": type(e).__name__, "detail": safe_excerpt(str(e), 200)})
            raise
        self.log.write({"event": "command", "call_id": _current_call.get(), "key": key, "ok": r.ok,
                        "stdout_bytes": len(r.stdout), "error": safe_excerpt(r.error, 200),
                        "ms": round((time.monotonic() - t0) * 1000, 1)})
        return r


class ToolCall:
    """Context manager around one tool invocation."""

    def __init__(self, log: AuditLog | None, tool: str) -> None:
        self.log, self.tool, self.id = log, tool, uuid.uuid4().hex[:12]

    def __enter__(self) -> "ToolCall":
        self.token = _current_call.set(self.id)
        self.t0 = time.monotonic()
        if self.log:
            self.log.write({"event": "tool_start", "call_id": self.id, "tool": self.tool})
        return self

    def done(self, result) -> None:
        if self.log:
            findings = [f"{f.severity}: {f.summary}" for f in getattr(result, "findings", [])]
            self.log.write({"event": "tool_end", "call_id": self.id, "tool": self.tool, "findings": findings,
                            "unavailable": [u.command for u in getattr(result, "unavailable", [])],
                            "ms": round((time.monotonic() - self.t0) * 1000, 1)})

    def __exit__(self, exc_type, exc, tb) -> None:
        if exc_type and self.log and exc_type is not AuditWriteError:
            self.log.write({"event": "tool_error", "call_id": self.id, "tool": self.tool, "error": exc_type.__name__})
        _current_call.reset(self.token)
