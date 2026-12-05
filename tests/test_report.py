"""The fixture report CLI used by the Kubernetes Job."""

import json
import subprocess
import sys
from pathlib import Path

from linux_health_mcp.report import main

FIX = Path(__file__).parent.parent / "fixtures"


def test_report_disk_full_finds_the_critical_disk_fault(capsys):
    assert main([str(FIX / "disk_full")]) == 0
    out = json.loads(capsys.readouterr().out)
    assert out["scenario"] == "disk_full"
    assert out["worst_severity"] == "critical"
    assert any(f["tool"] == "disk_pressure" and "/ space 97%" in f["summary"] for f in out["findings"])
    assert set(out["tools"]) == {"system_overview", "disk_pressure", "service_health", "journal_errors"}


def test_report_healthy_has_no_findings(capsys):
    assert main([str(FIX / "healthy")]) == 0
    out = json.loads(capsys.readouterr().out)
    assert out["findings"] == [] and out["worst_severity"] == "ok"


def test_report_rejects_missing_scenario_and_bad_usage(capsys):
    assert main([str(FIX / "no_such_scenario")]) == 2
    assert main([]) == 2


def test_report_runs_as_module():
    p = subprocess.run([sys.executable, "-m", "linux_health_mcp.report", str(FIX / "crash_loop")],
                       capture_output=True, text=True, check=True)
    assert json.loads(p.stdout)["worst_severity"] == "critical"
