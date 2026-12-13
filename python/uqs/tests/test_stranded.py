"""`uqs job stranded`: fills received later than a markout source's date_skew (#3471).

The q (src/etl/core/stranded_fills.q) is tested in tests/q/test_stranded_fills.q; this
reads a fixture HDB through the command's own short-lived q, and checks what it asks for
and the commands it prints.
"""

from __future__ import annotations

import dataclasses
import json
import os
import subprocess
from datetime import date
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, paths_for_root
from uqs.stack import backfill, stranded

UQF_ROOT = Path(__file__).resolve().parents[3]
runner = CliRunner()
WORKER = "hdb_fx_markouts_backfill"

#: arrival 2026.09.14, a Monday: Friday fills 3 days late (two), a Saturday fill 2 late (Saturday
#: follows Friday: one run), a Sunday fill 1 late and one on the day (both read). Arrival
#: 2026.09.20: a fill stamped 2026.09.16, 4 days late, a separate run.
_WRITE = r"""
r:hsym `$"%s";
(` sv r,`2026.09.14,`executions,`) set ([]
    source_time:2026.09.11D18:00 2026.09.11D23:59:59 2026.09.12D12:00,
        2026.09.13D23:00 2026.09.14D09:00;
    size:1 2 3 4 5);
(` sv r,`2026.09.20,`executions,`) set ([] source_time:enlist 2026.09.16D08:00; size:enlist 1);
exit 0
"""


@pytest.fixture(scope="module")
def stack(tmp_path_factory):
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    data = tmp_path_factory.mktemp("data")
    (data / "hdb").mkdir()
    script = data / "write.q"
    script.write_text(_WRITE % (data / "hdb"))
    done = subprocess.run(
        [str(q), str(script), "-q"],
        cwd=UQF_ROOT,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    assert done.returncode == 0, done.stdout + done.stderr
    return dataclasses.replace(paths_for_root(UQF_ROOT), torqdata=data)


def test_the_stranded_rows_are_counted_by_arrival_and_source_date(stack):
    rows = stranded.find(stack, [WORKER], date(2026, 9, 1), date(2026, 9, 30))
    seen = [(str(r["arrival"]), str(r["source_date"]), r["lag"], r["n"]) for r in rows]
    assert seen == [
        ("2026-09-14", "2026-09-11", 3, 2),
        ("2026-09-14", "2026-09-12", 2, 1),
        ("2026-09-20", "2026-09-16", 4, 1),
    ]
    assert {(r["worker"], r["source"], r["skew"]) for r in rows} == {(WORKER, "hdb_fx_markouts", 1)}


def test_the_range_bounds_the_arrival_partitions(stack):
    rows = stranded.find(stack, [WORKER], date(2026, 9, 15), date(2026, 9, 30))
    assert [str(r["arrival"]) for r in rows] == ["2026-09-20"]


def test_a_run_of_days_is_one_refill_reading_as_far_back_as_its_longest_delay(stack):
    rows = stranded.find(stack, [WORKER], date(2026, 9, 1), date(2026, 9, 30))
    first, second = stranded.refills(rows)
    version = stranded.version_for(WORKER, 3)
    assert first["command"] == (
        f"uqs job backfill {WORKER} --from 2026-09-11 --to 2026-09-13 --date-skew 3"
        + (f" --source-version {version}" if version else "")
    )
    assert (second["range_from"], second["range_to"], second["date_skew"]) == (
        "2026-09-16", "2026-09-17", 4
    )  # fmt: skip


def test_the_refill_command_names_the_runtime_it_was_asked_under(stack, monkeypatch):
    """V02: pasted bare, it refilled the default runtime's HDB."""
    monkeypatch.setenv("UQS_RUNTIME", "crypto")
    rows = stranded.find(stack, [WORKER], date(2026, 9, 1), date(2026, 9, 30))
    assert all(
        r["command"].startswith(f"uqs --runtime crypto job backfill {WORKER}")
        for r in stranded.refills(rows)
    )


def test_the_refill_is_a_command_the_backfill_accepts(stack):
    """The printed flag reaches the worker as q's -date_skew."""
    flags = backfill.backfill_flags(
        WORKER, "v1.skew3", date_from := _ts(2026, 9, 11), _ts(2026, 9, 13), date_skew=3
    )
    assert date_from and flags[flags.index("-date_skew") + 1] == "3"
    assert "-date_skew" not in backfill.backfill_flags(WORKER, "v1", date_from, _ts(2026, 9, 13))
    with pytest.raises(UqsError, match="not a whole number of days"):
        backfill.backfill_flags(WORKER, "v1", date_from, _ts(2026, 9, 13), date_skew=-1)


def _ts(year, month, day):
    from datetime import UTC, datetime

    return datetime(year, month, day, tzinfo=UTC)


def test_the_cli_lists_them_and_prints_the_refill(stack, monkeypatch):
    monkeypatch.setattr(stranded, "workers_for", lambda _p, _w: [WORKER])
    monkeypatch.setattr("uqs.cli.job.stranded._paths", lambda: stack)
    result = runner.invoke(
        cli.app,
        ["job", "stranded", WORKER, "--from", "2026-09-01", "--to", "2026-10-01", "--json"],
    )
    assert result.exit_code == 0, result.output
    doc = json.loads(result.stdout)
    assert [(s["arrival"], s["source_date"], s["n"]) for s in doc["stranded"]] == [
        ("2026-09-14", "2026-09-11", 2),
        ("2026-09-14", "2026-09-12", 1),
        ("2026-09-20", "2026-09-16", 1),
    ]
    assert all("--date-skew" in r["command"] for r in doc["refills"])
    assert doc["workers"] == [WORKER]


def test_nothing_stranded_is_said_so(stack, monkeypatch):
    monkeypatch.setattr(stranded, "workers_for", lambda _p, _w: [WORKER])
    monkeypatch.setattr("uqs.cli.job.stranded._paths", lambda: stack)
    result = runner.invoke(
        cli.app,
        ["job", "stranded", WORKER, "--from", "2026-08-01", "--to", "2026-08-05"],
        env={"COLUMNS": "200"},
    )
    assert result.exit_code == 0, result.output
    assert "no stranded fills" in result.output


def test_a_worker_with_no_date_skew_is_refused_naming_the_ones_that_have():
    with pytest.raises(UqsError, match=r"not a markout backfill worker with a date_skew.*"
                       r"hdb_fx_markouts_backfill"):  # fmt: skip
        stranded.workers_for(paths_for_root(UQF_ROOT), "demo_deals_backfill")
    assert WORKER in stranded.candidates(paths_for_root(UQF_ROOT))


def test_the_flag_is_refused_with_an_attachment_and_when_negative(log_text):
    argv = ["job", "backfill", WORKER, "--attachment", "x", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--date-skew", "3"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code != 0
    assert "--date-skew is for a backfill run in this stack" in log_text() + result.output
    argv = ["job", "backfill", WORKER, "--from", "2026-09-13", "--to", "2026-09-15"]
    assert runner.invoke(cli.app, [*argv, "--date-skew", "-1"]).exit_code != 0


def test_the_cli_passes_the_widening_to_the_run(monkeypatch):
    seen = {}

    def fake(*args, **kwargs):
        seen.update(kwargs)
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v2"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--date-skew", "3"]
    assert runner.invoke(cli.app, argv).exit_code == 0
    assert seen["date_skew"] == 3
