"""The ONLY commands this server may run. Fixed argv, read-only, no shell.

An AI agent never supplies a command line: tools ask for a command by KEY, and the
executor refuses any key not in this table (fail closed). Adding a command means a
code change that is reviewed, never a runtime parameter.
"""

from types import MappingProxyType

COMMANDS = MappingProxyType({
    "loadavg": ("cat", "/proc/loadavg"),
    "meminfo": ("cat", "/proc/meminfo"),
    "nproc": ("nproc",),
    "df_blocks": ("df", "-P", "-k", "-x", "tmpfs", "-x", "devtmpfs", "-x", "squashfs", "-x", "overlay"),
    "df_inodes": ("df", "-P", "-i", "-x", "tmpfs", "-x", "devtmpfs", "-x", "squashfs", "-x", "overlay"),
    "failed_units": ("systemctl", "list-units", "--state=failed", "--plain", "--no-legend", "--no-pager"),
    # systemd (PID 1) messages: "Scheduled restart job, restart counter is at N" reveals crash loops.
    "journal_pid1_1h": ("journalctl", "_PID=1", "--since", "-1h", "--no-pager", "-o", "short-iso", "-n", "2000"),
    "journal_errors_1h": ("journalctl", "-p", "err", "--since", "-1h", "--no-pager", "-o", "short-iso", "-n", "500"),
})  # no named mutable dict behind the read-only view


class CommandNotAllowed(Exception):
    """Raised for any command key that is not on the allowlist."""


def argv_for(key: str) -> tuple[str, ...]:
    try:
        return COMMANDS[key]
    except KeyError:
        raise CommandNotAllowed(f"command {key!r} is not on the read-only allowlist") from None
