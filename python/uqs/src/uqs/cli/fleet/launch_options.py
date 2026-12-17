"""The options every command that launches a job takes, declared once (#2687).

Three commands start something: `uqs start`/`restart` (a normal job), `uqs job
backfill` (a bounded run) and `uqs job attachment add` (the attached publisher,
once verified). They answer the same questions with the same options, so each
is an `Annotated` type here that every one of them names: `--follow`/`-f`
streams what it started, `--level` filters that stream, `--stop-on-exit` makes
Ctrl-C stop what it started, `--trace` logs every source query from before
the first. `--once` runs one unit of a job and exits (#2798): `uqs job run` and
`uqs job backfill` take it, never `start`/`restart`, which address processes. A test holds
the set on each command (tests/test_launch_options.py); tests/test_once_contract.py
holds `--once` to every job kind and the interfaces that carry it.

`--json`'s help names each command's own document, so each builds it with
json_out.json_opt; `--dry-run`, `--base-port` and `--override`/`--reason` were
already on all three. The refusals the four options share are here too, so
they read the same on every command.
"""

from __future__ import annotations

from typing import Annotated

import typer

from uqs import remedy
from uqs.cli.common import vocabulary
from uqs.cli.common.choices import ChoiceOpt
from uqs.generated import q_facts
from uqs.model.declarations import read_declarations
from uqs.model.pipeline import PipelineKind
from uqs.paths import UqsUsageError, repo_root
from uqs.stack import logs as stack_logs
from uqs.stack import start_check

FollowOpt = Annotated[
    bool,
    typer.Option(
        "--follow",
        "-f",
        help="Stay in the foreground, streaming every started process's log until "
        "Ctrl-C, which stops the stream; the processes keep running",
    ),
]

StopOnExitOpt = Annotated[
    bool,
    typer.Option(
        "--stop-on-exit",
        help="With --follow: when the stream ends (Ctrl-C), stop what this started; what "
        "was already running is left running",
    ),
]

LevelOpt = ChoiceOpt(
    stack_logs.LEVEL_CHOICES,
    "--level",
    stack_logs.LEVEL_HELP + " (with --follow)",
    case_sensitive=False,
)

#: `uqs start`'s and `restart`'s wait after launching (#2180): never with --follow, whose
#: stream shows whether each process stayed up.
GraceOpt = Annotated[
    float,
    vocabulary.duration(
        "--grace",
        help=(
            "Wait DURATION after launching, then fail if a process this started "
            f"has died or another process holds its port (default {start_check.DEFAULT_GRACE:g}s)"
            "; not with --follow"
        ),
        show_default=False,
    ),
]

#: `-trace` on each start line (#2675), read by uqf's process scripts - every
#: one that loads uqf through `.qtorq.load_uqf` (apply_log_flags) - before
#: their first source request.
TraceOpt = Annotated[
    bool,
    typer.Option(
        "--trace",
        help="Log at TRACE inside each process this starts, from before its first source "
        "request: every query the source is sent - the SQL, or the q lambda and its bounds "
        "- and the rows and time it took. Includes everything `uqs --debug` shows. A process "
        "already running is not restarted, so it is not traced. Off by default; --level "
        "only filters what --follow shows",
    ),
]

#: `uqs start`'s and `restart`'s `--lock/--no-lock` (#3484): `uqs job backfill` has the pair for the
#: one run it starts, and this is the same lifted locks for the processes a start launches.
LockOpt = Annotated[
    bool,
    typer.Option(
        "--lock/--no-lock",
        help="Take the locks of the processes started here (--lock, the default), or with "
        "--no-lock start them without their locks: no instance lock and no HDB write locks "
        "(claims, exclusive holds, sym mutex), as `uqs job backfill --no-lock`. Carried as "
        "-no_lock on their start lines and never saved: the next start without it is locked "
        "again. A process writing alongside compression, end of day or another writer can "
        "corrupt a partition. --reason says why; it is warned and recorded",
    ),
]

#: What `--once` exits with, one sentence for every command's help (#2798): q's codes,
#: uqs.generated.q_facts, so the help cannot drift from what the process leaves with.
ONCE_EXITS = (
    f"Exits {q_facts.ONCE_EXIT_DONE} for a unit that ran, {q_facts.ONCE_EXIT_FAILED} for one "
    f"that failed, {q_facts.STOP_EXIT_CODE} for a backfill window an operator stopped, and "
    f"{q_facts.ONCE_EXIT_NO_WORK} when there was nothing to do (an empty poll, a range already "
    "covered, an input wait that timed out)"
)

OnceOpt = Annotated[
    bool,
    typer.Option(
        "--once",
        help="Run ONE unit of the job's real processing, then exit: one poll (a polling feed), "
        "one cycle (a timer job), one input batch and its processing (a streaming subscriber), "
        "one planned window (a bounded worker). A unit may publish nothing, and pending state "
        "is never flushed to finish. Waits for the outcome and reports it. " + ONCE_EXITS + ". "
        "Refused, never stopping or reusing it, when a process of the job is already running",
    ),
]

OnceTimeoutOpt = Annotated[
    float | None,
    vocabulary.duration(
        "--once-timeout",
        help="With --once: DURATION a streaming subscriber waits for its one input batch before "
        f"ending with no work - {q_facts.ONCE_DEFAULT_TIMEOUT_SECONDS}s unless given, at most "
        f"{q_facts.ONCE_MAX_TIMEOUT_SECONDS}s. A wait that ended, never a cancelled query",
        show_default=False,
    ),
]

#: What every launch command's `--follow --json` is refused with, before the
#: command's own hint: stdout is one JSON document (#1685), and a stream is not one.
FOLLOW_NOT_WITH_JSON = "--follow does not apply with --json"


def refusal(
    *, follow: bool, level: str | None, stop_on_exit: bool, dry_run: bool = False
) -> UqsUsageError | None:
    """The first of the shared rules the options break, or None: --level and
    --stop-on-exit act on the stream, so each needs --follow, and a dry run
    starts nothing to follow."""
    if level is not None and not follow:
        return UqsUsageError("--level needs --follow")
    if stop_on_exit and not follow:
        return UqsUsageError("--stop-on-exit needs --follow: it stops what the stream started")
    if dry_run and follow:
        return UqsUsageError("--dry-run does not apply with --follow")
    return None


def once_refusal(*, once: bool, once_timeout: float | None, follow: bool) -> UqsUsageError | None:
    """The first of the rules `--once` breaks, or None: its timeout acts on the unit, so it
    needs `--once`, and a unit ends the process, so there is no stream to follow."""
    if once_timeout is not None and not once:
        return UqsUsageError("--once-timeout needs --once")
    if once and follow:
        return UqsUsageError(
            "--follow does not apply with --once: the unit ends the process, so there is "
            "nothing to stay on - `uqs logs <process>` reads its log"
        )
    return None


def stack_run_options(
    window_order: str | None,
    max_read_span: str | None,
    date_skew: int | None,
    settings: list[str] | None = None,
    days: list[str] | None = None,
    *,
    fill: tuple[str | None, list[str] | None] = (None, None),
    max_duration: str | None = None,
) -> dict:
    """The per-run options given to a backfill in this stack, by `stack.backfill`'s keyword:
    one dict that `stack_run_refusal` judges and the launch is then handed whole. `fill` is
    `--fill-when` and `--fill-columns` (#3486), the columns split on commas."""
    given = {
        "window_order": window_order,
        "max_read_span": max_read_span,
        "date_skew": date_skew,
        "max_duration": max_duration,
    }
    columns = [c.strip() for v in fill[1] or () for c in v.split(",") if c.strip()]
    return (
        {k: v for k, v in given.items() if v is not None}
        | ({"fill_when": fill[0]} if fill[0] is not None else {})
        | ({"fill_columns": columns} if fill[1] is not None else {})
        | ({"settings": settings} if settings else {})
        | (
            {"dates": days} if days and len(set(days)) > 1 else {}
        )  # the days given, as typed (#3481)
    )


def stack_run_refusal(opts: dict, attachment: str | None) -> UqsUsageError | None:
    """`--max-read-span` caps a worker run in this stack: an attached backfill is run by
    another launcher, which does not read it, so a cap there would be silently ignored.
    `--window-order newest-first` is refused there too (#3456): that launcher runs oldest
    first only, so `oldest-first` - its own order - is accepted (#3460). `--date-skew`
    likewise (#3471), and `--set` (#3480); so does more than one `--date` (#3481), and
    `--fill-when` or `--fill-columns` (#3486). `opts` is `stack_run_options`'s."""
    if attachment is None:
        return None
    if "max_read_span" in opts:
        return UqsUsageError(
            "--max-read-span is for a backfill run in this stack: --attachment's runner does "
            "not read it, so the cap would not apply"
        )
    if "max_duration" in opts:
        return UqsUsageError(
            "--max-duration is for a backfill run in this stack: --attachment's runner does not "
            "read it, so the limit would not apply"
        )
    if opts.get("window_order") == "newest-first":
        return UqsUsageError(
            "--window-order is for a backfill run in this stack: --attachment's runner goes "
            "oldest first"
        )
    if "date_skew" in opts:
        return UqsUsageError(
            "--date-skew is for a backfill run in this stack: --attachment's runner does not "
            "read it, so the widening would not apply"
        )
    if "settings" in opts:
        return UqsUsageError(
            "--set is for a backfill run in this stack: --attachment's runner does not read it, "
            "so the setting would not apply"
        )
    for key in ("fill_when", "fill_columns"):
        if key in opts:
            flag = "--" + key.replace("_", "-")
            return UqsUsageError(
                f"{flag} is for a backfill run in this stack: --attachment's runner does not "
                "read it, so the fill policy would not apply"
            )
    if "dates" in opts:
        return UqsUsageError(
            "--attachment takes one --date: its runner takes one range, not a list of days - run "
            "the command for each day, or give --from and --to"
        )
    return None


def start_refusal(
    procs: list[str] | None, port: int | None, *, follow: bool, as_json: bool, grace: bool
) -> UqsUsageError | None:
    """The first rule `start`/`restart` alone break, or None: --follow with --json, a
    --grace (`grace`: one was given) that a followed start never waits on, and a named
    backfill process."""
    if follow and as_json:
        return UqsUsageError(f"{FOLLOW_NOT_WITH_JSON}: use --json alone")
    if follow and grace:
        return UqsUsageError("--grace does not apply with --follow: the stream shows it")
    return bounded_worker_refusal(procs, port)


def bounded_worker_refusal(procs: list[str] | None, port: int | None) -> UqsUsageError | None:
    """`start`/`restart` of a backfill process by name (ERRMSG3-7): it dies on -worker,
    -from and -to, q flags they cannot pass, so `uqs job backfill` starts it."""
    workers = {d.procname: d.name for d in read_declarations(repo_root())
               if d.kind is PipelineKind.BACKFILL}  # fmt: skip
    for name in procs or []:
        if name in workers:
            fix = remedy.command(f"job backfill {workers[name]} --from FROM --to TO", port)
            return UqsUsageError(
                f"{name} runs {workers[name]}, a bounded worker that needs a range: use {fix}"
            )
    return None
