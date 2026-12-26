"""`uqs cron` (#3181, #3204): what a crontab line may hold, whose lines `install`
replaces, when a firing is checked, and the end-of-day fence's reach. The crontab
is never read here: plan and findings take its text, and conftest's
`no_real_crontab` stops any test from reaching this machine's."""

from __future__ import annotations

import json
import shlex
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.attach import backfill_policy, writer_calendar
from uqs.cli.cron import cron as cron_cli
from uqs.cron import check, crontab, entries, guard, runs
from uqs.paths import UqsError
from uqs.stack import attach_state
from uqs.stack import runs as stack_runs

runner = CliRunner()
NOW = datetime(2026, 12, 1, tzinfo=UTC)
DAILY = entries.entry("syn-daily", "10 6 * * *", "job backfill syn_backfill --last 1d")
NO_PATHS: Any = None  # the name is refused before the stack is asked
USER = "MAILTO=me\n0 1 * * * /usr/bin/backup\n"


def ctx(repo: str = "/repo-a", uqs: str | list[str] = "/repo-a/bin/uqs", host: str | None = "UTC"):
    root = Path(repo)
    return crontab.Context(root, uqs, root / "cron.toml", root / "cron", host, NOW)


def cron_command(line: str) -> list[str]:
    """What cron runs for a crontab line, as the shell's words: the sixth field on, up to
    the first unescaped % (cron turns it into a newline), `\\%` read as a % and every other
    backslash left as it is - cronie's and Vixie cron's only unescape (#3253)."""
    command, cut = line.split(None, 5)[5], ""
    i = 0
    while i < len(command) and command[i] != "%":
        step = 2 if command[i : i + 2] == "\\%" else 1
        cut += command[i + step - 1]
        i += step
    return shlex.split(cut)


@pytest.fixture
def cron_dir(tmp_path, monkeypatch):
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    return tmp_path / "cron"


# ------------------------------------------------------------ one line, one command


@pytest.mark.parametrize(
    "run", ["job backfill a\n* * * * * /bin/evil", "job backfill a\r", "a\x00"]
)
def test_a_control_character_in_run_is_refused(run):
    with pytest.raises(UqsError, match="control character"):
        entries.entry("syn", "0 6 * * *", run)


def test_a_line_break_anywhere_on_a_line_is_refused():
    with pytest.raises(crontab.CrontabError, match="control character"):
        crontab.render({DAILY.name: DAILY}, ctx(repo="/repo\n* * * * * /bin/evil"))


def test_a_name_with_a_trailing_newline_is_refused():
    for refuse in (
        lambda: entries.check_name("syn\n"),
        lambda: attach_state.directory("syn\n"),
        lambda: stack_runs.show(NO_PATHS, "0a1b2c3d-0000-0000-0000-000000000000\n"),
        lambda: stack_runs.audit(NO_PATHS, "syn\n", NOW, NOW),
    ):
        with pytest.raises(UqsError, match="is not an?"):
            refuse()


def test_the_uqs_path_is_one_word_and_a_percent_reaches_the_shell():
    line = crontab.entry_lines(DAILY, ctx("/w 50%/re\\po", "/My Tools/bin/uqs"))[-1]
    assert cron_command(line) == ["cd", "/w 50%/re\\po", "&&", "UQS_CRON_ENTRY=syn-daily",
                                  "/My Tools/bin/uqs", "cron", "run", "syn-daily"]  # fmt: skip
    py = crontab.entry_lines(DAILY, ctx(uqs=["/py env/python", "-m", "uqs"]))[-1]
    assert cron_command(py)[4:7] == ["/py env/python", "-m", "uqs"]


def test_a_backslash_is_written_once_and_never_before_a_percent():
    """#3253: cron unescapes only `\\%`, so a doubled backslash reached the shell doubled
    and `cd` went to the wrong directory; a backslash before a % cannot be given at all."""
    line = crontab.entry_lines(DAILY, ctx("/w/re\\po", "/w/re\\po/bin/uqs"))[-1]
    assert "re\\\\po" not in line
    assert cron_command(line)[1] == "/w/re\\po"
    with pytest.raises(crontab.CrontabError, match="backslash before a %"):
        crontab.entry_lines(DAILY, ctx("/w/re\\%po"))


def test_a_step_in_the_weekdays_is_not_read_as_days():
    words = crontab.in_words(entries.entry("syn", "0 6 * * */2", "job x"))
    assert "Tue" not in words and "*/2" in words
    assert "Mon-Fri" in crontab.in_words(entries.entry("syn", "0 6 * * 1-5", "job x"))


@pytest.mark.parametrize(
    ("body", "said"),
    [
        ('run = ["job", "backfill", "x"]', "`run` must be a string"),
        ('run = "job backfill x"\ntz = 5', "`tz` must be a string"),
        ('run = "job backfill x"\ntz = ""', "`tz` is empty"),
        ('run = "job backfill x\\n* * * * * /bin/evil"', "control character"),
    ],
)
def test_the_entries_file_is_typed(cron_dir, body, said):
    cron_dir.mkdir(parents=True)
    (cron_dir / entries.FILE).write_text(f'[syn]\ncron = "0 6 * * *"\n{body}\n')
    with pytest.raises(UqsError, match=said):
        entries.load()


# --------------------------------------------------------------- whose lines, which zone


def test_install_from_one_checkout_keeps_anothers_entries(tmp_path):
    other = entries.entry("syn-b", "20 7 * * *", "job backfill syn_backfill --last 1d")
    ra, rb = tmp_path / "repo-a", tmp_path / "repo-b"
    ra.mkdir(), rb.mkdir()
    a, b = ctx(str(ra), f"{ra}/bin/uqs"), ctx(str(rb), f"{rb}/bin/uqs")
    both = crontab.plan(crontab.plan(USER, {DAILY.name: DAILY}, a).after, {other.name: other}, b)
    assert "cron run syn-daily" in both.after and "cron run syn-b" in both.after
    block = crontab.split(both.after).block
    assert both.after.startswith(USER) and block is not None and not crontab.edited(block)
    assert crontab.findings(both.after, {DAILY.name: DAILY}, a) == []
    assert not crontab.plan(both.after, {DAILY.name: DAILY}, a).changed
    gone = crontab.plan(both.after, {}, a).after
    assert "cron run syn-daily" not in gone and "cron run syn-b" in gone


def test_a_gone_checkouts_lines_are_reported_and_dropped(tmp_path):
    """#3253: a checkout moved or re-cloned left its lines in the block for good - kept
    by every install as another checkout's, and hidden from status as not ours."""
    old, new = tmp_path / "uqf-old", tmp_path / "uqf"
    old.mkdir(), new.mkdir()
    installed = crontab.plan(USER, {DAILY.name: DAILY}, ctx(str(old), f"{old}/bin/uqs")).after
    old.rename(tmp_path / "elsewhere")
    here = ctx(str(new), f"{new}/bin/uqs")
    found = crontab.findings(installed, {DAILY.name: DAILY}, here)
    assert ("dead", "syn-daily") in [(f.kind, f.entry) for f in found]
    after = crontab.plan(installed, {DAILY.name: DAILY}, here).after
    assert f"cd {old}" not in after and f"cd {new}" in after
    assert [f.kind for f in crontab.findings(after, {DAILY.name: DAILY}, here)] == []


def test_a_host_zone_change_since_install_is_stale():
    text = "\n".join(crontab.render({DAILY.name: DAILY}, ctx())) + "\n"
    assert crontab.findings(text, {DAILY.name: DAILY}, ctx()) == []
    moved = crontab.findings(text, {DAILY.name: DAILY}, ctx(host="Europe/Warsaw"))
    assert [(f.kind, f.entry) for f in moved] == [("stale", "syn-daily")]
    assert "Europe/Warsaw" in moved[0].message


def test_only_the_crontabs_firing_is_checked_for_due(cron_dir, monkeypatch):
    e = entries.entry("ldn", "10 6 * * *", "job run x --once", "Europe/London")
    entries.save({e.name: e})
    off_time = datetime(2026, 11, 27, 7, 10, tzinfo=UTC)
    assert not guard.not_due("ldn", off_time, host="UTC")  # typed by hand: runs
    monkeypatch.setenv("UQS_CRON_ENTRY", "ldn")
    assert guard.not_due("ldn", off_time, host="UTC")


def test_cron_run_by_hand_runs_when_not_due(cron_dir, monkeypatch):
    e = entries.entry("ldn", "10 6 1 1 *", "job run x --once", "Europe/London")
    entries.save({e.name: e})
    monkeypatch.delenv("UQS_CRON_ENTRY", raising=False)
    monkeypatch.setattr(cron_cli.schedule, "host_zone", lambda: "UTC")
    monkeypatch.setattr(cron_cli, "parse_run", lambda words: check.Parsed(check.RUN))
    ran = []
    monkeypatch.setattr(runs, "run", lambda e, path, repo: ran.append(e.name) or 3)
    result = runner.invoke(cli.app, ["cron", "run", "ldn"])
    assert (result.exit_code, ran) == (3, ["ldn"]), result.output


def test_cron_list_json_gives_iso_instants(cron_dir):
    entries.save({DAILY.name: DAILY})
    result = runner.invoke(cli.app, ["cron", "list", "--json"])
    assert result.exit_code == 0, result.output
    (row,) = next(iter(json.loads(result.output).values()))
    assert len(row["next"]) == len(row["next_utc"]) == 3
    assert all(datetime.fromisoformat(t).tzinfo for t in row["next"] + row["next_utc"])


# ------------------------------------------------------------------- the fence's reach


def plan_doc(roll: str, calendar: str = "") -> dict:
    return {"coordination": {"next_roll": roll, "eod_guard_minutes": 10, "calendar": calendar}}


def test_a_sub_daily_entry_is_fenced_whenever_it_is_added():
    hourly = entries.entry("hourly", "0 * * * *", "job backfill x --last 1h")
    for now in (
        datetime(2026, 12, 5, 8, 30, tzinfo=UTC),
        datetime(2026, 12, 5, 12, 30, tzinfo=UTC),
    ):
        with pytest.raises(UqsError, match="end of day"):
            check.refuse_in_fence(hourly, plan_doc("2026-12-06T00:00:00Z"), now)


def test_a_roll_on_a_local_calendar_is_fenced_across_a_clock_change():
    # London midnight is 00:00 UTC before 29 March and 23:00 UTC after it
    e = entries.entry("late", "0 23 * * *", "job backfill x --last 1d")
    now = datetime(2026, 3, 26, 12, tzinfo=UTC)
    check.refuse_in_fence(e, plan_doc("2026-03-27T00:00:00Z"), now)  # a UTC roll: clear
    with pytest.raises(UqsError, match="end of day"):
        check.refuse_in_fence(e, plan_doc("2026-03-27T00:00:00Z", "off=0,adj=0"), now)


LONDON_CAL = "off=0,adj=0,zone=Europe/London"


def zoned_plan(roll: str, calendar: str) -> dict:
    """A plan as attach now writes it: each day's roll walked through clock changes."""
    doc = plan_doc(roll, calendar)
    first = datetime.fromisoformat(roll.replace("Z", "+00:00"))
    rolls = writer_calendar.rolls_from(calendar, first, backfill_policy.ROLLS_AHEAD)
    doc["coordination"]["next_rolls"] = [r.isoformat() for r in rolls]
    return doc


def test_a_plan_s_reported_rolls_are_fenced_exactly_not_banded():
    # UQSREST-12: December London rolls at 00:00 UTC every day, so 23:00 UTC is an hour
    # clear; only a plan reporting the next roll alone still needs the band
    e = entries.entry("late", "0 23 * * *", "job backfill x --last 1d")
    now = datetime(2026, 12, 1, 12, tzinfo=UTC)
    check.refuse_in_fence(e, zoned_plan("2026-12-02T00:00:00Z", LONDON_CAL), now)
    with pytest.raises(UqsError, match="end of day"):
        check.refuse_in_fence(e, plan_doc("2026-12-02T00:00:00Z", LONDON_CAL), now)


def test_reported_rolls_still_fence_the_roll_a_clock_change_moves():
    # after 29 March TorQ's London midnight roll is 23:00 UTC (from the 30th: getroll uses
    # the adjustment in force at the roll before)
    e = entries.entry("late", "0 23 * * *", "job backfill x --last 1d")
    now = datetime(2026, 3, 26, 12, tzinfo=UTC)
    with pytest.raises(UqsError, match=r"end of day \(2026-03-30T23:00:00\+00:00\)"):
        check.refuse_in_fence(e, zoned_plan("2026-03-27T00:00:00Z", LONDON_CAL), now)


def test_a_plan_reports_its_writers_rolls_through_a_clock_change():
    co = backfill_policy.Coordination(
        wdb="wdb1",
        active_date=datetime(2026, 3, 27).date(),
        now=datetime(2026, 3, 26, 12, tzinfo=UTC),
        next_roll=datetime(2026, 3, 27, tzinfo=UTC),
        guard_minutes=10,
        filesystem="local",
        calendar=LONDON_CAL,
    ).as_dict()
    rolls = co["next_rolls"]
    assert len(rolls) == backfill_policy.ROLLS_AHEAD and rolls[0] == "2026-03-27T00:00:00+00:00"
    assert "2026-03-30T00:00:00+00:00" in rolls and "2026-03-30T23:00:00+00:00" in rolls


def test_last_outcome_reads_only_the_tail(cron_dir):
    out = entries.outcomes_path("syn")
    out.parent.mkdir(parents=True)
    rec = {"entry": "syn", "started": "2026-12-01T06:00:00+00:00", "exit_code": 0}
    lines = [json.dumps({**rec, "exit_code": i}) for i in range(runs.TAIL_BYTES // 40)]
    out.write_text("\n".join(lines) + "\n")
    assert out.stat().st_size > runs.TAIL_BYTES
    last = runs.last_outcome("syn")
    assert last is not None and last["exit_code"] == len(lines) - 1


@pytest.mark.parametrize("extra", [0, 500])
def test_outcome_at_or_across_tail_boundary(tmp_path, monkeypatch, extra):
    def record(day):
        return (
            json.dumps(
                {"started": f"2026-01-0{day}T00:00:00+00:00", "exit_code": day, "args": "x" * extra}
            )
            + "\n"
        )

    tail = record(3) + record(2)
    monkeypatch.setattr(runs, "TAIL_BYTES", len(tail) if not extra else len(record(2)) + 10)
    entries.outcomes_path("test", tmp_path).write_text(record(1) + tail)
    outcome = runs.last_outcome("test", tmp_path)
    assert outcome is not None
    assert outcome["exit_code"] == 3


def test_in_words_reads_a_day_of_month_and_of_week_as_either_and_one_day_as_one():
    both = crontab.in_words(entries.entry("syn", "10 6 1 * 1-5", "job x"))
    assert "Mon-Fri or day 1" in both  # U13: cron fires on either
    assert "Sun-Sun" not in crontab.in_words(entries.entry("syn", "10 6 * * 0-0", "job x"))


# ------------------------------------------------------------ a deployed release


def _release(dest: Path, rid: str) -> crontab.Context:
    """The context of release `rid`'s own uqs, on a server laid out as a push leaves it."""
    root = dest / "releases" / rid
    (root / ".venv/bin").mkdir(parents=True)
    data = dest / "data"
    uqs = str(root / ".venv/bin/uqs")
    return crontab.Context(root, uqs, data / "cron.toml", data / "cron", "UTC", NOW)


def test_a_deployed_releases_line_follows_current_across_a_push_and_a_prune(tmp_path):
    """The line named the release that installed it: after a push it went on running the old
    release, and once that one was pruned it never ran again."""
    r1, r2 = _release(tmp_path, "r1"), _release(tmp_path, "r2")
    current = tmp_path / "current"
    current.symlink_to("releases/r1")
    installed = crontab.plan("", {DAILY.name: DAILY}, r1).after
    line = installed.splitlines()[-2]
    assert cron_command(line)[:4] == ["cd", str(current), "&&", f"UQS_CRON_ENTRY={DAILY.name}"]
    assert f" {current}/.venv/bin/uqs cron run " in line and "/releases/" not in installed
    current.unlink()
    current.symlink_to("releases/r2")
    assert not crontab.findings(installed, {DAILY.name: DAILY}, r2)
    assert not crontab.plan(installed, {DAILY.name: DAILY}, r2).changed
    # and one an earlier uqs wrote, naming its release, is stale until it is installed again
    old = installed.replace(str(current), str(tmp_path / "releases/r1"))
    body = old.splitlines()[2:-1]
    old = "\n".join([crontab.BEGIN, crontab.BLOCK_SHA + crontab._lines_sha(body), *body,
                     crontab.END, ""])  # fmt: skip
    assert [f.kind for f in crontab.findings(old, {DAILY.name: DAILY}, r2)] == ["stale"]
    assert crontab.plan(old, {DAILY.name: DAILY}, r2).after == installed


def test_a_checkout_that_is_no_deployed_release_is_named_as_it_is(tmp_path):
    here = _release(tmp_path, "r1")  # no `current`
    assert f"cd {here.repo} " in crontab.plan("", {DAILY.name: DAILY}, here).after
    (tmp_path / "elsewhere").mkdir()
    (tmp_path / "current").symlink_to("elsewhere")
    assert f"cd {here.repo} " in crontab.plan("", {DAILY.name: DAILY}, here).after
