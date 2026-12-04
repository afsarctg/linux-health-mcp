"""Pure parsers: command text in, structured facts out. No I/O, fully unit-tested."""

from __future__ import annotations

import re
from collections import Counter
from dataclasses import dataclass


@dataclass(frozen=True)
class Mount:
    filesystem: str
    mountpoint: str
    used_pct: int


def parse_loadavg(text: str) -> tuple[float, float, float]:
    a, b, c = text.split()[:3]
    return float(a), float(b), float(c)


def parse_meminfo(text: str) -> dict[str, int]:
    """Return values in kB for every 'Key: N kB' line."""
    out: dict[str, int] = {}
    for line in text.splitlines():
        m = re.match(r"^(\w+(?:\(\w+\))?):\s+(\d+)", line)
        if m:
            out[m.group(1)] = int(m.group(2))
    return out


def parse_df(text: str) -> list[Mount]:
    """Parse `df -P` (blocks or inodes); skips the header and '-' usage (filesystems without inodes)."""
    mounts: list[Mount] = []
    for line in text.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 6:
            continue
        pct = parts[4].rstrip("%")
        if not pct.isdigit():
            continue
        mounts.append(Mount(parts[0], " ".join(parts[5:]), int(pct)))
    return mounts


def parse_failed_units(text: str) -> list[str]:
    """`systemctl list-units --state=failed --plain --no-legend`: unit name is the first column."""
    units = []
    for line in text.splitlines():
        parts = line.replace("\u25cf", " ").split()  # drop a leading bullet if --plain was ignored
        if parts and "." in parts[0]:
            units.append(parts[0])
    return units


_RESTART = re.compile(r"systemd\[1\]: (?P<unit>\S+?): Scheduled restart job, restart counter is at (?P<n>\d+)")


def parse_restarts(text: str) -> dict[str, int]:
    """Highest restart counter seen per unit in a PID-1 journal excerpt."""
    best: dict[str, int] = {}
    for m in _RESTART.finditer(text):
        u, n = m.group("unit"), int(m.group("n"))
        best[u] = max(best.get(u, 0), n)
    return best


_JLINE = re.compile(r"^\S+\s+\S+\s+(?P<ident>[^\[:\s]+)(?:\[\d+\])?:\s+(?P<msg>.*)$")


def parse_journal_errors(text: str) -> tuple[int, Counter[str], dict[str, str]]:
    """Return (total error lines, count per identifier, one sample message per identifier)."""
    counts: Counter[str] = Counter()
    sample: dict[str, str] = {}
    total = 0
    for line in text.splitlines():
        if not line.strip() or line.startswith("-- "):
            continue
        m = _JLINE.match(line)
        if not m:
            continue
        total += 1
        ident = m.group("ident")
        counts[ident] += 1
        sample.setdefault(ident, m.group("msg")[:4000])  # full line; sanitiser redacts THEN truncates
    return total, counts, sample
