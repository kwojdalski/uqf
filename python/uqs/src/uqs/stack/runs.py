"""Reading the run ledger back: what `uqs job runs` shows (#530).

Every window a bounded worker publishes is attributed to a run
(`src/etl/core/run.q`): which execution produced it, and the facts it recorded
- row counts, extremes, the source release. The ledger was written on every
window and read by nothing an operator runs, which from their side is the same
as not keeping it.

The ledger lives in the status directory, beside the coverage ledger and the
checkpoints, because bounded workers exit when their range is done. So this
does not ask a running process: it starts a short-lived q that loads the few
files the ledger needs - the same subset `tests/q/read_runs.q` proves is
sufficient - attaches to the directory, asks one question and prints JSON.
Nothing here writes to the ledger except `migrate`, the one-off that upgrades
a ledger written before etl_runs gained each run's range and counts.
"""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
from datetime import UTC, datetime, timedelta
from pathlib import Path

from uqs import qjson, remedy
from uqs.generated.q_facts import FIXTURE_TAG, REVISION_TAG
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths

#: The files attaching to the ledger needs, in load order - read_runs.q's.
_LOADS = (
    "src/init.q",
    "src/etl/core/backfill_state.q",
    "src/etl/core/intervals.q",
    "src/etl/core/materialisation.q",
    "src/etl/core/process_name.q",
    "src/etl/core/run.q",
    "src/etl/core/status.q",
)

#: A run id as the ledger prints it: a guid.
_GUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
_NAME = re.compile(r"^[a-z][a-z0-9_]*$")

#: A ledger table as it is shown: a run still going ends at
#: `.qetl.run.not_ended`, a 0Wp sentinel `.j.j` spells as the instant
#: 2292-04-10T23:47:16.854775807, which a reader took for an end time
#: (#2865). It is shown as no end, as the same run's counts are.
_SHOWN = "{[tbl] update ended_at:?[ended_at=.qetl.run.not_ended;0Np;ended_at] from tbl}"


#: A run list's rows with the days a run over separate days was given (#3481, `dates` fact):
#: one column, the days as q wrote them ("2026.10.19 2026.11.04") or "" for a plain range. Found
#: with `?`, not a join: PeachQ's `lj` on a guid key returns nulls.
_DATED = (
    "{[tbl] .qetl.run.init_meta[]; "
    "m:select run_id,text from .qetl.run.meta_table[] where label=`dates; "
    'update dates:{[m;r] $[(i:(m`run_id)?r)<count m; m[`text] i; ""]}[m] each run_id from tbl}'
)


def days_of(text: object) -> list[str]:
    """The days q's `dates` fact names (`2026.10.19 2026.11.04`) as ISO days; none for a range."""
    return [d.replace(".", "-") for d in str(text or "").split()]


def _listed(rows: list[dict]) -> list[dict]:
    """`rows` with `dates` as a list of ISO days: empty for a run over a plain range."""
    return [{**row, "dates": days_of(row.get("dates"))} for row in rows]


def status_dir(paths: UqsPaths, env: dict[str, str] | None = None) -> Path:
    """Where the fleet's processes keep the ledger: `$UQF_STATUS_DIR`, else
    `$TORQDATA/status` - `.qetl.status.status_dir`'s own rule.

    A relative `$UQF_STATUS_DIR` is made absolute here, against the directory
    uqs runs in, as any path an operator types is: the q processes uqs starts
    run elsewhere (the repo root), and are handed this absolute path, so the
    directory uqs checks and the one q reads are the same."""
    source = os.environ if env is None else env
    given = source.get("UQF_STATUS_DIR")
    return Path(given).absolute() if given else paths.torqdata / "status"


def to_q_timestamp(moment: datetime) -> str:
    """A datetime as the q timestamp literal for the same instant, in UTC:
    2026.09.13D00:00:00.000000000, not 2026-09-13T00:00:00Z.

    The one formatter: `uqs job backfill` writes its -from/-to with it, and the
    ledger reads here splice their bounds with it. There were two, and this
    one formatted the wall time it was given - a +02:00 bound reached q two
    hours off - while backfill.py's converted to UTC first. A naive datetime
    is taken to be UTC already, everything here being UTC, rather than this
    machine's local time, which is what `astimezone` would assume.
    """
    utc = moment.replace(tzinfo=UTC) if moment.tzinfo is None else moment.astimezone(UTC)
    return utc.strftime("%Y.%m.%dD%H:%M:%S.%f000")


def query(
    paths: UqsPaths,
    expr: str,
    *,
    directory: Path | None = None,
    attach: bool = True,
    loads: tuple[str, ...] = _LOADS,
    lines: tuple[str, ...] = (),
    what: str = "the run ledger",
) -> list[dict]:
    """The rows q expression `expr` returns, evaluated against the ledger.
    `what` names what is read in a failure: the uptime record and the snapshot
    store are read here too, and were called the run ledger (#3398).

    `expr` is built by its callers' own functions from validated parts,
    never from caller text, so no argument reaches q unchecked. `loads` is
    the q files the short-lived process reads first - the ledger's subset by
    default. A reader that needs job declarations passes `lines` instead:
    q lines run after `loads`, such as load_plan_q.selected_tree's, which loads
    only the declarations it asks about (#3324).
    """
    from uqs.stack.env import with_interpreter  # env imports this module

    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError(
            "no q interpreter - set $QCMD, or put q on PATH; the run ledger is read by q"
        )
    where = directory or status_dir(paths)
    with tempfile.TemporaryDirectory() as empty:
        # No status directory is an empty ledger, not a refusal (#1885): no
        # run has been recorded here yet, so a list is empty and a range was
        # never covered. q reads an empty directory, and whatever it creates
        # there goes with it.
        found = where if where.is_dir() else Path(empty)
        return _query(paths, expr, found, attach, loads, q, env, lines, what)


def _query(
    paths: UqsPaths,
    expr: str,
    where: Path,
    attach: bool,
    loads: tuple[str, ...],
    q: Path,
    env: dict[str, str],
    extra: tuple[str, ...] = (),
    what: str = "the run ledger",
) -> list[dict]:
    # `attach` validates the ledger's shape, which is exactly what `migrate`
    # must not do first - it exists to fix a shape attach refuses.
    script = "\n".join(
        [
            *(f"\\l {f}" for f in loads),
            *extra,
            *([".qetl.run.attach[];"] if attach else []),
            # The table as it is: `.j.j` writes a long exactly and a null long
            # as null. Every integer column was cast to float for the null's
            # sake, and a float leaves q at 7 digits - 12345678 rows were
            # listed as 12345680 (#2861), a twin's align as a float (#2863).
            qjson.PRECISION,
            f"-1 .j.j 0!{expr};",
            "exit 0",
            "",
        ]
    )
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "runs.q"
        path.write_text(script)
        try:
            result = subprocess.run(
                [str(q), str(path), "-q"],
                cwd=paths.repo_root,
                env={**env, "UQF_STATUS_DIR": str(where)},
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            )
        except subprocess.TimeoutExpired:
            # a slow q is a refusal by name, not a traceback (STACKB-19)
            raise UqsError(
                f"reading {what} in {where} did not finish within 60s - "
                "run it again once the machine is less busy"
            ) from None
    lines = [line for line in result.stdout.splitlines() if line.startswith("[")]
    if result.returncode != 0 or not lines:
        # The first line is q's own message (a refusal's reason, #1782) and
        # the tail is the deepest frames; a long trace keeps both ends.
        text = (result.stdout + result.stderr).strip()
        shown = text if len(text) <= 1500 else f"{text[:300]}\n...\n{text[-1200:]}"
        raise UqsError(f"reading {what} failed:\n{shown}")
    return qjson.loads(lines[-1])


def migration_plan(paths: UqsPaths, **kw) -> dict:
    """What `.qetl.run.migration_plan[]` says `migrate` would do: its state,
    action, row count and refusal. q decides; this only asks (#1782)."""
    (plan,) = query(paths, "enlist .qetl.run.migration_plan[]", attach=False, **kw)
    return plan


def migrate(paths: UqsPaths, dry_run: bool = False, **kw) -> int:
    """Upgrade a ledger written before etl_runs recorded each run's range and
    counts, returning how many rows were upgraded - 0 when it was current.
    With `dry_run`, how many would be, and nothing is written.

    The dry run is q's plan, shown; a plan that refuses raises, as the real
    thing would. Apply re-plans inside q's lock and never sees this plan."""
    if dry_run:
        plan = migration_plan(paths, **kw)
        if plan["action"] == "refuse":
            raise UqsError(str(plan["refusal"]))
        return int(plan["rows"])
    rows = query(paths, "([] upgraded:enlist .qetl.run.migrate[])", attach=False, **kw)
    return int(rows[0]["upgraded"])


def unfinished(paths: UqsPaths, **kw) -> list[dict]:
    """Runs that began and never finished - interrupted executions included."""
    return _listed(query(paths, f"{_DATED} {_SHOWN} .qetl.run.unfinished[]", **kw))


def history(paths: UqsPaths, **kw) -> list[dict]:
    """Every run, newest first."""
    return _listed(query(paths, f"{_DATED} {_SHOWN} .qetl.run.history[]", **kw))


def show(paths: UqsPaths, run_id: str, **kw) -> tuple[list[dict], list[dict]]:
    """One run's row, and every fact it recorded."""
    if not _GUID.fullmatch(run_id):
        raise UqsError(
            f"{run_id!r} is not a run id - they look like 0a1b2c3d-...; see `uqs job runs list`"
        )
    literal = f'"G"$"{run_id}"'
    return (
        query(paths, f"{_SHOWN} .qetl.run.of_run[{literal}]", **kw),
        query(paths, f".qetl.run.facts_of[{literal}]", **kw),
    )


def _as_bound(ledger_value: str, *, upper: bool = False) -> str:
    """A ledger timestamp as `uqs job backfill --from/--to` takes it.

    The ledger's JSON spells nanoseconds - 2026-09-13T00:00:00.000000000 -
    which `datetime.fromisoformat` refuses, so the command would not run as
    printed. A whole second is printed as ISO (the common case); a fraction
    becomes the q literal `timerange.parse_bound` reads.

    `parse_bound` stops at the microsecond, and q's `.z.p` does not - on Linux
    an uptime edge carries nine digits (#1253). So a finer value is rounded
    outwards to the microsecond: down for a range's start, up (`upper`) for
    its end. The range only widens, which is safe because a backfill skips
    the windows already covered; narrowing it would leave a sliver unfilled.
    """
    moment = ledger_moment(ledger_value, upper=upper).replace(tzinfo=None)
    if not moment.microsecond:
        return moment.isoformat()
    return f"{moment:%Y.%m.%dD%H:%M:%S}.{moment.microsecond:06d}000"


def ledger_moment(ledger_value: str, *, upper: bool = False) -> datetime:
    """A ledger timestamp - `.z.p`, UTC, up to nine fractional digits - as a
    UTC datetime, which stops at the microsecond: down to it, or up (`upper`)
    when anything finer is set.

    Not `timerange.parse_bound`, which is for what an operator types and
    refuses nine digits rather than move their bound; a ledger bound is q's,
    and can carry them (#1253, #2864). Against a bound that is itself a whole
    microsecond, as every datetime is, the rounding loses nothing: a start is
    before it exactly when the start rounded down is, and an end is after it
    exactly when the end rounded up is.
    """
    stamp, _, fraction = ledger_value.partition(".")
    digits = fraction.ljust(9, "0")
    moment = datetime.fromisoformat(stamp) + timedelta(microseconds=int(digits[:6]))
    if upper and digits[6:].strip("0"):
        moment += timedelta(microseconds=1)
    return moment.replace(tzinfo=UTC) if moment.tzinfo is None else moment.astimezone(UTC)


def untagged(version: str) -> str:
    """A run's recorded release without the tags `run_version` appends:
    `v1@r2~fixture` -> `v1`. The release an operator names (`--source-version`, the
    sensor's `source_version`) is the untagged one; what the worker writes to
    its ledger and status file is the tagged one (#1315).

    Only a TRAILING revision tag, `@r` and digits as `run_version` writes it, is
    stripped: a release that itself holds `@r` (`v1.2@rc+3`) is kept whole, or a
    sensor waiting for it would never see its run (#3194). The sensor's copy is
    `uqf_airflow_provider.sensor._untagged`."""
    bare = version.removesuffix(FIXTURE_TAG)
    return re.sub(rf"{re.escape(REVISION_TAG)}\d+$", "", bare)


def rerun_command(
    run: dict,
    attach: str | None = None,
    writer: dict | None = None,
    facts: list[dict] | None = None,
) -> str | None:
    """The command that re-runs `run`'s range - which, because coverage skips
    what is already covered, is also how a failed or interrupted run resumes.

    None when the row lacks what the command needs (a run begun before the
    ledger recorded ranges; see `migrate`). `attach` names the attachment a run
    into a native stack's HDB was for: the command must say so, or it would write
    the runtime's own HDB (#1454). `writer` is what the run recorded of the
    receiver it wrote through (uqs.attach.backfill_remote.writer_of), which the
    command names again (#2950); a forced run's override with it, whose
    --reason is the operator's to give.
    """
    needed = ("worker", "range_from", "range_to", "source_version")
    if any(not run.get(k) for k in needed):
        return None
    # A run records its release tagged: `@r<n>` for the worker's output
    # revision (#1097), which the worker declares, and `~fixture` for a run on
    # the fixture (#1082), which the command asks for again.
    recorded = str(run["source_version"])
    fixture = recorded.endswith(FIXTURE_TAG)
    version = untagged(recorded)
    days = _dates(facts)
    span = (
        "".join(f" --date {d}" for d in days)
        if days
        else f" --from {_as_bound(str(run['range_from']))} "
        f"--to {_as_bound(str(run['range_to']), upper=True)}"
    )
    words = (
        f"job backfill {run['worker']}{span} --source-version {version}"
        + (" --fixture" if fixture else "")
        + (f" --attachment {attach}" if attach else "")
        + (f" --writer {writer['writer']}" if writer else "")
        + (" --override any-writer" if writer and writer.get("forced") else "")
        + (" --window-order newest-first" if _newest_first(facts) else "")
        + "".join(f" {flag} {text}" for flag, text in _conflict(facts))
        + "".join(f" --set {setting}" for setting in _settings(facts))
    )
    # scoped as the command that prints it ran: on its runtime, through its target (#3345)
    return remedy.command(words).strip("`")


def _dates(facts: list[dict] | None) -> list[str]:
    """The days a run over named days recorded (#3481), as `--date` takes them - empty for a range.
    q records them as the `dates` fact, 2026.10.19 2026.11.04, ascending."""
    return [
        d.replace(".", "-")
        for f in facts or ()
        if str(f.get("label")) == "dates"
        for d in str(f["text"]).split()
    ]


def _settings(facts: list[dict] | None) -> list[str]:
    """The `KEY=VALUE` words the run's `--set` gave (#3480), from the `set_<key>` facts q
    records (.qetl.settings.run_facts). Only what the command line gave is recorded: a worker's
    declared settings come back on their own when it is re-run."""
    return [
        f"{str(f['label'])[4:]}={f['text']}"
        for f in facts or ()
        if str(f.get("label")).startswith("set_")
    ]


#: The conflict-policy facts a run records when config gave them
#: (.qetl.job.bounded.conflict.run_facts, #3486), and the option each is replayed as - in this
#: order, --on-conflict before what needs it.
_CONFLICT_FLAGS = (
    ("on_conflict", "--on-conflict"),
    ("fill_when", "--fill-when"),
    ("fill_columns", "--fill-columns"),
    # not conflict policy, but a fact replayed as given all the same: without it the rest of a
    # widened run misses the late fills again (#3499)
    ("date_skew", "--date-skew"),
)


def _conflict(facts: list[dict] | None) -> list[tuple[str, str]]:
    """The (option, value) pairs that re-run `facts`' conflict policy: a run given --on-conflict, or
    a fill policy, writes again the way it did. A worker's declared policy is not recorded, and
    comes back on its own."""
    given = {str(f.get("label")): str(f.get("text")) for f in facts or ()}
    return [(flag, given[label]) for label, flag in _CONFLICT_FLAGS if given.get(label)]


def _newest_first(facts: list[dict] | None) -> bool:
    """Did the run record that it went newest window first (#3461)? A run that did
    is re-run the same way, or its newest-first checkpoint is not the one resumed."""
    return any(
        str(f.get("label")) == "window_order" and str(f.get("text")) == "newest_first"
        for f in facts or ()
    )


def log_files(paths: UqsPaths, run: dict) -> list[Path]:
    """Where the process that ran `run` logged - torq.sh's out and err files
    for its procname, the ones `uqs logs <procname>` reads. Empty when the run
    recorded no process (plain q, outside TorQ, logs to its own console)."""
    from uqs.stack.logs import _expected_log_files

    process = run.get("process")
    return _expected_log_files(paths, [str(process)]) if process else []


def audit(
    paths: UqsPaths, dataset: str, range_from: datetime, range_to: datetime, **kw
) -> list[dict]:
    """Every fact recorded about one window of `dataset`, across all runs - the
    cross-run view that says whether two materialisations of it agree."""
    if not _NAME.fullmatch(dataset):
        raise UqsError(f"{dataset!r} is not a dataset name")
    expr = (
        f".qetl.run.facts_about[`{dataset};{to_q_timestamp(range_from)};{to_q_timestamp(range_to)}]"
    )
    return query(paths, expr, **kw)
