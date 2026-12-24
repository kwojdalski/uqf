"""Regressions from the 2026-12-17 bug hunt of python/uqs (ledger IDs in each test name)."""

from __future__ import annotations

import pytest
import typer

from uqs.cli.summary import summary_columns
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import compress, hdb_migrate, snapshots


def test_v6_v9_a_bad_or_blank_columns_value_is_a_usage_error_like_a_bad_sort(log_text):
    for bad in ("bogus", " , "):
        with pytest.raises(typer.Exit) as exc:
            summary_columns.resolve_columns(bad)
        assert exc.value.exit_code == 2, bad


def test_v13_a_table_whose_partitions_are_all_at_target_has_no_row():
    part = {"table": "t", "status": "act", "partition": "2026.01.01", "compress": [],
            "decompress": [], "compressed": ["a"], "bytes_now": 1, "bytes_after": 1}  # fmt: skip
    assert compress.by_table([part]) == []


def test_v14_a_table_or_column_name_may_have_capitals():
    assert hdb_migrate._name("lastPx") == "lastPx"
    with pytest.raises(UqsError):
        hdb_migrate._name("1x")


def test_v17_a_snapshot_id_with_a_trailing_newline_is_not_an_id():
    with pytest.raises(UqsUsageError):
        snapshots.show(None, "markout_5cefbe2bdcc61b7f\n")  # ty: ignore[invalid-argument-type]


@pytest.mark.parametrize("name", ["a.b", "x+y", "a-b", "1x"])
def test_w10_a_process_name_with_an_awk_regex_metacharacter_is_refused(name):
    from uqs.stack import carriable

    with pytest.raises(UqsError, match="must be letters, digits and _"):
        carriable.refuse_unsafe_override("rdb1", "procname", name)


def test_w11_only_the_note_the_edit_wrote_is_stripped():
    from uqs.cli.target.target_edit import _strip_note

    note = "# uqs: bad\n# uqs: fix it\n"
    assert _strip_note(note + "# uqs: mine\nx = 1\n", note) == "# uqs: mine\nx = 1\n"
    assert _strip_note("# uqs: mine\nx = 1\n", "") == "# uqs: mine\nx = 1\n"


def test_w16_profile_show_strips_the_names_it_is_given():
    from typer.testing import CliRunner

    from uqs.cli import app

    result = CliRunner().invoke(app, ["profile", "show", "all, crypto"])
    assert result.exit_code == 0, result.output


def test_w21_a_child_killed_by_a_signal_exits_with_the_shells_128_plus_n(monkeypatch, tmp_path):
    from uqs.preset import execute, store

    killed = tmp_path / "python"
    killed.write_text("#!/bin/sh\nkill -TERM $$\n")
    killed.chmod(0o755)
    monkeypatch.setattr(execute.sys, "executable", str(killed))
    r = store.run("sig", "job list")
    assert execute.execute(r, ["job", "list"], machine_root=tmp_path) == 143


def test_s7_a_q_child_that_prints_bytes_that_are_not_utf8_is_a_refusal_not_a_decode_crash(
    tmp_path,
):
    from uqs.stack import runs

    fake_q = tmp_path / "q"
    fake_q.write_text("#!/bin/sh\nprintf 'caf\\351\\n'\nexit 1\n")
    fake_q.chmod(0o755)
    paths = type("P", (), {"repo_root": tmp_path})()
    with pytest.raises(UqsError, match="failed"):
        runs._query(paths, "t", tmp_path, False, (), fake_q, {})  # ty: ignore[invalid-argument-type]


def test_s1_an_attached_runs_utc_log_time_is_not_given_this_machines_offset(monkeypatch):
    from uqs.cli.fleet.logs import lines_document

    monkeypatch.setenv("TZ", "Asia/Tokyo")
    import time

    time.tzset()
    row = {"time": "2026.12.17D11:07:43.695859000", "loglevel": "INFO", "id": "lifecycle",
           "message": "hello"}  # fmt: skip
    assert lines_document([row], "utc")["lines"][0]["time"].endswith("+00:00")
    assert lines_document([row])["lines"][0]["time"].endswith("+09:00")
