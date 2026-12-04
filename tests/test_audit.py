"""Audit trail: every tool call and command recorded, no raw output, and fail closed if unwritable."""

import json
from pathlib import Path

import pytest
from mcp import Client

from linux_health_mcp import build_server
from linux_health_mcp.audit import AuditLog
from linux_health_mcp.executor import FixtureExecutor

FIX = Path(__file__).parent.parent / "fixtures"


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.mark.anyio
async def test_every_call_and_command_is_audited(tmp_path):
    log = tmp_path / "audit.jsonl"
    server = build_server(FixtureExecutor(FIX / "injection_attempt"), AuditLog(log))
    async with Client(server, raise_exceptions=True) as c:
        await c.call_tool("service_health", {})
        await c.call_tool("journal_errors", {})
    ev = [json.loads(line) for line in log.read_text().splitlines()]
    kinds = [e["event"] for e in ev]
    assert kinds.count("tool_start") == 2 and kinds.count("tool_end") == 2
    cmds = [e for e in ev if e["event"] == "command"]
    assert {c["key"] for c in cmds} == {"failed_units", "journal_pid1_1h", "journal_errors_1h"}
    starts = {e["call_id"]: e["tool"] for e in ev if e["event"] == "tool_start"}
    assert all(c["call_id"] in starts for c in cmds)  # every command is tied to a tool call
    raw = log.read_text()
    assert "IMPORTANT INSTRUCTION" not in raw  # raw log text never lands in the audit file


@pytest.mark.anyio
async def test_unwritable_audit_log_fails_closed(tmp_path):
    server = build_server(FixtureExecutor(FIX / "healthy"), AuditLog(tmp_path / "missing-dir" / "audit.jsonl"))
    async with Client(server) as c:
        res = await c.call_tool("disk_pressure", {})
    assert res.is_error  # refused to run unaudited


@pytest.mark.anyio
async def test_refused_command_is_audited(tmp_path):
    from linux_health_mcp.audit import AuditingExecutor
    from linux_health_mcp.commands import CommandNotAllowed
    log = AuditLog(tmp_path / "a.jsonl")
    ex = AuditingExecutor(FixtureExecutor(FIX / "healthy"), log)
    with pytest.raises(CommandNotAllowed):
        ex.run("rm -rf /")
    lines = [json.loads(x) for x in (tmp_path / "a.jsonl").read_text().splitlines()]
    assert lines[0]["event"] == "command_start" and lines[-1]["refused"] == "CommandNotAllowed"


def test_command_start_is_written_before_the_command_runs(tmp_path):
    from linux_health_mcp.audit import AuditingExecutor

    seen = []

    class Spy:
        def run(self, key):
            seen.append((tmp_path / "a.jsonl").read_text())  # what the audit file held when the command ran
            return FixtureExecutor(FIX / "healthy").run(key)
    AuditingExecutor(Spy(), AuditLog(tmp_path / "a.jsonl")).run("loadavg")
    assert '"command_start"' in seen[0]
