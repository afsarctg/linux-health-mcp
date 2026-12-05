"""Health report of THIS host (the VM), run by lhm-report.service on a timer.

Calls the four read-only tools through a real in-memory MCP client (the path an agent uses) with the package's
LocalExecutor (fixed allowlisted argv, no shell). Writes the JSON report atomically to the path in argv[1] and one
compact JSON line to stdout, which systemd sends to the journal. LHM_FIXTURE=<dir> replays a fixture host instead
(used by the local test; the VM never sets it).
"""

from __future__ import annotations

import json
import os
import sys
import time

import anyio
from mcp import Client

from linux_health_mcp.executor import executor_from_env
from linux_health_mcp.report import RANK, TOOLS
from linux_health_mcp.server import build_server


async def run() -> dict:
    server = build_server(executor_from_env())
    out: dict = {"generated_at": int(time.time()), "host": "self", "tools": {}, "findings": []}
    async with Client(server, raise_exceptions=True) as c:
        for tool in TOOLS:
            res = await c.call_tool(tool, {})
            if res.is_error:
                raise RuntimeError(f"{tool} returned an error")
            out["tools"][tool] = res.structured_content
            out["findings"] += [dict(f, tool=tool) for f in res.structured_content["findings"]]
    sev = [f["severity"] for f in out["findings"]]
    out["worst_severity"] = max(sev, key=RANK.__getitem__) if sev else "ok"
    return out


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: lhm_report.py <output.json>", file=sys.stderr)
        return 2
    path = sys.argv[1]
    report = anyio.run(run)
    tmp = f"{path}.tmp"
    with open(tmp, "w") as f:
        json.dump(report, f, indent=2, sort_keys=True)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)
    summary = {k: report[k] for k in ("generated_at", "worst_severity")}
    summary["findings"] = [{k: f.get(k) for k in ("tool", "severity", "summary")} for f in report["findings"]]
    print(json.dumps(summary, sort_keys=True), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
