"""`uqs data replay --into-tickerplant`: the command (cli/data/replay.py takes the options, this
runs them). The engine is scripts/hdb/replay_hdb.q, run by stack/replay_hdb.py; the
design is explained there.

Two modes. The default is a preview: the plan - the rows in range per partition and
table - and what the target tickerplant is missing, and nothing published. `--apply`
publishes, after asking. A run ends completed, stopped (by --stop-file or --stop-at,
cleanly, exit 0) or failed; a stopped or failed run names the `--from` that sends
exactly the rest.
"""

from __future__ import annotations

import shlex
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Annotated, Any

import typer

from uqs import timerange
from uqs.cli.common import safety
from uqs.cli.common.concepts import NonEmptyPath
from uqs.cli.common.json_out import emit
from uqs.cli.common.q_login import DEFAULT_USER, q_password
from uqs.cli.common.shared import _paths, console
from uqs.cli.common.vocabulary import duration
from uqs.cli.data.compress_offline import parse_stop_at
from uqs.cli.data.hdb_scope import tables_given
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import q_child
from uqs.stack import replay_hdb as engine

FromHdbOpt = Annotated[
    bool,
    typer.Option(
        "--into-tickerplant",
        help="Replay a range of an HDB's tables into a tickerplant, in event-time order, at "
        "--speed, from a q process of this command, instead of a tickerplant log. Needs a "
        "range and --port; the plan is shown first, --apply publishes",
    ),
]
ReplayFromOpt = Annotated[
    str | None,
    typer.Option(
        "--from",
        help="Start of the time range, included. A log takes whole days only: a date, "
        f"{timerange.DAY_FORMS}, or a midnight; with --into-tickerplant a date or a timestamp: "
        f"{timerange.BOUND_FORMS}",
    ),
]
ReplayToOpt = Annotated[
    str | None,
    typer.Option(
        "--to",
        help="End of the time range, exclusive. Whole days only for a log; with "
        "--into-tickerplant a date or a timestamp, as --from",
    ),
]
ReplayLastOpt = Annotated[
    float | None,
    duration(
        "--last",
        positive=True,
        help="With --into-tickerplant, up to now: exactly that long before now, a DURATION, "
        "--last 3h",
    ),
]
SpeedOpt = Annotated[
    float,
    typer.Option(
        "--speed",
        min=0,
        metavar="N",
        show_default=False,
        help="With --into-tickerplant: replay N times as fast as recorded (default 1, real time); "
        "0 is as fast as the target takes it",
    ),
]
StartOffsetOpt = Annotated[
    float | None,
    duration(
        "--start-offset",
        wait=False,
        help="With --into-tickerplant: skip this much event time, a DURATION, from the start "
        "of the range",
    ),
]
PortOpt = Annotated[
    int | None,
    typer.Option(
        "--port",
        min=1,
        max=65535,
        help="With --into-tickerplant: the port of the tickerplant to publish into, reached "
        "directly. "
        "Always named: it is never taken from this runtime's own, so history is not "
        "written into the wrong stack",
    ),
]
HostOpt = Annotated[
    str,
    typer.Option("--host", help="Host the tickerplant listens on, with --into-tickerplant"),
]
MaxRowsOpt = Annotated[
    int,
    typer.Option(
        "--max-message-rows",
        min=1,
        show_default=False,
        help="With --into-tickerplant: the most rows one message carries (default 1000)",
    ),
]
StopFileOpt = Annotated[
    Path | None,
    typer.Option(
        "--stop-file",
        click_type=NonEmptyPath(path_type=Path),
        metavar="FILE",
        help="With --into-tickerplant: stop before the next batch when this file exists (a clean "
        "stop, exit 0, state stopped)",
    ),
]
StopAtOpt = Annotated[
    str | None,
    typer.Option(
        "--stop-at",
        metavar="TIME",
        help="With --into-tickerplant: stop before the next batch at this absolute time, as --to "
        f"reads one: {timerange.BOUND_FORMS}",
    ),
]
ProgressOpt = Annotated[
    float,
    duration(
        "--progress-every",
        wait=False,
        help="With --into-tickerplant: print the rows, drops and lag so far every DURATION "
        "(default 5s; 0 turns it off)",
        show_default=False,
    ),
]

#: What `--speed`, `--progress-every`, `--max-message-rows` and `--host` are without
#: the option.
SPEED, PROGRESS, MAX_ROWS, HOST = 1.0, 5.0, engine.DEFAULT_MAX_ROWS, "localhost"


@dataclass
class Args:
    """The command line's options, as `data replay` was given them."""

    table: list[str] | None
    range_from: str | None
    range_to: str | None
    day: str | None
    last: float | None
    hdb: Path | None
    speed: float
    start_offset: float | None
    host: str
    port: int | None
    max_rows: int
    stop_file: Path | None
    stop_at: str | None
    progress_every: float
    user: str
    password_env: str | None
    apply: bool
    yes: bool
    as_json: bool


def _local_tables(table: list[str] | None) -> tuple[str, ...]:
    return tuple(tables_given(table)) or engine.DEFAULT_TABLES


def request(a: Args) -> engine.Request:
    """The engine's request for a command line."""
    if a.range_from is None and a.range_to is None and a.day is None and a.last is None:
        raise UqsUsageError(
            "name the range to replay: --from/--to, --date or --last - a timestamp is fine"
        )
    window = timerange.resolve(a.range_from, a.range_to, a.day, a.last)
    start, end = window.bounds
    root = (a.hdb.expanduser() if a.hdb else Path(_paths().hdb_dir)).absolute()
    return engine.validate(
        engine.Request(
            root=root,
            tables=_local_tables(a.table),
            start=start,
            end=end,
            speed=a.speed,
            host=a.host,
            port=a.port,
            offset=a.start_offset or 0.0,
            max_rows=a.max_rows,
            stop_file=a.stop_file.expanduser().absolute() if a.stop_file else None,
            stop_at=parse_stop_at(a.stop_at) if a.stop_at else None,
            progress_every=a.progress_every,
            user=a.user or DEFAULT_USER,
            password=q_password(a.password_env),
        )
    )


def say(text: str) -> None:
    """A line, printed as written: paths and q's messages hold brackets."""
    console.print(text, markup=False, highlight=False)


def _pace(speed: float) -> str:
    return "as fast as the target takes it" if speed == 0 else f"{speed:g}x recorded"


def pace(req: engine.Request) -> str:
    return _pace(req.speed)


def plan_doc(req: engine.Request, plan: dict[str, Any]) -> dict[str, Any]:
    """The preview's document: what would be published, and whether the target takes it."""
    target = plan["target"]
    return {
        "ok": target["reachable"] and not target["findings"],
        "mode": "preview",
        "hdb": plan["hdb"],
        "range_from": req.start.isoformat(),
        "range_to": req.end.isoformat(),
        "speed": req.speed,
        "start_offset_seconds": req.offset,
        "target": {"host": req.host, "port": req.port, **target},
        "partitions": plan["rows"],
        "absent": plan["absent"],
        "total_rows": plan["total_rows"],
        "published": 0,
    }


def show_plan(doc: dict[str, Any]) -> None:
    """The preview as a person reads it."""
    t = doc["target"]
    say(f"HDB        {doc['hdb']}  (read only)")
    say(f"range      [{doc['range_from']}, {doc['range_to']})")
    say(f"pace       {_pace(doc['speed'])}, starting {doc['start_offset_seconds']:g}s in")
    state = "reachable" if t["reachable"] else "NOT REACHABLE"
    say(f"target     {t['host']}:{t['port']}  {state}")
    for finding in t["findings"]:
        say(f"           refused: {finding}")
    for r in doc["partitions"]:
        span = f", {r['first']} .. {r['last']}" if r["rows"] else ""  # no event, no span
        say(f"  {r['partition']}  {r['table']}: {r['rows']:,} rows{span}")
    for a in doc["absent"]:
        say(f"  {a['partition']}  {a['table']}: not in this partition - nothing to replay")
    say(f"total      {doc['total_rows']:,} rows would be published into {t['host']}:{t['port']}")


def progress(row: dict[str, Any]) -> None:
    """One PROGRESS line from the q."""
    rows = ", ".join(f"{k} {v:,}" for k, v in row["rows"].items()) or "none yet"
    say(f"  at {row['event_time']}: {rows}; max lag {row['max_lag_ms']:.1f} ms")


def resume_command(req: engine.Request, resume_from: str, password_env: str | None = None) -> str:
    """The command that sends exactly the rest of a stopped or failed run, logged in
    as the run was and stopped by the same file (#3246): `password_env` is the
    variable the password was read from, named, never the password itself."""
    parts = ["uqs", "data", "replay", "--into-tickerplant", "--hdb", str(req.root)]
    for t in req.tables:
        parts += ["--table", t]
    parts += ["--from", resume_from, "--to", req.end.astimezone(UTC).isoformat()]
    parts += ["--speed", repr(req.speed), "--max-message-rows", str(req.max_rows)]
    if req.progress_every != PROGRESS:
        parts += ["--progress-every", repr(req.progress_every)]
    parts += ["--host", req.host, "--port", str(req.port)]
    if req.user != DEFAULT_USER:
        parts += ["--user", req.user]
    if password_env:
        parts += ["--password-env", password_env]
    if req.stop_file is not None:
        parts += ["--stop-file", str(req.stop_file)]
    return shlex.join([*parts, "--apply"])


def result_doc(
    req: engine.Request, res: dict[str, Any], password_env: str | None = None
) -> dict[str, Any]:
    """The applied run's document; `password_env` as resume_command takes it."""
    dropped = sum(res["drops"].values())
    doc = {
        "ok": res["state"] != "failed" and not dropped,
        "mode": "apply",
        "state": res["state"],
        "reason": res["reason"],
        "speed": req.speed,
        "target": {"host": req.host, "port": req.port},
        "rows": res["rows"],
        "total_rows": sum(res["rows"].values()),
        "batches": res["batches"],
        "drops": res["drops"],
        "max_lag_ms": res["max_lag_ms"],
        "wall_seconds": res["wall_seconds"],
        "first_event": res["first_event"],
        "last_event": res["last_event"],
        "resume_from": res["resume_from"] or None,
    }
    resume = res["resume_from"]
    doc["resume"] = resume_command(req, resume, password_env) if resume else None
    return doc


def print_result(doc: dict[str, Any]) -> None:
    """The summary: rows per table, the worst lag behind schedule, drops, and how to resume."""
    say(f"{doc['state']}" + (f": {doc['reason']}" if doc["reason"] else ""))
    for table, n in doc["rows"].items():
        say(f"  {table}: {n:,} rows")
    dropped = sum(doc["drops"].values())
    say(
        f"total      {doc['total_rows']:,} rows in {doc['batches']:,} batches over "
        f"{doc['wall_seconds']:.1f}s; max lag behind schedule {doc['max_lag_ms']:.1f} ms; "
        f"{dropped:,} dropped"
    )
    for table, n in doc["drops"].items():
        say(f"  dropped {table}: {n:,} rows refused by the tickerplant (see stderr)")
    if doc["resume"]:
        say(f"resume     {doc['resume']}")


def run(a: Args) -> None:
    """Preview or apply `--into-tickerplant`; exits 1 for a failed run or one that dropped rows."""
    req = request(a)
    paths = _paths()
    plan = engine.plan(paths, req)
    doc = plan_doc(req, plan)
    refused = "the target will not take this replay: " + "; ".join(
        doc["target"]["findings"] or ["it cannot be reached"])  # fmt: skip
    if not a.apply:
        # A refused plan exits 1 with no "run it again with --apply", which the
        # real run would refuse the same way (ERRMSG3-6).
        if a.as_json:
            emit({**doc, "dry_run": True})
            if not doc["ok"]:
                raise typer.Exit(code=1)
            return
        show_plan(doc)
        if not doc["ok"]:
            raise UqsError(refused)
        console.print(safety.dry_run_note("with --apply, which asks first, to publish"))
        return
    if not doc["ok"]:
        raise UqsError(refused)
    safety.json_needs_yes(a.as_json, a.yes, "replay")
    if not a.as_json:
        show_plan(doc)
    safety.confirm(
        f"Publish {doc['total_rows']:,} rows into {req.host}:{req.port} at {pace(req)}? "
        "They become that stack's history.",
        yes=a.yes,
    )
    started = datetime.now(UTC)
    res = engine.apply(paths, req, None if a.as_json else progress)
    out = result_doc(req, res, a.password_env)
    out["started"] = started.isoformat()
    out["absent"] = doc["absent"]
    if a.as_json:
        emit({**out, "dry_run": False})
    else:
        print_result(out)
    if res["signalled"]:
        raise typer.Exit(code=q_child.EXIT_INTERRUPTED)
    if not out["ok"]:
        raise typer.Exit(code=1)
