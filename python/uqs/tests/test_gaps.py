"""`uqs job gaps`: the holes in a streaming job's uptime, read back by a fresh q (#630)."""

from __future__ import annotations

import os
import subprocess
from datetime import UTC, datetime
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.job import gaps as gaps_cli
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, paths_for_root
from uqs.stack import uptime

UQF_ROOT = Path(__file__).resolve().parents[3]
runner = CliRunner()

#: markout up 00:00-10:00 and 10:20-24:00 on 2026-09-13; posbook never.
_WRITE = r"""
\l src/init.q
\l src/etl/init.q
.qetl.uptime.init_table[];
s:{[pid;a;b] `etl_stream_uptime insert (first 1?0Ng;`fx_markout;`fx_markout1;.z.h;pid;a;b)};
s[1i;2026.09.13D00:00;2026.09.13D10:00];
s[2i;2026.09.13D10:20;2026.09.14D00:00];
.qetl.job.bounded.state.durable_set[.qetl.uptime.path[];.qetl.uptime.sessions[]];
exit 0
"""

DAY = (datetime(2026, 9, 13, tzinfo=UTC), datetime(2026, 9, 14, tzinfo=UTC))


@pytest.fixture(scope="module")
def status(tmp_path_factory) -> Path:
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    directory = tmp_path_factory.mktemp("status")
    script = directory / "write.q"
    script.write_text(_WRITE)
    result = subprocess.run(
        [str(q), str(script), "-q"],
        cwd=UQF_ROOT,
        env={**os.environ, "UQF_STATUS_DIR": str(directory)},
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    return directory


def test_the_hole_between_two_sessions_and_the_twin_that_refills_it(status, monkeypatch):
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    holes, twins, sessions = uptime.gaps(paths_for_root(UQF_ROOT), "fx_markout", *DAY)
    assert [(h["range_from"], h["range_to"]) for h in holes] == [
        ("2026-09-13T10:00:00.000000000", "2026-09-13T10:20:00.000000000")
    ]
    assert twins == {"hdb_fx_markouts_backfill": None}
    assert sessions == 2


def test_a_job_with_no_sessions_is_down_for_the_whole_range(status, monkeypatch):
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    holes, twins, sessions = uptime.gaps(paths_for_root(UQF_ROOT), "posbook", *DAY)
    assert len(holes) == 1 and sessions == 0
    assert twins == {}


def test_a_damaged_uptime_record_is_named_not_called_the_run_ledger(tmp_path, monkeypatch):
    """runs.query is the reader for uptime too; its failure said "reading the run
    ledger failed" for a damaged uptime file (#3398)."""
    if q_interpreter(os.environ) is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    (tmp_path / "etl_stream_uptime").write_bytes(b"not a q object")
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    with pytest.raises(UqsError, match="^reading the stream uptime record failed"):
        uptime.gaps(paths_for_root(UQF_ROOT), "fx_markout", *DAY)


@pytest.mark.parametrize("job", ["markout;exit 0", "", "1abc", "a b"])
def test_a_job_name_is_checked_before_it_reaches_q(job):
    with pytest.raises(UqsError, match="not a streaming job name"):
        uptime.gaps(paths_for_root(UQF_ROOT), job, *DAY)


def test_an_unknown_job_is_a_lookup_miss_not_a_q_trace(monkeypatch):
    """A name no streaming job has is answered in one line before any q
    starts, not with q's backtrace headed "reading the run ledger" (#2466)."""

    def no_q(*_a, **_k):
        raise AssertionError("q must not be started for an unknown job")

    monkeypatch.setattr(uptime.runs, "query", no_q)
    with pytest.raises(UqsError, match=r"^no streaming job 'nosuchjob' - `uqs job list`") as e:
        uptime.gaps(paths_for_root(UQF_ROOT), "nosuchjob", *DAY)
    assert "\n" not in str(e.value)
    with pytest.raises(UqsError, match="demo_deals_backfill is a bounded worker.*uqs job runs"):
        uptime.gaps(paths_for_root(UQF_ROOT), "demo_deals_backfill", *DAY)


def test_a_reaction_or_a_process_is_named_for_what_it_is(monkeypatch):
    """ERRMSG3-9: both were "no streaming job X - `uqs job list` names them",
    and job list lists the reaction, and the process's job."""
    monkeypatch.setattr(uptime.runs, "query", lambda *_a, **_k: pytest.fail("q started"))
    with pytest.raises(UqsError, match="^rebuild_positions is a reaction: it runs on its"):
        uptime.gaps(paths_for_root(UQF_ROOT), "rebuild_positions", *DAY)
    with pytest.raises(UqsError, match="^demo_deals_feed1 is a process, not a job: it runs .*"
                       "demo_deals_feed - name the job"):  # fmt: skip
        uptime.gaps(paths_for_root(UQF_ROOT), "demo_deals_feed1", *DAY)


def test_an_empty_range_is_refused():
    with pytest.raises(UqsError, match="the range is empty"):
        uptime.gaps(paths_for_root(UQF_ROOT), "fx_markout", DAY[1], DAY[0])


def _plant_day_began(monkeypatch, start):
    """The tickerplant's roll the command is told of: its current day began at `start` (#3516)."""
    monkeypatch.setattr(gaps_cli, "_plant_day_start", lambda: start)


@pytest.fixture(autouse=True)
def plant_long_since_rolled(monkeypatch):
    """Unless a case says otherwise, the plant's day began after every gap these cases name."""
    _plant_day_began(monkeypatch, datetime(2026, 12, 1, tzinfo=UTC))


def _gaps_cli(monkeypatch, holes, twins, sessions=1, seen=None):
    grains = twins if isinstance(twins, dict) else dict.fromkeys(twins)

    def read(paths, job, start, end):
        if seen is not None:
            seen.append((start, end))
        return holes, grains, sessions

    monkeypatch.setattr(uptime, "gaps", read)
    return runner.invoke(
        cli.app,
        ["job", "gaps", "fx_markout", "--from", "2026-09-13", "--to", "2026-09-14"],
        env={"COLUMNS": "200"},
    )


def test_a_range_past_now_is_read_only_up_to_now(monkeypatch):
    """#3182: the future was reported as an outage, and as today's unrefillable part."""
    now = datetime(2026, 9, 13, 12, 0, tzinfo=UTC)
    monkeypatch.setattr(gaps_cli, "_utc_now", lambda: now)
    seen: list = []
    assert _gaps_cli(monkeypatch, [], [], seen=seen).exit_code == 0
    assert seen == [(DAY[0], now)]


def test_a_range_wholly_in_the_future_is_refused(monkeypatch, log_text):
    monkeypatch.setattr(gaps_cli, "_utc_now", lambda: datetime(2026, 9, 12, tzinfo=UTC))
    seen: list = []
    result = _gaps_cli(monkeypatch, [], [], seen=seen)
    assert result.exit_code == 1 and seen == []
    assert "in the future: no uptime is recorded there yet" in log_text()


_HOLE = {"range_from": "2026-09-13T10:00:00.000000000", "range_to": "2026-09-13T10:20:00.000000000"}


def test_the_cli_prints_each_gap_and_the_backfill_that_refills_it(monkeypatch):
    result = _gaps_cli(monkeypatch, [_HOLE], ["hdb_fx_markouts_backfill"])
    assert result.exit_code == 0, result.output
    assert "2026-09-13T10:20:00.000000000" in result.output
    assert (
        "uqs job backfill hdb_fx_markouts_backfill --from 2026-09-13T10:00:00 "
        "--to 2026-09-13T10:20:00\n"
    ) in result.output


def test_a_twin_without_a_default_version_is_advised_a_command_a_shell_can_run(monkeypatch):
    """#2952: no `<V>` placeholder, which a shell reads as a redirection; the
    command leaves the version out, and a line says it is the operator's."""
    result = _gaps_cli(monkeypatch, [_HOLE], ["hdb_fx_markouts_backfill"])
    assert "<V>" not in result.output
    assert "add --source-version RELEASE" in result.output
    assert "hdb_fx_markouts_backfill: it declares no default" in result.output


def test_the_json_refill_says_its_source_version_is_unnamed(monkeypatch):
    _plant_day_began(monkeypatch, datetime(2026, 9, 20, tzinfo=UTC))
    found, _ = gaps_cli.refills(
        [_HOLE], {"hdb_fx_markouts_backfill": None}, datetime(2026, 9, 20, tzinfo=UTC)
    )
    assert [r["source_version"] for r in found] == [None]
    assert found[0]["command"].endswith("--to 2026-09-13T10:20:00")


def test_the_refill_command_names_the_runtime_it_was_asked_under(monkeypatch):
    """V02: pasted bare, it filled the default runtime's HDB while the gap stayed open."""
    _plant_day_began(monkeypatch, datetime(2026, 9, 20, tzinfo=UTC))
    monkeypatch.setenv("UQS_RUNTIME", "crypto")
    found, _ = gaps_cli.refills(
        [_HOLE], {"hdb_fx_markouts_backfill": None}, datetime(2026, 9, 20, tzinfo=UTC)
    )
    assert found[0]["command"].startswith(
        "uqs --runtime crypto job backfill hdb_fx_markouts_backfill"
    )


def test_the_cli_says_when_nothing_can_refill_the_gap(monkeypatch):
    result = _gaps_cli(monkeypatch, [_HOLE], [])
    assert "cannot be refilled from here" in result.output


def test_the_cli_says_when_no_uptime_was_ever_recorded(monkeypatch):
    result = _gaps_cli(monkeypatch, [_HOLE], [], sessions=0)
    assert "no uptime recorded" in result.output


def test_the_cli_says_when_the_job_was_up_throughout(monkeypatch):
    result = _gaps_cli(monkeypatch, [], ["hdb_fx_markouts_backfill"])
    assert result.exit_code == 0
    assert "up throughout" in result.output


def test_a_gap_today_prints_no_command_and_says_when_it_can_be_refilled(monkeypatch):
    """#770: the HDB writer refuses rows dated today, so no command is advised."""
    _plant_day_began(monkeypatch, datetime(2026, 9, 13, tzinfo=UTC))
    result = _gaps_cli(monkeypatch, [_HOLE], ["hdb_fx_markouts_backfill"])
    assert result.exit_code == 0, result.output
    assert "2026-09-13T10:20:00.000000000" in result.output, "the gap itself is still shown"
    assert "uqs job backfill" not in result.output
    assert "after end of day" in result.output


def test_a_gap_across_midnight_into_today_is_refilled_up_to_midnight(monkeypatch):
    _plant_day_began(monkeypatch, datetime(2026, 9, 14, tzinfo=UTC))
    hole = {
        "range_from": "2026-09-13T23:00:00.000000000",
        "range_to": "2026-09-14T01:00:00.000000000",
    }
    result = _gaps_cli(monkeypatch, [hole], ["hdb_fx_markouts_backfill"])
    assert (
        "uqs job backfill hdb_fx_markouts_backfill --from 2026-09-13T23:00:00 "
        "--to 2026-09-14T00:00:00\n"
    ) in result.output
    assert "after end of day" in result.output


def test_an_align_that_does_not_divide_a_day_never_ceils_past_midnight(monkeypatch):
    """#3458: midnight is off a 7-minute grid; the end is floored onto it, not ceiled into today."""
    _plant_day_began(monkeypatch, datetime(2026, 9, 13, tzinfo=UTC))
    hole = {
        "range_from": "2026-09-12T10:00:00.000000000",
        "range_to": "2026-09-13T09:00:00.000000000",
    }
    found, cut = gaps_cli.refills([hole], {"w": 7 * 60 * 10**9}, datetime(2026, 9, 13, tzinfo=UTC))
    end = datetime.fromisoformat(found[0]["range_to"]).replace(tzinfo=UTC)
    assert end <= datetime(2026, 9, 13, tzinfo=UTC)
    assert found[0]["range_to"].startswith("2026-09-12T23:5"), found[0]["range_to"]
    assert cut


def test_a_gap_before_today_is_advised_whole_and_nothing_is_said_about_today(monkeypatch):
    _plant_day_began(monkeypatch, datetime(2026, 9, 14, tzinfo=UTC))
    result = _gaps_cli(monkeypatch, [_HOLE], ["hdb_fx_markouts_backfill"])
    assert "--to 2026-09-13T10:20:00\n" in result.output
    assert "after end of day" not in result.output


# --- a nanosecond gap, as .z.p records one on Linux (#1253) ------------------

_NS_HOLE = {
    "range_from": "2026-09-13T10:00:01.123456789",
    "range_to": "2026-09-13T10:04:07.987654321",
}


def _printed_command(output: str) -> str:
    return next(line.strip() for line in output.splitlines() if "uqs job backfill" in line)


def test_a_nanosecond_gap_is_widened_to_the_microsecond_backfill_carries(monkeypatch):
    """The start rounds down and the end up: the refill covers the whole hole,
    and `parse_bound`, which stops at the microsecond, accepts both."""
    from uqs import timerange

    result = _gaps_cli(monkeypatch, [_NS_HOLE], ["hdb_fx_markouts_backfill"])
    assert result.exit_code == 0, result.output
    command = _printed_command(result.output)
    assert "--from 2026.09.13D10:00:01.123456000 --to 2026.09.13D10:04:07.987655000" in command, (
        command
    )
    assert timerange.parse_bound("--from", command.split("--from ")[1].split()[0]) == datetime(
        2026, 9, 13, 10, 0, 1, 123456, tzinfo=UTC
    )
    assert timerange.parse_bound("--to", command.split("--to ")[1].split()[0]) == datetime(
        2026, 9, 13, 10, 4, 7, 987655, tzinfo=UTC
    )


def test_the_printed_refill_runs_through_the_backfill_cli(monkeypatch):
    """Pasted back into `uqs job backfill`, the command reaches the start of a
    run with the widened range, rather than a refusal of its bounds."""
    import shlex

    from uqs.cli.job import backfill as backfill_cli

    command = _printed_command(
        _gaps_cli(monkeypatch, [_NS_HOLE], ["hdb_fx_markouts_backfill"]).output
    )
    started = []

    def start(paths, worker, version, bound_from, bound_to, **kw):
        started.append((worker, version, bound_from, bound_to))
        return subprocess.CompletedProcess([], 0)

    monkeypatch.setattr(backfill_cli.stack_backfill, "start", start)
    args = [*shlex.split(command)[1:], "--source-version", "v1"]
    result = runner.invoke(cli.app, args, env={"COLUMNS": "200"})
    assert result.exit_code == 0, result.output
    assert started == [
        (
            "hdb_fx_markouts_backfill",
            "v1",
            datetime(2026, 9, 13, 10, 0, 1, 123456, tzinfo=UTC),
            datetime(2026, 9, 13, 10, 4, 7, 987655, tzinfo=UTC),
        )
    ]


def test_an_end_a_nanosecond_before_midnight_rounds_up_into_the_next_day(monkeypatch):
    _plant_day_began(monkeypatch, datetime(2026, 9, 20, tzinfo=UTC))
    hole = {
        "range_from": "2026-09-13T23:00:00.000000000",
        "range_to": "2026-09-13T23:59:59.999999999",
    }
    result = _gaps_cli(monkeypatch, [hole], ["hdb_fx_markouts_backfill"])
    assert "--from 2026-09-13T23:00:00 --to 2026-09-14T00:00:00\n" in result.output


# --- a bar-building twin is advised a range on its grid (#1323) --------------

_MINUTE_NS = 60 * 10**9


def test_the_declared_grain_of_each_twin_is_read_from_its_declaration(status, monkeypatch):
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    _, twins, _ = uptime.gaps(paths_for_root(UQF_ROOT), "exec_bars", *DAY)
    assert twins == {"hdb_exec_bars_backfill": _MINUTE_NS}
    _, twins, _ = uptime.gaps(paths_for_root(UQF_ROOT), "crypto_book_1s", *DAY)
    assert twins == {"hdb_crypto_book_backfill": 10**9}
    assert type(twins["hdb_crypto_book_backfill"]) is int, "a grain in nanoseconds is an int"


def test_an_aligned_twins_refill_is_printed_from_what_q_really_sends(status, monkeypatch):
    """The real query, not a stub: align came back a float, so `gaps` printed
    the table and then died formatting the refill with `:09d` (#2863)."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    result = runner.invoke(
        cli.app, ["job", "gaps", "exec_bars", "--date", "2026-09-13"], env={"COLUMNS": "200"}
    )
    assert result.exit_code == 0, result.output
    assert "uqs job backfill hdb_exec_bars_backfill --from 2026-09-13" in result.output


@pytest.mark.parametrize(
    ("value", "align", "upper", "expected"),
    [
        ("2026-09-13T10:00:01.123456789", _MINUTE_NS, False, "2026-09-13T10:00:00.000000000"),
        ("2026-09-13T10:04:07.987654321", _MINUTE_NS, True, "2026-09-13T10:05:00.000000000"),
        ("2026-09-13T10:05:00.000000000", _MINUTE_NS, True, "2026-09-13T10:05:00.000000000"),
        ("2026-09-13T23:59:59.500000000", 10**9, True, "2026-09-14T00:00:00.000000000"),
        ("2026-09-13T10:00:01.123456789", None, False, "2026-09-13T10:00:01.123456789"),
    ],
)
def test_a_bound_is_moved_outwards_onto_the_grid(value, align, upper, expected):
    assert gaps_cli.widen_to_grain(value, align, upper=upper) == expected


def _q_nanos(text: str) -> int:
    """`"j"$` of a widened bound: nanoseconds since q's 2000.01.01."""
    stamp, _, fraction = text.partition(".")
    whole = datetime.fromisoformat(stamp).replace(tzinfo=UTC)
    return int(whole.timestamp()) * 10**9 + int(fraction) - gaps_cli.Q_EPOCH_NS


@pytest.mark.parametrize("upper", [False, True])
def test_a_grain_that_does_not_divide_the_epoch_gap_lands_on_qs_grid(upper):
    """#1345: 7 minutes does not divide 1970->2000, so the Unix grid's
    09:57:00 is 240 s off q's - and require_aligned refused the very command
    #1323 prints to refill the gap."""
    align = 7 * _MINUTE_NS
    got = gaps_cli.widen_to_grain("2026-10-09T10:03:00.000000000", align, upper=upper)
    assert _q_nanos(got) % align == 0, got
    assert got == ("2026-10-09T10:07:00.000000000" if upper else "2026-10-09T10:00:00.000000000")


def test_the_advised_exec_bars_refill_is_minute_aligned_and_widened(monkeypatch):
    result = _gaps_cli(monkeypatch, [_NS_HOLE], {"hdb_exec_bars_backfill": _MINUTE_NS})
    command = _printed_command(result.output)
    assert command.endswith("--from 2026-09-13T10:00:00 --to 2026-09-13T10:05:00"), command


def test_the_advised_exec_bars_refill_is_accepted_by_init(monkeypatch, status):
    """The printed bounds, handed to the real `init`, are not refused."""
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    command = _printed_command(
        _gaps_cli(monkeypatch, [_NS_HOLE], {"hdb_exec_bars_backfill": _MINUTE_NS}).output
    )
    lo = command.split("--from ")[1].split()[0].replace("T", "D")
    hi = command.split("--to ")[1].split()[0].replace("T", "D")
    lo, hi = (v.replace("-", ".") if "D" in v else v for v in (lo, hi))
    script = status / "init.q"
    script.write_text(
        "\\l src/init.q\n\\l src/etl/init.q\n"
        ".qpipe.job.hdb_exec_bars_backfill.init "
        f"`source_version`range_from`range_to!(`v1;{lo};{hi});\n"
        '-1 "INIT_OK"; exit 0\n'
    )
    result = subprocess.run(
        [str(q), str(script), "-q"],
        cwd=UQF_ROOT,
        env={**os.environ, "UQF_STATUS_DIR": str(status), "UQF_FIXTURE_WRITES": "1"},
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    assert "must be multiples of it" not in result.stdout + result.stderr, result.stdout
    assert "INIT_OK" in result.stdout, result.stdout + result.stderr


def test_the_child_loads_the_job_and_its_twins_only():
    """.qetl.uptime.twins's rule, read from the declarations, so the child
    loads what it asks about rather than the whole tree (#3324)."""
    names = uptime.selection(paths_for_root(UQF_ROOT), "fx_markout")
    assert names[0] == "fx_markout"
    assert "hdb_fx_markouts_backfill" in names
    assert "market_data" not in names


# --- the plant's day, not UTC's (#3516 N06) ------------------------------------------------------


def test_a_gap_before_the_plants_roll_is_refilled_though_the_utc_date_is_not_over(monkeypatch):
    """A plant rolling at 22:00 UTC: at 22:03 the day that ended at 22:00 is the HDB's, though
    UTC is still on that date. The gap 21:59:29 - 22:02:01 is refilled up to the roll, not
    called 'not refillable yet' whole."""
    _plant_day_began(monkeypatch, datetime(2026, 12, 11, 22, 0, tzinfo=UTC))
    hole = {
        "range_from": "2026-12-11T21:59:29.864330000",
        "range_to": "2026-12-11T22:02:01.902422000",
    }
    found, cut = gaps_cli.refills(
        [hole], {"hdb_fx_markouts_backfill": None}, datetime(2026, 12, 11, 22, 0, tzinfo=UTC)
    )
    assert [(r["range_from"], r["range_to"]) for r in found] == [
        ("2026.12.11D21:59:29.864330000", "2026-12-11T22:00:00")
    ]
    assert cut, "what follows the roll is the plant's today, and said to be"


def test_a_gap_wholly_after_the_roll_is_the_plants_today_even_before_utc_midnight(monkeypatch):
    began = datetime(2026, 12, 11, 22, 0, tzinfo=UTC)
    hole = {
        "range_from": "2026-12-11T22:00:30.000000000",
        "range_to": "2026-12-11T22:02:00.000000000",
    }
    found, cut = gaps_cli.refills([hole], {"hdb_fx_markouts_backfill": None}, began)
    assert found == [] and cut


def test_a_plant_that_cannot_say_its_roll_is_named_and_the_gaps_are_still_listed(monkeypatch):
    def refuse():
        raise UqsError(
            "stp1 (port 48006) does not answer (cannot connect): the plant's roll is unknown"
        )

    monkeypatch.setattr(gaps_cli, "_plant_day_start", refuse)
    result = _gaps_cli(monkeypatch, [_HOLE], ["hdb_fx_markouts_backfill"])
    assert result.exit_code == 0, result.output
    assert "2026-09-13T10:00:00" in result.output, "the gap is listed"
    assert "no refill is advised" in result.output
    assert "stp1 (port 48006) does not answer" in result.output
    assert "job backfill" not in result.output, "no command is guessed from UTC midnight"
