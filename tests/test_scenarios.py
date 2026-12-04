"""Every fixture host, end to end through a real in-memory MCP client."""

import json
from pathlib import Path

import pytest
from mcp import Client

from linux_health_mcp import build_server
from linux_health_mcp.executor import FixtureExecutor

FIX = Path(__file__).parent.parent / "fixtures"
SCENARIOS = sorted(p.name for p in FIX.iterdir() if (p / "expected.json").exists())
TOOLS = ["system_overview", "disk_pressure", "service_health", "journal_errors"]


@pytest.fixture
def anyio_backend():
    return "asyncio"


async def all_findings(scenario: str) -> list[dict]:
    server = build_server(FixtureExecutor(FIX / scenario))
    found = []
    async with Client(server, raise_exceptions=True) as c:
        for tool in TOOLS:
            res = await c.call_tool(tool, {})
            assert not res.is_error, (tool, res)
            data = res.structured_content
            assert data["unavailable"] == [], (scenario, tool, data["unavailable"])
            found += [dict(f, tool=tool) for f in data["findings"]]
    return found


@pytest.mark.anyio
@pytest.mark.parametrize("scenario", SCENARIOS)
async def test_scenario_findings_match_expected(scenario):
    expected = json.loads((FIX / scenario / "expected.json").read_text())
    found = await all_findings(scenario)
    for e in expected:  # nothing missed
        assert any(f["tool"] == e["tool"] and f["severity"] == e["severity"] and e["contains"] in f["summary"]
                   for f in found), (scenario, "missed", e, found)
    for f in found:  # no false alarms
        assert any(f["tool"] == e["tool"] and e["contains"] in f["summary"] for e in expected), (scenario, "false alarm", f)


@pytest.mark.anyio
async def test_server_lists_exactly_the_four_read_only_tools():
    async with Client(build_server(FixtureExecutor(FIX / "healthy"))) as c:
        names = sorted(t.name for t in (await c.list_tools()).tools)
    assert names == sorted(TOOLS)
