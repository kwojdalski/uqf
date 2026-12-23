"""Starting a bounded worker's backfill: which process, and with which flags.

scripts/processes/torq_backfill.q runs every worker and reads which one, and
over what range, from its command line: -worker, -version, -from and -to.
This module builds those flags and hands them to torq.sh's own `-extras`,
which appends them to the one start line it builds from process.csv - so the
process still starts the way every other one does, registered with discovery
and logged where `uqs logs` looks.

They were environment variables until this existed, because the environment
was the only channel through torq.sh anyone had used. An exported variable
outlives the run it was set for, so the next backfill in that shell silently
reused the last range - the default torq_backfill.q exists to refuse.
"""

from __future__ import annotations

import os
import re
import subprocess
from datetime import date, datetime
from pathlib import Path

from uqs.generated import q_facts
from uqs.model.registry import PIPELINES
from uqs.model.runtime_members import pipeline_procnames
from uqs.paths import UqsError, UqsPaths, UqsUsageError, runtime_from_env
from uqs.runtimes import RUNTIMES
from uqs.stack import capabilities, rehearsal, runs, runtime
from uqs.stack import no_lock as no_lock_run
from uqs.stack.backfill_wait import timespan_ms
from uqs.stack.launcher import TORQ_SH_WORDS
from uqs.stack.run_modes import MODES, REHEARSAL_MODES

#: What a flag value may contain, read from q (.qetl.job.bounded.version_chars)
#: so the launcher and the worker cannot disagree about which versions are
#: valid. torq.sh builds the start line into a string and `eval`s it, so
#: anything a shell would interpret - a space, a `;`, a `$(...)` - would run as
#: shell rather than reach q as one word; the set holds none of that.
_SAFE_VALUE = re.compile(f"[{re.escape(q_facts.VERSION_CHARS)}]+")

#: What a write may do with a row whose row_key is already there - the
#: strategies .qetl.io.resolve knows, read from q (uqs.generated.q_facts). A
#: worker declares its own (upsert unless it says otherwise); `--on-conflict`
#: overrides it for one run.
ON_CONFLICT = q_facts.IO_STRATEGIES

#: Which gaps make a fill patch a row - `--fill-when`'s values, read from q (#3486).
FILL_WHENS = q_facts.FILL_WHENS

#: The orders `--window-order` takes, spelled as a command line spells them.
WINDOW_ORDERS = tuple(o.replace("_", "-") for o in q_facts.WINDOW_ORDERS)


def backfill_workers() -> dict[str, str]:
    """worker name -> the procname that runs it, from the registry."""
    return {p.worker: p.procname for p in PIPELINES if p.worker}


def resolve_version(worker: str, version: str | None) -> str:
    """The source_version a run records coverage under: `version` when given,
    else the worker's declared default, else a refusal.

    Refused rather than defaulted because a worker that declares no default is
    one whose source can be restated - guessing the release there files a
    restatement under the old one, and every window then reads as covered.

    A worker no process runs is refused first, naming the known ones: told to
    pass --source-version, the operator would fix the wrong thing (ERRMSG-2).
    """
    procname_for(worker)
    if version is not None and not version.strip():
        raise UqsUsageError("--source-version is empty - give a release, or leave it out")
    if version:
        return version
    declared = {p.worker: p.default_version for p in PIPELINES if p.worker}
    if declared.get(worker):
        return str(declared[worker])
    raise UqsError(
        f"{worker} declares no default source_version - pass --source-version to say which "
        "release of the source this run records coverage under"
    )


def procname_for(worker: str) -> str:
    """The process that runs `worker`, or a refusal naming the ones this runtime runs."""
    workers = backfill_workers()
    by_proc = {proc: w for w, proc in workers.items()}
    if worker not in workers and worker in by_proc:  # ERRMSG3-9: a procname, not a worker
        raise UqsError(
            f"{worker} is a process, not a worker: it runs {by_proc[worker]} - name the worker"
        )
    # a runtime of a subset runs some of them (runtimes#6)
    members = pipeline_procnames(RUNTIMES[runtime_from_env()])
    here = {w: p for w, p in workers.items() if members is None or p in members}
    if worker not in here:
        where = "" if members is None else f" in the {runtime_from_env()} runtime"
        raise UqsError(
            f"no backfill process{where} runs worker {worker!r} - known workers: "
            f"{', '.join(sorted(here)) or 'none'}"
        )
    return here[worker]


def _refuse_outranked(
    flag: str, variable: str, value: str | None, shown: str | None = None
) -> None:
    """Refuse, before anything starts, a flag the process would ignore because an
    exported `variable` outranks it (.qetl.job.bounded.runtime.flag_vs_env, which
    refuses it there too, but only in the process's log). The remedy is to unset
    the variable, never to drop the flag: then the variable decides, and a plan
    asked for becomes a run that writes the HDB (#3345 ERRMSG3-2)."""
    held = os.environ.get(variable, "")
    if value is None or not held:
        return
    if held.lower() != value.replace("-", "_").lower():
        raise UqsError(
            f"{flag} {shown or value} would be ignored - {variable}={held} is exported and "
            f"outranks it; unset {variable} and run this again"
        )


def backfill_flags(
    worker: str,
    source_version: str,
    range_from: datetime,
    range_to: datetime,
    *,
    verbose: bool = False,
    trace: bool = False,
    on_conflict: str | None = None,
    fill_when: str | None = None,
    fill_columns: list[str] | None = None,
    window_order: str | None = None,
    max_read_span: str | None = None,
    max_duration: str | None = None,
    date_skew: int | None = None,
    settings: list[str] | None = None,
    dates: tuple[date, ...] = (),
    mode: str | None = None,
    fixture: bool = False,
    once: bool = False,
    no_lock: no_lock_run.NoLock | None = None,
) -> list[str]:
    """The flags torq_backfill.q reads, validated so torq.sh passes them intact.

    `verbose` adds `-verbose`, which switches the process's DEBUG log level on;
    `trace` adds `-trace`, its TRACE level - every query the source is sent.
    `on_conflict` adds `-on_conflict`, this run's strategy for a row already
    there, over the worker's own. `fill_when` and `fill_columns` add `-fill_when` and
    `-fill_columns`, which gaps an on_conflict fill patches (#3486): checked here for shape
    only - q refuses them under another strategy, and a column fill does not compare. `mode`
    adds `-mode`, spelled as q spells it (dry-run becomes dry_run); left out, the process runs
    for real.
    `max_duration` adds `-max_duration`, a q timespan: the run ends at the first window boundary
    past it (#3601). `max_read_span` adds `-max_read_span`, a q timespan: q refuses the run, before
    any window, when one would read more than it. `fixture` adds `-fixture`: a
    source with no credential may write its fixture, which is refused otherwise
    (#1082). `no_lock` adds `-no_lock`, and its reason as `-lock_reason`
    (stack/no_lock.py): this run alone goes without its locks. `window_order`
    adds `-window_order`, spelled as q spells it: newest-first runs the newest
    window first (src/etl/core/window_order.q). `date_skew` adds `-date_skew`:
    the run reads that many days either side of a window, widening its source's declared
    date_skew (#3471); q refuses a value under the declaration. `settings` adds `-set`,
    the run's KEY=VALUE process settings (#3480): checked here for shape and shell-safe
    characters only - q decides the keys and values (src/etl/core/run_settings.q). `dates`, two or
    more days (`--date` given so, #3481), replace `-from` and `-to` with `-dates`: the run does
    those days and none between, in one process under one lock. `range_from` and `range_to` are then
    the range the days span, and are only checked. One day, or none, is the range as ever.
    """
    if mode is not None and mode not in MODES:
        raise UqsError(f"--mode {mode!r} is not one of {', '.join(MODES)}")
    if on_conflict is not None and on_conflict not in ON_CONFLICT:
        raise UqsError(
            f"--on-conflict {on_conflict!r} is not one of {', '.join(sorted(ON_CONFLICT))}"
        )
    if window_order is not None and window_order not in WINDOW_ORDERS:
        raise UqsError(f"--window-order {window_order!r} is not one of {', '.join(WINDOW_ORDERS)}")
    _refuse_outranked("--mode", "UQF_MODE", mode)
    _refuse_outranked("--window-order", "UQF_WINDOW_ORDER", window_order)
    _refuse_outranked("--on-conflict", "UQF_ON_CONFLICT", on_conflict)
    ms = timespan_ms(max_duration or "")  # the variable holds milliseconds (bounded_stop.q)
    held = max_duration if ms is None else str(ms)  # not a timespan: compared as written
    _refuse_outranked("--max-duration", "UQF_MAX_DURATION_MS", held, max_duration)
    if fill_when is not None and fill_when not in FILL_WHENS:
        raise UqsError(f"--fill-when {fill_when!r} is not one of {', '.join(FILL_WHENS)}")
    _refuse_outranked("--fill-when", "UQF_FILL_WHEN", fill_when)
    if fill_columns is not None:
        _checked_columns(fill_columns)
        _refuse_outranked("--fill-columns", "UQF_FILL_COLUMNS", ",".join(fill_columns))
    if range_from >= range_to:
        raise UqsError(
            f"the range is empty: from {range_from.isoformat()} is not before "
            f"to {range_to.isoformat()}"
        )
    flags = [
        "-worker",
        worker,
        "-version",
        source_version,
        *(
            ["-dates", *(d.strftime("%Y.%m.%d") for d in sorted(set(dates)))]
            if len(set(dates)) > 1
            else ["-from", runs.to_q_timestamp(range_from), "-to", runs.to_q_timestamp(range_to)]
        ),
    ]
    for name, value in (("worker", worker), ("version", source_version)):
        if not _SAFE_VALUE.fullmatch(value):
            bad = next(c for c in value if c not in q_facts.VERSION_CHARS)
            raise UqsError(
                f"{name} {value!r} holds {bad!r}, which is not allowed; the characters "
                f"allowed are {q_facts.VERSION_CHARS} (torq.sh runs the start line "
                "through a shell)"
            )
    if on_conflict is not None:
        flags += ["-on_conflict", on_conflict]
    if fill_when is not None:
        flags += ["-fill_when", fill_when]
    if fill_columns is not None:
        flags += ["-fill_columns", *fill_columns]
    if window_order is not None:
        flags += ["-window_order", window_order.replace("-", "_")]
    if max_read_span is not None:
        flags += ["-max_read_span", max_read_span]
    if max_duration is not None:
        flags += ["-max_duration", max_duration]
    if date_skew is not None:
        if date_skew < 0:
            raise UqsError(f"--date-skew {date_skew} is not a whole number of days, 0 or more")
        flags += ["-date_skew", str(date_skew)]
    if settings:
        flags += ["-set", *_checked_settings(settings)]
    if mode is not None:
        flags += ["-mode", mode.replace("-", "_")]
    return [
        *flags,
        *(["-fixture"] if fixture else []),
        *(["-once"] if once else []),
        *no_lock_run.flags(no_lock),
        *(["-verbose"] if verbose else []),
        *(["-trace"] if trace else []),
    ]


#: A --fill-columns name: a q column name.
_COLUMN = re.compile("[A-Za-z][A-Za-z0-9_]*")

#: A --set word: KEY=VALUE, shell-safe, and no more - q decides which keys exist.
_SETTING = re.compile(
    f"[{re.escape(q_facts.VERSION_CHARS)}]+=[{re.escape(q_facts.VERSION_CHARS)}]+"
)


def _checked_columns(columns: list[str]) -> list[str]:
    """Refuse an empty --fill-columns, or a name that is not a q column name - which q's own
    check would see only after torq.sh's shell had read it."""
    bad = [c for c in columns if not _COLUMN.fullmatch(c)]
    if not columns or bad:
        raise UqsError(
            "--fill-columns takes output column names - letters, digits and _, starting with a "
            f"letter - comma-separated or repeated, not: {', '.join(map(repr, bad)) or 'nothing'}"
        )
    return columns


def _checked_settings(settings: list[str]) -> list[str]:
    """Refuse a --set word that is not KEY=VALUE in shell-safe characters, naming every one."""
    bad = [w for w in settings if not _SETTING.fullmatch(w)]
    if bad:
        raise UqsError(
            f"--set takes KEY=VALUE, each side from {q_facts.VERSION_CHARS} "
            f"(torq.sh runs the start line through a shell), not: {', '.join(map(repr, bad))}"
        )
    return settings


def start(
    paths: UqsPaths,
    worker: str,
    source_version: str,
    range_from: datetime,
    range_to: datetime,
    base_port: int | None = None,
    *,
    verbose: bool = False,
    trace: bool = False,
    on_conflict: str | None = None,
    fill_when: str | None = None,
    fill_columns: list[str] | None = None,
    window_order: str | None = None,
    max_read_span: str | None = None,
    max_duration: str | None = None,
    date_skew: int | None = None,
    settings: list[str] | None = None,
    dates: tuple[date, ...] = (),
    mode: str | None = None,
    fixture: bool = False,
    capture: bool = False,
    once: bool = False,
    no_lock: no_lock_run.NoLock | None = None,
) -> subprocess.CompletedProcess[str]:
    """Start the process that runs `worker`, over [range_from, range_to) - or, given `dates`,
    over those days alone (backfill_flags).

    A rehearsal - any mode but a run: validate, plan, dry-run - starts it
    against the data directory as it is, without bootstrapping it, and is
    refused when that directory is not set up (stack/rehearsal.py,
    #1902). Bootstrapping a fresh tree to rehearse in it wrote over a
    thousand paths; a temporary data directory instead would show an empty
    coverage ledger, so the rehearsal would plan windows a run never would.
    `capture` keeps torq.sh's output off stdout, for --json."""
    # Before anything starts: a PeachQ runtime refuses a worker its
    # interpreter cannot run, rather than letting it fail mid-run.
    capabilities.refuse_unsupported(paths, worker, mode)
    procname = procname_for(worker)
    _refuse_torq_sh_words(
        worker, source_version, procname, ",".join(fill_columns or ()), " ".join(settings or ())
    )
    flags = backfill_flags(
        worker,
        source_version,
        range_from,
        range_to,
        verbose=verbose,
        trace=trace,
        on_conflict=on_conflict,
        fill_when=fill_when,
        fill_columns=fill_columns,
        window_order=window_order,
        max_read_span=max_read_span,
        max_duration=max_duration,
        date_skew=date_skew,
        settings=settings,
        dates=dates,
        mode=mode,
        fixture=fixture,
        once=once,
        no_lock=no_lock,
    )
    args = ["start", procname, "-extras", *flags]
    if mode in REHEARSAL_MODES:
        return rehearsal.run_bootstrapped(paths, args, base_port=base_port, capture=capture)
    return runtime.run_torq_sh(paths, args, base_port=base_port, capture=capture)


def _refuse_torq_sh_words(
    worker: str, source_version: str, procname: str = "", columns: str = "", settings: str = ""
) -> None:
    """Refuse a value torq.sh would read as its own `-csv` or `-extras` flag - on the torq.sh
    start alone: `--attachment` starts its runner without torq.sh and takes either (#2931);
    torq.sh greps every argument (launcher.TORQ_SH_WORDS), the process name, --fill-columns
    and --set among them (STACK3-2): misparsed, it exits 0 having started nothing."""
    own = "backfill with --attachment, which does not go through torq.sh, or "
    way_out = {
        "worker": own + "give the job a name without either to run it in this stack",
        "version": "pass another --source-version, or backfill with --attachment, which does "
        "not go through torq.sh",
        "process": own + "give the process a name without either (its `procname` declaration)",
        "--fill-columns": own + "name the columns without either",
        "--set": own + "spell the setting without either",
    }
    given = (("worker", worker), ("version", source_version), ("process", procname))
    for name, value in (*given, ("--fill-columns", columns), ("--set", settings)):
        if any(word in value for word in TORQ_SH_WORDS):
            raise UqsError(
                f"{name} {value!r} contains 'csv' or 'extras', which torq.sh reads as its own "
                f"flags wherever they appear: {way_out[name]}"
            )


def clear_checkpoint(paths: UqsPaths, worker: str, dry_run: bool = False) -> Path | None:
    """Delete `worker`'s checkpoint, returning its path, or None if it had none.
    With `dry_run`, every check runs and nothing is deleted.

    q does the work, under the worker's own lock
    (`.qetl.job.bounded.state.clear_checkpoint_locked`): which files are the
    checkpoint's generations, whether a lock is live, and the acquire / clear /
    release that keeps a run from starting between the check and the delete
    are all q's. This keeps the friendly refusal, built from q's answer.

    Refused while a run of `worker` is live: that run would go on writing the
    cursor it holds in memory, and the delete would not have happened. A lock
    left by a run that has exited does not count - q breaks it, as a run would.
    """
    procname_for(worker)
    if not runs.status_dir(paths).is_dir():
        return None  # no run has ever written here: no checkpoint, and no lock
    (answer,) = runs.query(
        paths,
        f"enlist .qetl.job.bounded.state.clear_checkpoint_locked[`{worker};{int(dry_run)}b]",
        attach=False,
        what=f"{worker}'s checkpoint",
    )
    if answer["status"] == "held":
        raise UqsError(
            f"{worker} may still be running - its lock {answer['lock']} is held by "
            f"{answer['holder']}. Let the run finish, or stop it, then clear the checkpoint."
        )
    return None if answer["status"] == "none" else Path(answer["path"])
