"""One-shot health report for a fixture host, as JSON on stdout.

    python -m linux_health_mcp.report fixtures/disk_full

Calls the four tools through a real in-memory MCP client (the same path an agent uses), so the
Kubernetes Job and the tests exercise the server, not a shortcut. Fixture-only by design: it
never runs commands on the machine it is started on.
"""

from __future__ import annotations

import json
import sys

import anyio
from mcp import Client

from .executor import FixtureExecutor
from .server import build_server

TOOLS = ("system_overview", "disk_pressure", "service_health", "journal_errors")
RANK = {"info": 0, "warning": 1, "critical": 2}


async def report(scenario_dir: str) -> dict:
    server = build_server(FixtureExecutor(scenario_dir))
    out: dict = {"scenario": scenario_dir.rstrip("/").rsplit("/", 1)[-1], "tools": {}, "findings": []}
    async with Client(server, raise_exceptions=True) as c:
        for tool in TOOLS:
            res = await c.call_tool(tool, {})
            if res.is_error:
                raise RuntimeError(f"{tool} returned an error")
            data = res.structured_content
            out["tools"][tool] = data
            out["findings"] += [dict(f, tool=tool) for f in data["findings"]]
    sev = [f["severity"] for f in out["findings"]]
    out["worst_severity"] = max(sev, key=RANK.__getitem__) if sev else "ok"
    return out


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 1:
        print("usage: python -m linux_health_mcp.report <fixture scenario dir>", file=sys.stderr)
        return 2
    try:
        result = anyio.run(report, args[0])
    except FileNotFoundError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
