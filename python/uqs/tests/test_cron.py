"""`uqs cron` (#2987): the cron matcher and its zone guard, the crontab block and its
annotations, and what `add` refuses. The crontab is always a fake (conftest's
`no_real_crontab`, and `fake_crontab` here): never this machine's."""

from __future__ import annotations

import json
import sys
import textwrap
from datetime import UTC, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.cron import cron as cli_cron
from uqs.cron import check, crontab, crontab_env, entries, guard, runs, schedule
from uqs.paths import UqsError

runner = CliRunner()
LONDON = "Europe/London"


def at(text: str, tz: str = "UTC") -> datetime:
    return datetime.fromisoformat(text).replace(tzinfo=ZoneInfo(tz))


# ---------------------------------------------------------------- the matcher


def test_fields_steps_ranges_lists_and_names():
    c = schedule.parse("*/15 6-8 * jan-mar mon-fri")
    assert c.minutes == {0, 15, 30, 45} and c.hours == {6, 7, 8}
    assert c.months == {1, 2, 3} and c.weekdays == {1, 2, 3, 4, 5}
    assert schedule.parse("0 0 * * 7").weekdays == {0}  # 7 is Sunday
    assert schedule.parse("5-20/5 * * * *").minutes == {5, 10, 15, 20}
    assert schedule.parse("1,2,40 * * * *").minutes == {1, 2, 40}


@pytest.mark.parametrize(
    "text",
    ["* * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "*/0 * * * *", "5-1 * * * *", "@daily"],
)
def test_a_bad_expression_is_refused(text):
    with pytest.raises(schedule.CronError):
        schedule.parse(text)


def test_day_of_month_and_day_of_week_are_ored_when_both_are_restricted():
    c = schedule.parse("0 9 1 * mon")
    assert c.matches(at("2026-12-01T09:00"))  # a Tuesday, the 1st
    assert c.matches(at("2026-12-07T09:00"))  # a Monday, the 7th
    assert not c.matches(at("2026-12-08T09:00"))  # neither


def test_a_star_day_field_makes_the_days_anded():
    c = schedule.parse("0 9 * * mon")
    assert c.matches(at("2026-12-07T09:00")) and not c.matches(at("2026-12-01T09:00"))
    c = schedule.parse("0 9 1 * *")
    assert c.matches(at("2026-12-01T09:00")) and not c.matches(at("2026-12-07T09:00"))


def test_next_runs_in_the_entrys_zone_and_never_for_an_impossible_date():
    c = schedule.parse("10 6 * * 1-5")
    nxt = schedule.next_runs(c, "UTC", at("2026-11-27T07:00"), 2)  # a Friday
    assert [t.isoformat() for t in nxt] == [
        "2026-11-30T06:10:00+00:00",
        "2026-12-01T06:10:00+00:00",
    ]
    assert schedule.next_runs(schedule.parse("0 0 30 2 *"), "UTC", at("2026-01-01T00:00")) == []


def test_the_zone_guard_across_a_dst_change():
    """06:10 London is 06:10 UTC in winter and 05:10 UTC in summer: due follows the clock."""
    c = schedule.parse("10 6 * * *")
    winter, summer = at("2026-03-28T06:10"), at("2026-03-30T05:10")  # the clocks go on the 29th
    assert schedule.due(c, LONDON, winter) and schedule.due(c, LONDON, summer)
    assert not schedule.due(c, LONDON, at("2026-03-30T06:10"))
    runs_ = schedule.next_runs(c, LONDON, at("2026-03-28T07:00"), 2)
    assert [t.astimezone(UTC).hour for t in runs_] == [5, 5]


def test_a_clock_change_is_taken_as_cron_takes_it():
    """#3253: a fixed-time entry whose wall time the clocks skip runs once, that minute
    after the jump; one whose wall time they repeat runs once, the first time. Before,
    the skipped day had no run and the repeated hour two - and status agreed with that."""
    fixed = schedule.parse("30 1 * * *")
    # 2026-03-29: London goes 01:00 GMT -> 02:00 BST; 01:30 does not exist
    assert schedule.due(fixed, LONDON, at("2026-03-29T01:30"))  # 02:30 BST, once
    assert not schedule.due(fixed, LONDON, at("2026-03-29T00:30"))
    runs_ = schedule.next_runs(fixed, LONDON, at("2026-03-28T02:00"), 3)
    assert [t.astimezone(UTC).isoformat() for t in runs_] == [
        "2026-03-29T01:30:00+00:00", "2026-03-30T00:30:00+00:00", "2026-03-31T00:30:00+00:00",
    ]  # fmt: skip
    # 2026-10-25: London goes 02:00 BST -> 01:00 GMT; 01:30 happens twice
    assert schedule.due(fixed, LONDON, at("2026-10-25T00:30"))  # 01:30 BST
    assert not schedule.due(fixed, LONDON, at("2026-10-25T01:30"))  # 01:30 GMT, again
    runs_ = schedule.next_runs(fixed, LONDON, at("2026-10-24T02:00"), 2)
    assert [t.astimezone(UTC).isoformat() for t in runs_] == [
        "2026-10-25T00:30:00+00:00", "2026-10-26T01:30:00+00:00",
    ]  # fmt: skip
    # a `*` hour fires at each wall time the clock shows: twice in the repeated hour
    every = schedule.parse("30 * * * *")
    assert schedule.due(every, LONDON, at("2026-10-25T00:30"))
    assert schedule.due(every, LONDON, at("2026-10-25T01:30"))


def test_the_crontab_line_is_the_entrys_own_only_in_the_hosts_zone():
    c, now = schedule.parse("10 6 * * 1-5"), at("2026-11-27T00:00")
    assert schedule.line_schedule(c, "UTC", "Etc/UTC", now) == "10 6 * * 1-5"
    assert schedule.line_schedule(c, LONDON, "UTC", now) == "10 * * * *"
    assert schedule.line_schedule(c, "Asia/Kolkata", "UTC", now) == "* * * * *"
    assert schedule.line_schedule(c, "UTC", None, now) == "* * * * *"  # host zone unknown


def test_host_zone_is_the_systems_never_the_shells_tz(tmp_path, monkeypatch):
    """#3253: cron runs lines in /etc/localtime's zone; a TZ in the installing shell's
    profile is not cron's, and taking it wrote lines that fired an hour off."""
    zones = tmp_path / "usr/share/zoneinfo/Europe"
    zones.mkdir(parents=True)
    (zones / "London").write_bytes(b"")
    localtime = tmp_path / "localtime"
    localtime.symlink_to(zones / "London")
    monkeypatch.setenv("TZ", "UTC")
    assert schedule.host_zone(localtime) == LONDON
    assert schedule.host_zone(tmp_path / "missing") is None
    monkeypatch.setattr(schedule, "LOCALTIME", localtime)
    monkeypatch.setattr(schedule, "TIMEZONE_FILE", tmp_path / "no-timezone")
    assert schedule.host_zone() == LONDON
    monkeypatch.setattr(schedule, "LOCALTIME", tmp_path / "missing")
    assert schedule.host_zone() is None


@pytest.mark.parametrize("zone", [LONDON, "America/New_York"])
def test_a_copied_localtimes_alias_is_the_entrys_own_zone(tmp_path, zone):
    """#3404: a copy is named by the shortest name with its bytes, often a link
    (Europe/Jersey, US/Eastern); an entry in the zone itself is still unguarded."""
    on_disk = [Path(r) / zone for r in schedule.TZPATH if (Path(r) / zone).is_file()]
    if not on_disk:
        pytest.skip("no system zone database")
    copied = tmp_path / "localtime"
    copied.write_bytes(on_disk[0].read_bytes())
    host = schedule.host_zone(copied, tmp_path / "absent")
    assert host is not None
    cron = schedule.parse("0 9 * * 1-5")
    now = datetime(2026, 1, 5, tzinfo=UTC)
    assert schedule.line_schedule(cron, zone, host, now) == "0 9 * * 1-5"
    assert not schedule.guarded(cron, zone, host, now)
    assert schedule.guarded(cron, "Asia/Tokyo", host, now)


def test_a_copied_localtime_is_named_by_etc_timezone_or_its_bytes(tmp_path):
    """#3253: on Linux /etc/localtime may be a copy, not a link, and names no zone."""
    copied = tmp_path / "localtime"
    copied.write_bytes(b"not a zone file")
    named = tmp_path / "timezone"
    named.write_text("europe/london\n")
    assert schedule.host_zone(copied, named) == LONDON
    assert schedule.host_zone(copied, tmp_path / "absent") is None  # bytes match no zone
    on_disk = [Path(r) / LONDON for r in schedule.TZPATH if (Path(r) / LONDON).is_file()]
    if on_disk:  # a system zone database: the copy is named by the zone with its bytes
        copied.write_bytes(on_disk[0].read_bytes())
        key = schedule.host_zone(copied, tmp_path / "absent")
        assert key is not None
        for instant in (at("2026-01-15T12:00"), at("2026-07-15T12:00")):
            assert instant.astimezone(ZoneInfo(key)).utcoffset() == (
                instant.astimezone(ZoneInfo(LONDON)).utcoffset()
            )


def test_a_field_takes_ascii_digits_only():
    """#3253: str.isdigit takes any script's digits; cron reads only 0-9."""
    for text in ("\u0663 * * * *", "* \uff11 * * *", "*/\u0662 * * * *"):
        with pytest.raises(schedule.CronError, match="is not a|step"):
            schedule.parse(text)


def test_a_zone_is_spelled_as_the_zone_database_spells_it(cron_dir):
    """#3253: `europe/london` opened on a case-insensitive file system only, and then
    did not compare equal to the host's Europe/London."""
    e = entries.entry("x", "10 6 * * *", "job backfill demo --last 1d", "europe/london")
    assert e.tz == LONDON
    assert schedule.canonical("UTC") == "UTC"
    with pytest.raises(schedule.CronError, match="not a time zone"):
        schedule.canonical("Mars/Olympus")


# ------------------------------------------------------------ the entries file


@pytest.fixture
def cron_dir(tmp_path, monkeypatch):
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    return tmp_path / "cron"


def test_entries_live_beside_the_attachments_and_round_trip(cron_dir):
    assert entries.directory() == cron_dir
    e = entries.entry("deals-daily", "10  6 * * 1-5", "job backfill x --last 3d")
    entries.save({e.name: e})
    text = entries.path().read_text()
    assert 'tz = "UTC"' in text  # always written
    assert entries.load() == {"deals-daily": e}


def test_an_entry_is_refused_with_why(cron_dir):
    for bad in [("Bad", "* * * * *", "job"), ("ok", "* * *", "job"), ("ok", "* * * * *", "")]:
        with pytest.raises(UqsError):
            entries.entry(*bad)
    with pytest.raises(UqsError, match="time zone"):
        entries.entry("ok", "* * * * *", "job run x --once", "Mars/Olympus")
    entries.path().parent.mkdir(parents=True)
    entries.path().write_text('[x]\ncron = "* * * * *"\nrun = "job"\nextra = 1\n')
    with pytest.raises(UqsError, match="nothing else"):
        entries.load()


# --------------------------------------------------------------- the crontab


def ctx(host="UTC") -> crontab.Context:
    return crontab.Context(
        repo=Path("/abs/repo"),
        uqs="/abs/bin/uqs",
        schedules=Path("/abs/data/cron/cron.toml"),
        log_dir=Path("/abs/data/cron"),
        host_tz=host,
        now=at("2026-11-27T00:00"),
    )


DEALS = entries.entry(
    "deals-daily", "10 6 * * 1-5", "job backfill demo_deals_backfill --last 3d --source-version v1"
)
OTHER = "# my own\n0 3 * * * /usr/bin/backup --all\nMAILTO=me\n"


def test_the_block_annotates_each_line_and_keeps_the_rest():
    planned = crontab.plan(OTHER, {DEALS.name: DEALS}, ctx())
    lines = planned.after.splitlines()
    assert lines[:3] == OTHER.splitlines()
    assert lines[3] == crontab.BEGIN and lines[-1] == crontab.END
    note = next(x for x in lines if x.startswith(crontab.ANNOTATION))
    assert note == (
        "# uqs-cron: entry=deals-daily managed-by=uqs schedules=/abs/data/cron/cron.toml "
        f"repo=/abs/repo tz=UTC sha={crontab.entry_sha(DEALS)}"
    )
    assert (
        "#   10 6 * * 1-5 UTC (06:10, Mon-Fri, UTC); log: /abs/data/cron/deals-daily.log" in lines
    )
    assert lines[-2] == (
        "10 6 * * 1-5 cd /abs/repo && UQS_CRON_ENTRY=deals-daily /abs/bin/uqs cron run deals-daily"
    )
    [a] = crontab.annotations_of(lines)
    assert a.entry == "deals-daily" and a.fields["repo"] == "/abs/repo" and a.line == lines[-2]


def test_another_zone_fires_hourly_and_says_so():
    e = entries.entry("ldn", "10 6 * * *", "job run x --once", LONDON)
    block = crontab.render({e.name: e}, ctx("UTC"))
    assert block[-2].startswith("10 * * * * cd /abs/repo")
    assert "fires 10 * * * * on this host" in block[-3]


def test_install_round_trips_and_a_reinstall_writes_nothing():
    first = crontab.plan(OTHER, {DEALS.name: DEALS}, ctx())
    assert first.changed
    again = crontab.plan(first.after, {DEALS.name: DEALS}, ctx())
    assert not again.changed
    gone = crontab.plan(first.after, {}, ctx())
    assert gone.after == OTHER  # removing the last entry removes the block, nothing else
    assert not crontab.plan(OTHER, {}, ctx()).changed


def test_a_hand_edit_inside_the_block_is_refused():
    installed = crontab.plan(OTHER, {DEALS.name: DEALS}, ctx()).after
    edited = installed.replace("10 6 * * 1-5 cd", "15 6 * * 1-5 cd")
    with pytest.raises(crontab.CrontabError, match="edited by hand"):
        crontab.plan(edited, {DEALS.name: DEALS}, ctx())
    assert [f.kind for f in crontab.findings(edited, {DEALS.name: DEALS})] == ["edited"]


def test_findings_report_unknown_stale_missing_and_orphan_lines():
    installed = crontab.plan(OTHER, {DEALS.name: DEALS}, ctx()).after
    changed = entries.entry(DEALS.name, "20 6 * * 1-5", DEALS.run)
    new = entries.entry("new-one", "0 1 * * *", "job run x --once")
    orphan = (
        "5 5 * * * cd /old && /old/uqs cron run old-entry\n# 5 5 * * * uqs cron run commented\n"
    )
    found = crontab.findings(orphan + installed, {changed.name: changed, new.name: new})
    assert {(f.kind, f.entry) for f in found} == {
        ("stale", "deals-daily"),
        ("missing", "new-one"),
        ("orphan", ""),
    }
    assert [f.line for f in found if f.kind == "orphan"] == [orphan.splitlines()[0]]
    unknown = crontab.findings(installed, {})
    assert [(f.kind, f.entry) for f in unknown] == [("unknown", "deals-daily")]


@pytest.fixture
def fake_crontab(tmp_path, monkeypatch):
    """A crontab program that keeps the table in a file: `-l` prints it, `-` stores stdin."""
    store = tmp_path / "crontab.txt"
    script = tmp_path / "fake_crontab.py"
    script.write_text(
        textwrap.dedent(f"""\
        import pathlib, sys
        store = pathlib.Path({str(store)!r})
        if sys.argv[1] == "-l":
            if not store.exists():
                sys.stderr.write("crontab: no crontab for you\\n"); sys.exit(1)
            sys.stdout.write(store.read_text())
        else:
            store.write_text(sys.stdin.read())
        """)
    )
    monkeypatch.setattr(crontab, "COMMAND", (sys.executable, str(script)))
    return store


def test_the_crontab_program_is_injected(fake_crontab):
    assert crontab.read() == ""  # no crontab yet
    crontab.write(OTHER)
    assert crontab.read() == OTHER == fake_crontab.read_text()


def test_cli_install_dry_run_then_install_then_nothing(fake_crontab, cron_dir):
    fake_crontab.write_text(OTHER)
    entries.save({DEALS.name: DEALS})
    dry = runner.invoke(cli.app, ["cron", "install", "--dry-run"])
    assert dry.exit_code == 0, dry.output
    assert "+" + crontab.BEGIN in dry.output and fake_crontab.read_text() == OTHER
    done = runner.invoke(cli.app, ["cron", "install"])
    assert done.exit_code == 0, done.output
    assert fake_crontab.read_text().startswith(OTHER) and "cron run deals-daily" in (
        fake_crontab.read_text()
    )
    again = runner.invoke(cli.app, ["cron", "install", "--json"])
    assert json.loads(again.output)["changed"] is False
    empty = runner.invoke(cli.app, ["cron", "install", "--dry-run"])
    assert "dry run: nothing was changed, and there is nothing to do." in " ".join(
        empty.output.split()
    )


def test_the_test_suite_never_reaches_the_real_crontab():
    assert crontab.COMMAND == ("false",)
    with pytest.raises(crontab.CrontabError):
        crontab.read()


# --------------------------------------------------------------- what add refuses

ROWS = [
    {"job": "deals_backfill", "kind": "backfill", "procname": "deals_bf1"},
    {"job": "deals_feed", "kind": "streaming", "procname": "deals1"},
    {"job": "rebuild", "kind": "reaction", "procname": "deals_bf1"},
]


@pytest.mark.parametrize(
    ("parsed", "said"),
    [
        (check.Parsed(("start",)), "cannot be scheduled"),
        (check.Parsed(check.BACKFILL, "deals_feed"), "streaming job"),
        (check.Parsed(check.RUN, "rebuild", given=frozenset({"--once"})), "reaction"),
        (check.Parsed(check.RUN, "deals_feed"), "--once"),
        (check.Parsed(check.BACKFILL, "rebuild"), "reaction"),
        (check.Parsed(check.BACKFILL, "nope"), "no job .nope."),
        (check.Parsed(check.BACKFILL, "deals_backfill", "ghost"), "not an attachment"),
        (check.Parsed(check.BACKFILL, "deals_backfill", given=frozenset({"--follow"})), "--follow"),
    ],
)
def test_add_refuses_what_cron_must_not_run(parsed, said):
    with pytest.raises(UqsError, match=said):
        check.refuse_unschedulable(parsed, ROWS, ["att-one"])


def test_add_admits_a_backfill_and_one_unit():
    check.refuse_unschedulable(
        check.Parsed(check.BACKFILL, "deals_backfill", "att-one"), ROWS, ["att-one"]
    )
    check.refuse_unschedulable(
        check.Parsed(check.RUN, "deals1", given=frozenset({"--once"})), ROWS, []
    )


def test_add_refuses_a_time_inside_the_end_of_day_fence():
    e = entries.entry("eod", "55 23 * * *", "job backfill deals_backfill --attachment a --last 1d")
    plan = {"coordination": {"next_roll": "2026-11-28T00:00:00+00:00", "eod_guard_minutes": 30}}
    with pytest.raises(UqsError, match="end of day"):
        check.refuse_in_fence(e, plan, at("2026-11-27T12:00"))
    ok = entries.entry("ok", "0 6 * * *", e.run)
    check.refuse_in_fence(ok, plan, at("2026-11-27T12:00"))
    after = entries.entry("after", "10 0 * * *", e.run)  # 10 minutes after the roll
    with pytest.raises(UqsError, match="end of day"):
        check.refuse_in_fence(after, plan, at("2026-11-27T12:00"))


def test_add_runs_the_plan_and_refuses_when_it_is_refused():
    e = entries.entry("d", "0 6 * * *", "job backfill deals_backfill --last 1d")
    seen = []
    check.run_plan(e, check.Parsed(check.BACKFILL, "deals_backfill"),
                   lambda a: (seen.append(a), (0, "", ""))[1])  # fmt: skip
    assert seen == [[*e.args, "--mode", "plan"]]
    with pytest.raises(UqsError, match="refused"):
        check.run_plan(e, check.Parsed(check.BACKFILL, "deals_backfill"), lambda a: (1, "", "no"))


def test_run_is_parsed_by_the_real_cli():
    from uqs.cli.cron.cron import parse_run

    p = parse_run("job backfill demo_deals_backfill --last 3d --source-version v1".split())
    assert p.path == check.BACKFILL and p.job == "demo_deals_backfill"
    assert {"--last", "--source-version"} <= p.given
    for bad in ["job backfill x --bogus", "job", "job backfill", "nosuch"]:
        with pytest.raises(UqsError):
            parse_run(bad.split())


def test_cli_add_refuses_a_reaction_and_saves_nothing(cron_dir, monkeypatch):
    from uqs.cli.common import shared

    said = []
    errors = type("Errors", (), {"error": staticmethod(lambda f, *a: said.append(f.format(*a)))})
    monkeypatch.setattr(shared, "log", errors())
    argv = ["cron", "add", "r", "--cron", "0 6 * * *", "--", "job", "run", "rebuild_positions"]
    result = runner.invoke(cli.app, [*argv, "--once"])
    assert result.exit_code == 1 and "is a reaction" in said[0]
    assert not entries.path().exists()


# ------------------------------------------------------------------ run and status


def test_the_guard_says_not_due_only_for_a_guarded_entry_off_its_time(cron_dir, monkeypatch):
    e = entries.entry("ldn", "10 6 * * *", "job run x --once", LONDON)
    entries.save({e.name: e})
    monkeypatch.setenv("UQS_CRON_ENTRY", "ldn")  # the crontab's firing, not a hand run
    assert guard.not_due("ldn", at("2026-11-27T07:10"), host="UTC")
    assert not guard.not_due("ldn", at("2026-11-27T06:10"), host="UTC")  # 06:10 London, winter
    assert not guard.not_due("ldn", at("2026-11-27T07:10"), host=LONDON)  # cron decided
    assert not guard.not_due("absent", at("2026-11-27T07:10"), host="UTC")


def test_a_guarded_firing_is_judged_at_the_time_the_process_started(cron_dir, monkeypatch):
    """U14: the clock read after the CLI loaded may be the next minute; the firing was not."""
    e = entries.entry("ldn", "10 6 * * *", "job run x --once", LONDON)
    entries.save({e.name: e})
    monkeypatch.setenv("UQS_CRON_ENTRY", "ldn")
    monkeypatch.setattr(schedule, "host_zone", lambda: "UTC")
    monkeypatch.setattr(guard, "STARTED", at("2026-11-27T06:10"))  # 06:10 London: due
    monkeypatch.setattr(cli_cron, "resolved", lambda e: (e, check.Parsed(check.RUN, "x")))
    monkeypatch.setattr(runs, "run", lambda *a: 7)
    assert runner.invoke(cli.app, ["cron", "run", "ldn"]).exit_code == 7


def test_run_adds_wait_logs_and_records_the_outcome(cron_dir, tmp_path, monkeypatch):
    import subprocess

    e = entries.entry("d", "0 6 * * *", "job backfill deals_backfill --last 1d")
    entries.save({"d": e})
    assert runs.command(e, check.BACKFILL)[-1] == "--wait"
    assert "--wait" not in runs.command(
        entries.entry("u", "0 6 * * *", "job run x --once"), check.RUN
    )
    seen = {}

    def fake_run(argv, **kw):
        seen.update(argv=argv, env=kw["env"])
        kw["stdout"].write("worker said hello\n")
        return subprocess.CompletedProcess(argv, 4)

    monkeypatch.setattr(runs.child, "run", fake_run)
    assert runs.run(e, check.BACKFILL, tmp_path) == 4
    assert seen["env"]["UQS_CRON_ENTRY"] == "d" and seen["argv"][-1] == "--wait"
    log = entries.log_path("d").read_text()
    assert "uqs cron run d" in log and "worker said hello" in log and "exit 4" in log
    record = runs.last_outcome("d")
    assert record is not None and record["entry"] == "d" and record["exit_code"] == 4


def test_status_flags_failing_overdue_and_never_run(cron_dir):
    e = entries.entry("d", "0 6 * * *", "job run x --once")
    assert runs.status(e, at("2026-11-27T12:00"))["state"] == "never run"
    out = entries.outcomes_path("d")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps({"entry": "d", "started": "2026-11-27T06:00:00+00:00",
                               "finished": "x", "command": [], "exit_code": 1}) + "\n")  # fmt: skip
    assert runs.status(e, at("2026-11-27T12:00"))["state"] == "failing"
    assert runs.status(e, at("2026-11-28T07:30"))["state"] == "overdue"
    assert runs.status(e, at("2026-11-28T06:30") + timedelta(minutes=1))["state"] == "failing"


def test_an_entry_added_again_does_not_inherit_the_removed_ones_outcome(cron_dir):
    """The namesake's last outcome made the new entry overdue before its first run."""
    e = entries.entry("d", "0 6 * * *", "job run x --once")
    entries.save({"d": e})
    out = entries.outcomes_path("d")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps({"entry": "d", "started": "2026-11-01T06:00:00+00:00",
                               "finished": "x", "command": [], "exit_code": 0}) + "\n")  # fmt: skip
    entries.drop("d")
    entries.save({"d": e})
    assert runs.status(e, at("2026-11-28T07:30"))["state"] == "never run"


def test_a_run_killed_by_a_signal_exits_128_plus_the_signal():
    """SIGTERM was recorded as -15 and exited 241, where a shell says 143."""
    import sys as _sys

    from uqs.cron import child as child_mod

    code = child_mod.run(
        [_sys.executable, "-c", "import os, signal; os.kill(os.getpid(), signal.SIGTERM)"]
    ).returncode
    assert code == 143


@pytest.mark.parametrize(("code", "state"), [(6, "no work"), (4, "stopped"), (0, "ok")])
def test_status_does_not_call_no_work_or_a_requested_stop_failing(cron_dir, code, state):
    """#3254: `--once` with nothing to do exits 6, a stopped bounded run 4 - neither failed."""
    e = entries.entry("d", "*/5 * * * *", "job run x --once")
    out = entries.outcomes_path("d")
    out.parent.mkdir(parents=True, exist_ok=True)
    record = {"entry": "d", "started": "2026-11-27T06:00:00+00:00", "finished": "x",
              "command": [], "exit_code": code}  # fmt: skip
    out.write_text(json.dumps(record) + "\n")
    assert runs.status(e, at("2026-11-27T06:03"))["state"] == state


@pytest.mark.parametrize("flag", ["--wait", "--once"])
def test_the_plan_rehearsal_drops_flags_a_plan_refuses(flag):
    """#3254: `--mode plan` refuses --wait and --once, which a scheduled backfill may
    carry; the rehearsal drops them (and runs nothing here: only its words are read)."""
    e = entries.entry("d", "10 6 * * *", f"job backfill deals_backfill --last 1d {flag}")
    parsed = check.Parsed(check.BACKFILL, "deals_backfill", given=frozenset({"--last", flag}))
    args = check.plan_args(e, parsed)
    assert args is not None and flag not in args and args[-2:] == ["--mode", "plan"]
    assert e.args[-1] == flag, "the scheduled command keeps it"


def test_cli_status_reports_entries_and_crontab_findings(fake_crontab, cron_dir):
    fake_crontab.write_text("5 5 * * * /old/uqs cron run gone\n")
    entries.save({DEALS.name: DEALS})
    result = runner.invoke(cli.app, ["cron", "status", "--json"])
    assert result.exit_code == 0, result.output
    doc = json.loads(result.output)
    assert [r["state"] for r in doc["entries"]] == ["never run"]
    assert {f["kind"] for f in doc["findings"]} == {"missing", "orphan"}


# ------------------------------------------------- runtime, locks and overlaps (#3253)


def _quiet_add(monkeypatch, during=None):
    """`cron add` with its job checks stubbed: nothing looked up, nothing started.
    `during` runs where the slow plan would, as a concurrent change would land."""
    from uqs.cli.cron import cron as cron_cli

    def refuse(*_a):
        if during is not None:
            during()

    monkeypatch.setattr(cron_cli.check, "refuse_unschedulable", refuse)
    monkeypatch.setattr(cron_cli.check, "run_plan", lambda *a: None)
    monkeypatch.setattr(cron_cli.check, "default_runner", lambda repo: None)


def test_an_entry_runs_on_the_runtime_it_was_added_on(cron_dir, tmp_path, monkeypatch):
    """#3253: `uqs --runtime fx cron add` checked the entry on fx, but the entry did not
    record it, and cron's environment names no runtime: it ran on the default."""
    import subprocess

    _quiet_add(monkeypatch)
    monkeypatch.setenv("UQS_RUNTIME", "fx")
    added = runner.invoke(cli.app, ["cron", "add", "fx-daily", "--cron", "0 6 * * *", "--",
                                    "job", "run", "fx_feed", "--once"])  # fmt: skip
    assert added.exit_code == 0, added.output
    assert entries.load()["fx-daily"].runtime == "fx"
    assert 'runtime = "fx"' in entries.path().read_text()
    monkeypatch.delenv("UQS_RUNTIME")  # cron's environment
    seen = {}

    def fake_run(argv, **kw):
        seen.update(env=kw["env"])
        return subprocess.CompletedProcess(argv, 0)

    monkeypatch.setattr(runs.child, "run", fake_run)
    assert runs.run(entries.load()["fx-daily"], check.RUN, tmp_path) == 0
    assert seen["env"]["UQS_RUNTIME"] == "fx"
    assert entries.entry("d", "0 6 * * *", "job x").runtime == "uqf"  # none given: the default
    with pytest.raises(UqsError, match="is not a runtime"):
        entries.entry("d", "0 6 * * *", "job x", runtime="nope")


def test_two_adds_at_once_keep_both_entries(cron_dir, monkeypatch):
    """#3253: add read the file, ran its slow plan, then wrote what it had read plus its
    own entry - an entry another add saved meanwhile was lost."""
    _quiet_add(monkeypatch, during=lambda: entries.save(
        {"other": entries.entry("other", "0 7 * * *", "job run y --once")}))  # fmt: skip
    added = runner.invoke(cli.app, ["cron", "add", "mine", "--cron", "0 6 * * *", "--",
                                    "job", "run", "x", "--once"])  # fmt: skip
    assert added.exit_code == 0, added.output
    assert set(entries.load()) == {"other", "mine"}
    assert not list(cron_dir.glob("*.tmp"))


def test_install_refuses_a_crontab_changed_while_it_planned(fake_crontab, cron_dir, monkeypatch):
    """#3253: `crontab -l` then `crontab -` is not atomic: a `crontab -e` saved in between
    was written over. It is now read again just before writing, and refused if changed."""
    from uqs.cli.common import shared

    said = []
    errors = type("Errors", (), {"error": staticmethod(lambda f, *a: said.append(f.format(*a)))})
    monkeypatch.setattr(shared, "log", errors())
    fake_crontab.write_text(OTHER)
    entries.save({DEALS.name: DEALS})
    planned = crontab.plan

    def plan_while_edited(text, current, ctx):
        out = planned(text, current, ctx)
        fake_crontab.write_text(OTHER + "15 4 * * * /usr/bin/edited-meanwhile\n")
        return out

    monkeypatch.setattr(crontab, "plan", plan_while_edited)
    done = runner.invoke(cli.app, ["cron", "install"])
    assert done.exit_code == 1 and "crontab changed" in said[0]
    assert "edited-meanwhile" in fake_crontab.read_text()
    assert "cron run deals-daily" not in fake_crontab.read_text()


def test_a_run_while_the_last_still_runs_is_skipped(cron_dir, tmp_path, monkeypatch):
    """#3253: two runs of one entry overlapped unguarded; and as outcomes are appended
    when runs end, status read the one that finished last, not the one started last."""
    import fcntl

    e = entries.entry("d", "0 6 * * *", "job run x --once")
    monkeypatch.setattr(runs.child, "run", lambda *a, **k: pytest.fail("ran twice"))
    runs.lock_path("d").parent.mkdir(parents=True, exist_ok=True)
    with runs.lock_path("d").open("a") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        assert runs.run(e, check.RUN, tmp_path) == 0
    assert "skipped" in entries.log_path("d").read_text()
    assert runs.last_outcome("d") is None
    rec = {"entry": "d", "finished": "x", "command": []}
    entries.outcomes_path("d").write_text(
        json.dumps({**rec, "started": "2026-11-27T07:00:00+00:00", "exit_code": 0}) + "\n"
        + json.dumps({**rec, "started": "2026-11-27T06:00:00+00:00", "exit_code": 3}) + "\n"
    )  # fmt: skip
    last = runs.last_outcome("d")
    assert last is not None and last["exit_code"] == 0


def test_status_calls_an_entry_whose_run_holds_its_lock_running(cron_dir):
    """#3402: a run longer than the period records nothing until it ends; while it
    holds the entry's lock, status said overdue."""
    import fcntl

    e = entries.entry("h", "0 * * * *", "job run x --once")
    out = entries.outcomes_path("h")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps({"entry": "h", "started": "2026-11-27T08:00:00+00:00",
                               "finished": "x", "command": [], "exit_code": 0}) + "\n")  # fmt: skip
    assert runs.status(e, at("2026-11-27T12:30"))["state"] == "overdue"
    lock = runs.lock_path("h")
    lock.parent.mkdir(parents=True, exist_ok=True)
    with lock.open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        assert runs.status(e, at("2026-11-27T12:30"))["state"] == "running"
    assert runs.status(e, at("2026-11-27T12:30"))["state"] == "overdue"


def test_short_day_does_not_jump_over_monday_midnight():
    cron = schedule.parse("0 0 * * mon")
    start = datetime(2026, 3, 28, 23, 59, tzinfo=UTC)
    assert schedule.next_runs(cron, "Antarctica/Troll", start, 1) == [
        datetime(2026, 3, 29, 22, tzinfo=UTC)
    ]


def test_remove_asks_first_and_a_no_keeps_the_entry(cron_dir, terminal):
    entries.save({"e1": entries.entry("e1", "0 6 * * *", "job x")})
    assert runner.invoke(cli.app, ["cron", "remove", "e1"], input="n\n").exit_code == 1
    assert "e1" in entries.load()
    assert runner.invoke(cli.app, ["cron", "remove", "e1", "--yes"]).exit_code == 0
    assert "e1" not in entries.load()


def test_remove_json_without_yes_is_refused_and_removes_nothing(cron_dir, monkeypatch):
    monkeypatch.setattr("sys.argv", ["uqs", "--json"])  # json_requested reads it
    entries.save({"e1": entries.entry("e1", "0 6 * * *", "job x")})
    r = runner.invoke(cli.app, ["cron", "remove", "e1", "--json"], input="y\n")
    doc = json.loads(r.stdout)
    assert r.exit_code == 1 and doc["ok"] is False
    assert "--json cannot ask for confirmation: add --yes to remove the entry" in doc["error"]
    assert "e1" in entries.load()
    done = json.loads(runner.invoke(cli.app, ["cron", "remove", "e1", "--yes", "--json"]).stdout)
    assert (done["entry"], done["dry_run"], done["ok"]) == ("e1", False, True)
    assert "e1" not in entries.load()


def test_run_dry_run_names_the_command_and_runs_nothing(cron_dir, monkeypatch):
    entries.save({"e1": entries.entry("e1", "0 6 * * *", "job run x --once")})
    monkeypatch.setattr(runs, "run", lambda *a: pytest.fail("ran"))
    r = runner.invoke(cli.app, ["cron", "run", "e1", "--dry-run"])
    assert r.exit_code == 0, r.output
    assert "would run e1: uqs job run x --once" in r.output and "nothing was changed" in r.output


def test_add_and_remove_keep_every_other_line_of_the_file(tmp_path):
    """hunt1220 configedit #1/#6/#9: `add` rebuilt cron.toml from the parsed entries, so the
    operator's comments, order and spelling went; `remove` took the comment above the next
    entry with the removed one; CRLF came back LF and a BOM was refused."""
    hand = (
        "﻿# nightly jobs\r\n# owned by the desk\r\n\r\n"
        '[e2]\r\ncron = "0 1 * * *"  # 01:00 UTC\r\nrun = "status"\r\n\r\n'
        "# e1: keep it after e2\r\n"
        '[e1]\r\ncron = "0 2 * * *"\r\nrun = "job run fx_feed  --once"\r\n'
    )
    (tmp_path / entries.FILE).write_bytes(hand.encode())
    current = entries.load(tmp_path)
    e3 = entries.entry("e3", "0 3 * * *", "status")
    entries.save({**current, "e3": e3}, tmp_path)
    text = (tmp_path / entries.FILE).read_bytes().decode()
    assert text.startswith(hand.removeprefix("﻿")) and "[e3]" in text[len(hand) - 1 :]
    assert entries.load(tmp_path) == {**current, "e3": e3}
    assert "\n" not in text.replace("\r\n", ""), "the appended entry is CRLF as the file is"
    entries.drop("e2", tmp_path)
    text = (tmp_path / entries.FILE).read_bytes().decode()
    assert "# e1: keep it after e2\r\n[e1]" in text and "[e2]" not in text
    assert "# owned by the desk\r\n" in text


def test_a_crontab_line_is_printed_as_written_never_as_markup(fake_crontab, cron_dir):
    """`[/var/log/x]` in the user's own line raised MarkupError out of status, and out of
    an install that had already written the crontab (hunt 1225)."""
    line = "0 1 * * * uqs cron run b # see [/var/log/x] [red] \\"
    fake_crontab.write_text(line + "\n")
    entries.save({DEALS.name: DEALS})
    for argv in (["status"], ["install", "--dry-run"], ["install"]):
        said = runner.invoke(cli.app, ["cron", *argv])
        assert said.exit_code == 0, said.output
        shown = " ".join(said.output.split())
        assert line in shown and line + "\\" not in shown, argv


def test_a_shell_that_lacks_a_carried_variable_says_nothing_about_the_line(
    fake_crontab, cron_dir, monkeypatch
):
    """Installed with UQS_DATA_ROOT, read from a shell without it: the line was "stale", and
    the `uqs cron install` that advised took the variable off, so the entry ran elsewhere."""
    for name in {*crontab_env.CARRIED} - {"UQS_ATTACH_DIR"}:  # that one places the entries
        monkeypatch.delenv(name, raising=False)
    entries.save({DEALS.name: DEALS})
    with monkeypatch.context() as here:
        here.setenv("UQS_DATA_ROOT", "/srv/100% mine")
        assert runner.invoke(cli.app, ["cron", "install"]).exit_code == 0
    installed = fake_crontab.read_text()
    assert "UQS_DATA_ROOT='/srv/100\\% mine' " in installed

    def findings() -> list[dict]:
        return json.loads(runner.invoke(cli.app, ["cron", "status", "--json"]).output)["findings"]

    assert findings() == []
    assert runner.invoke(cli.app, ["cron", "install"]).exit_code == 0
    assert fake_crontab.read_text() == installed
    # one that has another value says so, as a difference and not as a stale line
    monkeypatch.setenv("UQS_DATA_ROOT", "/other")
    [found] = findings()
    assert found["kind"] == "environment" and "/other here" in found["message"]
    assert (
        "UQS_DATA_ROOT=/other " in runner.invoke(cli.app, ["cron", "install", "--dry-run"]).output
    )
    # and set to nothing, as the help says, takes it off
    monkeypatch.setenv("UQS_DATA_ROOT", "")
    [found] = findings()
    assert found["kind"] == "environment" and "set to nothing here" in found["message"]
    assert runner.invoke(cli.app, ["cron", "install"]).exit_code == 0
    assert "UQS_DATA_ROOT" not in fake_crontab.read_text()


def test_a_value_the_checkout_s_file_gives_is_no_difference():
    """direnv exports .envrc's value and the line carries it; uqs loads it and it does not."""
    filed = crontab_env.Shell(filed={"QHOME": "/kx"})
    assert filed.differs({}) == filed.differs({"QHOME": "/kx"}) == []
    assert filed.onto({}) == () and filed.onto({"QHOME": "/kx"}) == (("QHOME", "/kx"),)
    # the file changed: the line's older value would outrank it
    assert filed.differs({"QHOME": "/old"}) and filed.onto({"QHOME": "/old"}) == ()


def test_a_value_only_direnv_gives_is_on_the_line_when_cron_has_no_direnv(
    fake_crontab, cron_dir, monkeypatch, tmp_path, log_text
):
    """cron's PATH has no direnv (Homebrew), so the run never loaded .envrc: the entry ran on
    the default data root, `not an entry`, and `status` said only `never run`."""
    from uqs.cli.cron import cron as cron_cli
    from uqs.stack import envfiles

    monkeypatch.setattr(cron_cli, "repo_root", lambda: tmp_path)
    (tmp_path / ".envrc").write_text("export UQS_DATA_ROOT=/kx UQF_SOURCE_CRED_X=s3cret\n")
    monkeypatch.setenv("UQS_DATA_ROOT", "/kx")
    monkeypatch.setenv("UQF_SOURCE_CRED_X", "s3cret")
    given = envfiles.Loaded(set_from_envrc=["UQS_DATA_ROOT", "UQF_SOURCE_CRED_X"])
    monkeypatch.setattr(envfiles, "LOADED", given)
    entries.save({DEALS.name: DEALS})
    here = tmp_path / "bin"
    here.mkdir()
    fake_crontab.write_text(f"PATH={here}\n")
    assert runner.invoke(cli.app, ["cron", "install"]).exit_code == 0
    installed = fake_crontab.read_text()
    assert "UQS_DATA_ROOT=/kx " in installed and "s3cret" not in installed
    assert "lacks UQF_SOURCE_CRED_X" in log_text() and "s3cret" not in log_text()
    # with a direnv there, the run loads the file, as it is by then
    (here / "direnv").write_text("#!/bin/sh\n")
    (here / "direnv").chmod(0o755)
    fake_crontab.write_text(f'PATH="{here}"\n')
    assert runner.invoke(cli.app, ["cron", "install"]).exit_code == 0
    assert "UQS_DATA_ROOT" not in fake_crontab.read_text()


def test_install_reads_the_entries_under_the_crontab_lock(fake_crontab, cron_dir, monkeypatch):
    """An add + install that finished while this install waited for the lock was written
    over: the entries were read before it."""
    fake_crontab.write_text(OTHER)
    entries.save({DEALS.name: DEALS})
    other = entries.entry("second", "0 7 * * *", "job run x --once")
    held = crontab.locked

    def another_terminal_first():
        crontab.locked = held
        entries.save({DEALS.name: DEALS, other.name: other})
        assert runner.invoke(cli.app, ["cron", "install"]).exit_code == 0
        return held()

    monkeypatch.setattr(crontab, "locked", another_terminal_first)
    assert runner.invoke(cli.app, ["cron", "install"]).exit_code == 0
    assert "cron run second" in fake_crontab.read_text()
    assert "cron run deals-daily" in fake_crontab.read_text()


def test_an_entry_removed_while_its_run_is_in_progress_leaves_no_outcome(
    cron_dir, tmp_path, monkeypatch
):
    """The run's end wrote the outcomes file back: an entry added later under the name
    read failing before its first due time."""
    import subprocess

    entries.save({"d": entries.entry("d", "0 6 * * *", "job run x --once")})

    def removed_meanwhile(argv, **kw):
        with entries.locked():
            entries.drop("d")
        return subprocess.CompletedProcess(argv, 3)

    monkeypatch.setattr(runs.child, "run", removed_meanwhile)
    assert runs.run(entries.entry("d", "0 6 * * *", "job run x --once"), check.RUN, tmp_path) == 3
    again = entries.entry("d", "0 6 * * *", "job run x --once")
    entries.save({"d": again})
    assert runs.last_outcome("d") is None
    assert runs.status(again, at("2026-11-28T07:30"))["state"] == "never run"


def test_an_entry_removed_and_added_again_during_its_run_does_not_inherit_the_outcome(
    cron_dir, tmp_path, monkeypatch
):
    import subprocess

    entries.save({"d": entries.entry("d", "0 6 * * *", "job run x --once")})

    def replaced(argv, **kw):
        with entries.locked():
            entries.drop("d")
            entries.save({"d": entries.entry("d", "30 7 * * *", "job run x --once")})
        return subprocess.CompletedProcess(argv, 3)

    monkeypatch.setattr(runs.child, "run", replaced)
    assert runs.run(entries.entry("d", "0 6 * * *", "job run x --once"), check.RUN, tmp_path) == 3
    assert runs.last_outcome("d") is None


def test_an_entries_lock_held_past_its_wait_costs_the_run_its_outcome_not_its_exit_code(
    cron_dir, tmp_path, monkeypatch
):
    import fcntl
    import subprocess

    entries.save({"d": entries.entry("d", "0 6 * * *", "job run x --once")})
    monkeypatch.setattr(entries, "LOCK_WAIT_SECONDS", 0.05)
    monkeypatch.setattr(runs.child, "run", lambda argv, **kw: subprocess.CompletedProcess(argv, 3))
    lock = entries.directory() / entries.LOCK
    with lock.open("a") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        code = runs.run(entries.entry("d", "0 6 * * *", "job run x --once"), check.RUN, tmp_path)
    assert code == 3
    assert "outcome not recorded" in entries.log_path("d").read_text()


def test_a_run_recorded_while_the_clock_was_ahead_is_not_the_last_one(cron_dir):
    """It stayed the last until its date came: `ok` over every failing run since, and over none."""
    e = entries.entry("d", "0 6 * * *", "job run x --once")

    def write(*runs_: tuple[str, str, int]) -> None:
        entries.outcomes_path("d").parent.mkdir(parents=True, exist_ok=True)
        entries.outcomes_path("d").write_text("".join(
            json.dumps({"started": f"2026-{a}+00:00", "finished": f"2026-{b}+00:00",
                        "exit_code": c}) + "\n"
            for a, b, c in runs_
        ))  # fmt: skip

    ahead = ("12-27T06:00:00", "12-27T06:01:00", 0)
    write(ahead, ("11-27T06:00:00", "11-27T06:01:00", 1))
    assert runs.status(e, at("2026-11-27T12:00"))["state"] == "failing"
    assert runs.status(e, at("2026-11-29T12:00"))["state"] == "overdue"
    write(ahead)
    assert runs.status(e, at("2026-11-29T12:00"))["state"] == "overdue"
    # a run that overlaps another ends after one that started later, which is then the last
    write(("11-27T06:30:00", "11-27T06:40:00", 0), ("11-27T06:00:00", "11-27T07:00:00", 1))
    assert runs.status(e, at("2026-11-27T12:00"))["state"] == "ok"
