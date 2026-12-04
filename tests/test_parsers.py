from linux_health_mcp import parsers


def test_df_skips_header_and_dashes():
    text = "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 100 97 3 97% /\nnone 0 0 0 - /sys\n"
    assert parsers.parse_df(text) == [parsers.Mount("/dev/sda1", "/", 97)]


def test_df_keeps_mountpoints_with_spaces():
    text = "h\n/dev/sdc 10 5 5 50% /mnt/my disk\n"
    assert parsers.parse_df(text)[0].mountpoint == "/mnt/my disk"


def test_restarts_keeps_highest_counter():
    t = ("2026 h systemd[1]: api.service: Scheduled restart job, restart counter is at 2.\n"
         "2026 h systemd[1]: api.service: Scheduled restart job, restart counter is at 9.\n")
    assert parsers.parse_restarts(t) == {"api.service": 9}


def test_failed_units_handles_empty_and_bullet():
    assert parsers.parse_failed_units("") == []
    assert parsers.parse_failed_units("● backup.service loaded failed failed x\n") == ["backup.service"]


def test_journal_errors_groups_by_source():
    t = ("2026-12-05T10:00:00+00:00 h postgres[1]: FATAL: a\n"
         "2026-12-05T10:00:01+00:00 h postgres[1]: FATAL: b\n"
         "-- No entries --\n"
         "2026-12-05T10:00:02+00:00 h kernel: oops\n")
    total, counts, sample = parsers.parse_journal_errors(t)
    assert total == 3 and counts["postgres"] == 2 and sample["postgres"] == "FATAL: a"
