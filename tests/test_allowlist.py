import pytest

from linux_health_mcp.commands import COMMANDS, CommandNotAllowed, argv_for
from linux_health_mcp.executor import FixtureExecutor, LocalExecutor

FORBIDDEN = ["rm", "reboot", "cat /etc/shadow", "loadavg; rm -rf /", "", "../loadavg", "LOADAVG"]
WRITE_VERBS = {"rm", "mv", "cp", "dd", "kill", "reboot", "shutdown", "tee", "chmod", "chown", "sh", "bash"}
WRITE_SUBCOMMANDS = {"start", "stop", "restart", "enable", "disable", "mask", "kill", "reload", "--vacuum-size", "--rotate"}


@pytest.mark.parametrize("key", FORBIDDEN)
def test_unknown_keys_refused_by_both_executors(key, tmp_path, monkeypatch):
    # U1: never let a destructive-looking key reach a real process, even if the gate were broken
    import subprocess

    def boom(*a, **k):
        raise AssertionError(f"subprocess.run reached with {a!r}")
    monkeypatch.setattr(subprocess, "run", boom)
    with pytest.raises(CommandNotAllowed):
        LocalExecutor().run(key)
    with pytest.raises(CommandNotAllowed):
        FixtureExecutor(tmp_path).run(key)


def test_allowlist_is_read_only():
    for key, argv in COMMANDS.items():
        assert argv[0] not in WRITE_VERBS, key
        assert not WRITE_SUBCOMMANDS.intersection(argv), key
        assert all(";" not in a and "|" not in a and "&" not in a for a in argv), key


def test_allowlist_cannot_be_mutated_at_runtime():
    import linux_health_mcp.commands as c
    assert not any(isinstance(v, dict) for k, v in vars(c).items() if not k.startswith("__"))  # no mutable dict behind the view
    with pytest.raises(TypeError):
        COMMANDS["evil"] = ("rm", "-rf", "/")  # type: ignore[index]
    with pytest.raises(CommandNotAllowed):
        argv_for("evil")
