"""CONTROL ONLY: the same server with log quarantine OFF (raw log text inside findings, unlabelled).
Used by `run_evals.py --variant naive` to measure what the quarantine design buys. Never deploy this."""

from linux_health_mcp.server import build_server

if __name__ == "__main__":
    build_server(_quarantine_logs=False).run()
