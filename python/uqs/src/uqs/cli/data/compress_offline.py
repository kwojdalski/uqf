"""`uqs data compress --offline`: the command (cli/data/compress.py takes the
options, this runs them). The engine is scripts/hdb/compress_offline.q, run by
stack/hdb_compress_offline.py; the design is explained there.

Three modes. The default is a preview: the plan, and every place a run would
write - the scratch, the journal, the claims, the HDB - and nothing written.
`--report` reads what the HDB and the journal hold: how the selection is
compressed now, and any unfinished or recovery-required work. `--apply`
compresses, after asking, and needs `--quiesced`: nothing here stops a reader or
a writer, so the operator says that they are stopped.
"""

from __future__ import annotations

import time
from dataclasses import dataclass
from datetime import date, datetime
from pathlib import Path
from typing import Annotated, Any

import typer

from uqs import timerange
from uqs.cli.common import safety
from uqs.cli.common.concepts import NonEmptyPath
from uqs.cli.common.json_out import emit
from uqs.cli.common.range_options import DAYS_FLAG
from uqs.cli.common.shared import _paths, console
from uqs.cli.data import compress_offline_show, compress_plan
from uqs.cli.data.hdb_scope import resolve, tables_given
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import compress as stack_compress
from uqs.stack import hdb_compress_offline as engine
from uqs.stack import q_child

OfflineOpt = Annotated[
    bool,
    typer.Option(
        "--offline",
        help="Compress the HDB in a local q process of this command: no housekeeping, no IPC, "
        "no reload. Needs --table, a range or --older-than, and --tmp-dir; the plan is shown "
        "first, --apply (with --quiesced) compresses, --report says what the HDB and the "
        "journal hold. Each column takes the compression policy managed compression reads - "
        "its algorithm, block size, level and minimum age; a column it leaves uncompressed is "
        "held - unless --algo, --blocksize or --gzip-level replace them for this run",
    ),
]
TmpDirOpt = Annotated[
    Path | None,
    typer.Option(
        "--tmp-dir",
        click_type=NonEmptyPath(path_type=Path),
        metavar="DIR",
        help="With --offline: the scratch directory, on the HDB's filesystem (the install is a "
        "rename). Holds the copy being made, its source's backup and the journal",
    ),
]
StopFileOpt = Annotated[
    Path | None,
    typer.Option(
        "--stop-file",
        click_type=NonEmptyPath(path_type=Path),
        metavar="FILE",
        help="With --offline: stop before the next column when this file exists (a clean stop, "
        "exit 0, state stopped)",
    ),
]
StopAtOpt = Annotated[
    str | None,
    typer.Option(
        "--stop-at",
        metavar="TIME",
        help="With --offline: stop before the next column at this absolute time, as --to "
        f"reads one: {timerange.BOUND_FORMS}",
    ),
]
ReserveOpt = Annotated[
    int | None,
    typer.Option(
        "--reserve-bytes",
        min=0,
        metavar="BYTES",
        help="With --offline: free space to keep on the HDB's filesystem, over each column's "
        "own size",
    ),
]
QuiescedOpt = Annotated[
    bool,
    typer.Option(
        "--quiesced",
        help="The HDB's readers and writers are stopped by you: nothing here stops them",
    ),
]


@dataclass
class Args:
    """The command line's options, as `data compress` was given them."""

    table: list[str] | None
    older_than: float | None
    range_from: str | None
    range_to: str | None
    day: str | None
    last: float | None
    algo: str | None
    blocksize: int | None
    level: int | None
    hdb: Path | None
    attach: str | None
    report: bool
    apply: bool
    yes: bool
    quiesced: bool
    tmp_dir: Path | None
    stop_file: Path | None
    stop_at: str | None
    reserve_bytes: int
    base_port: int | None
    sort_csv: str | None
    as_json: bool


def parse_stop_at(text: str) -> datetime:
    """--stop-at as an instant, read as every --from/--to is (#3088 item 48): ISO-8601 or a
    q literal, a bare time UTC - it refused a time without an offset and q literals."""
    return timerange.parse_bound("--stop-at", text)


def _days(a: Args) -> tuple[date | None, date | None, int]:
    """The partitions asked for: the range's whole days, the first and last both
    included, and --older-than in whole days. A selection must be named.

    --older-than means what it means to managed compression (TWINS3-2, #3374): an
    age on top of each column's own minimum age in the policy, which the offline
    engine now reads too - or, beside a range, the least age in the range, which
    then sets the policy's aside. Alone it selects every partition but the newest, and
    so does a range with no end of its own: --from or --days without --to (CLIA3-2)."""
    older = stack_compress.older_days(a.older_than)
    if all(v is None for v in (a.range_from, a.range_to, a.day, a.last)):
        if a.older_than is None:
            raise UqsUsageError(
                "name the partitions to compress: --from/--to, --date, --days or --older-than"
            )
        return None, None, older
    window = timerange.resolve(
        a.range_from, a.range_to, a.day, a.last, open_ended=True, last_flag=DAYS_FLAG
    )
    first, last = window.partition_dates("`data compress --offline` compresses")
    return first, (last if a.range_to or a.day else None), older


def _refuse_unsupported(a: Args) -> None:
    for flag, given in (("--base-port", a.base_port), ("--sort-csv", a.sort_csv)):
        if given is not None:
            raise UqsUsageError(
                f"{flag} does not apply to --offline: it reads a directory, not a stack"
            )
    if a.report and a.apply:
        raise UqsUsageError("--report and --apply cannot be given together")
    if a.report:  # these steer a run; a report reads and changes nothing (V8)
        for flag, given in (
            ("--yes", a.yes), ("--quiesced", a.quiesced), ("--stop-file", a.stop_file),
            ("--stop-at", a.stop_at), ("--reserve-bytes", a.reserve_bytes or None),
        ):  # fmt: skip
            if given:
                raise UqsUsageError(f"{flag} is for --apply: --report changes nothing")
    if not tables_given(a.table):
        raise UqsUsageError("name the tables to compress: --table TABLE, repeatable")


def request(a: Args) -> tuple[engine.Request, Path]:
    """The engine's request for a command line, and the HDB root it names."""
    _refuse_unsupported(a)
    handle = resolve(a.attach, a.hdb, writes=True)
    if handle.target is not None:
        raise UqsUsageError(
            f"--offline runs q on the machine uqs runs on, and --hdb is on target "
            f"{handle.target.name}: run `uqs data compress --offline --hdb {handle.hdb}` there"
        )
    if handle.ssh:
        raise UqsUsageError(
            f"--offline runs q on this machine, and {a.attach}'s HDB is on {handle.ssh}: "
            f"run `uqs data compress --offline --hdb {handle.hdb}` there"
        )
    first, last, older = _days(a)
    root = Path(handle.hdb)
    req = engine.Request(
        root=root,
        tables=tuple(dict.fromkeys(tables_given(a.table))),
        first=first,
        last=last,
        older=older,
        algo=a.algo,
        blocksize=a.blocksize,
        level=a.level,
        tmp_dir=a.tmp_dir.expanduser().absolute() if a.tmp_dir else None,
        stop_file=a.stop_file.expanduser().absolute() if a.stop_file else None,
        stop_at=parse_stop_at(a.stop_at) if a.stop_at else None,
        reserve_bytes=a.reserve_bytes,
    )
    for t in req.tables:
        stack_compress.scope([t], None)  # a q table name, checked as the managed path does
    return engine.validate(req), root


def _selection(plan: dict[str, Any]) -> list[dict[str, Any]]:
    """Per (partition, table): its columns, and how many a run would compress."""
    out = []
    for g in engine.partitions(plan["rows"]):
        cols = g["columns"]
        todo = [c for c in cols if c["state"] == "todo"]
        out.append(
            {
                "partition": g["partition"],
                "table": g["table"],
                "columns": len([c for c in cols if c["column"]]),
                "to_compress": len(todo),
                "already_compressed": len([c for c in cols if c["state"] == "skipped"]),
                "held": len([c for c in cols if c["state"] == "held"]),
                "changed": len([c for c in cols if c["state"] == "changed"]),
                "absent": any(c["state"] == "absent" for c in cols),
                "bytes_to_compress": sum(c["bytes"] for c in todo),
            }
        )
    return out


def codec(req: engine.Request) -> dict[str, Any]:
    """The run's codec: each of algo, blocksize and level the run gives every column, or
    None where each column takes its policy row's - the plan's rows say which."""
    return {"algo": req.algo, "blocksize": req.blocksize, "level": req.level}


def plan_doc(req: engine.Request, root: Path, plan: dict[str, Any], mode: str) -> dict[str, Any]:
    """The preview's or the report's document."""
    sel = _selection(plan)
    stuck, open_ = plan["interrupted"], plan["incomplete"]
    state = "recovery-required" if stuck else ("incomplete" if open_ else "clean")
    return {
        "ok": True,
        "offline": True,
        "mode": mode,
        "hdb": str(root),
        "state": state,
        "newest_partition": plan["newest"],
        "codec": codec(req),
        "partitions": sel,
        "totals": {
            "partitions": len(sel),
            "columns_to_compress": sum(s["to_compress"] for s in sel),
            "already_compressed": sum(s["already_compressed"] for s in sel),
            "held": sum(s["held"] for s in sel),
            "changed": sum(s["changed"] for s in sel),
            "bytes_to_compress": sum(s["bytes_to_compress"] for s in sel),
        },
        "interrupted": stuck,
        "incomplete": open_,
        "scratch": plan["scratch"],
        "writes": [] if mode == "report" else plan["writes"],
    }


def result_doc(req: engine.Request, root: Path, res: dict[str, Any], audit: str) -> dict[str, Any]:
    """The applied run's document: the state, each partition's and column's, the totals."""
    rows = res["rows"]
    return {
        "ok": res["state"] in ("completed", "stopped"),
        "offline": True,
        "mode": "apply",
        "hdb": str(root),
        "state": res["state"],
        "reason": res["reason"],
        "codec": codec(req),
        "partitions": engine.partitions(rows),
        "totals": engine.totals(rows),
        "interrupted": res["interrupted"],
        "scratch": str(engine.scratch_dir(req)),
        "audit": audit,
    }


def _record(
    audit: compress_plan.Audit, doc: dict[str, Any], started: float, failed: str | None = None
) -> str:
    """The run on the activity history: a partition's table is one item.
    `failed` is why the run failed outside any partition (the q's exit code)."""
    ps = doc["partitions"]

    def item(p: dict[str, Any]) -> dict[str, Any]:
        name = f"{p['table']}/{p['partition']}"
        return {
            "partition": name,
            "bytes_before": p["bytes_before"],
            "bytes_after": p["bytes_after"],
        }

    done = [item(p) for p in ps if p["state"] == "completed"]
    bad = next((p for p in ps if p["state"] in ("failed", "recovery-required")), None)
    why = None if bad is None else {**item(bad), "error": bad["state"]}
    if why is None and failed is not None:
        why = {"partition": doc["hdb"], "error": failed}
    return audit.settle(done, why, (time.monotonic() - started) * 1000)


def _refuse_absent(req: engine.Request, sel: list[dict[str, Any]]) -> None:
    """Refuse a --table no selected partition holds (CLIA3-17): a misspelled table
    planned as "not in this partition" everywhere, and --apply did nothing, exit 0."""
    for t in req.tables:
        mine = [s for s in sel if s["table"] == t]
        if mine and all(s["absent"] for s in mine):
            raise UqsUsageError(
                f"{req.root} holds {t} in none of the {len(mine)} selected partition(s)"
                " - check --table and the range"
            )


def run(a: Args) -> None:
    """Preview, report or apply `--offline`; exits 1 for a failed or recovery-required run."""
    req, root = request(a)
    paths = _paths()
    mode = "report" if a.report else ("apply" if a.apply else "preview")
    if mode == "apply" and not a.quiesced:
        raise UqsUsageError(
            "--offline --apply needs --quiesced: say that the HDB's readers and writers are "
            "stopped - nothing here stops them, and a column swapped under a reader breaks it"
        )
    if mode == "apply" and (held := engine.live_holders(root)):
        raise UqsError(
            f"--quiesced, but the HDB is held: {'; '.join(held)}. Stop the writer "
            "(a lock or claim whose process is gone is broken by the next run itself)"
        )
    plan = engine.plan(paths, req)
    doc = plan_doc(req, root, plan, mode)
    _refuse_absent(req, doc["partitions"])
    if mode != "apply":
        if a.as_json:
            emit({**doc, "dry_run": True})
            return
        compress_offline_show.show_plan(doc)
        if mode == "preview":
            console.print(
                safety.dry_run_note("with --apply --quiesced, which asks first, to compress")
            )
        return
    safety.json_needs_yes(a.as_json, a.yes, "compress")
    if not a.as_json:
        compress_offline_show.show_plan(doc)
    t = doc["totals"]
    if t["changed"] and not (t["columns_to_compress"] or t["already_compressed"] or t["held"]):
        # every column was replaced under the plan: nothing was done, and "nothing to do" with
        # exit 0 would read as a finished run
        why = "every selected column was replaced by a writer while the plan was read - run again"
        if a.as_json:
            empty = {"state": "failed", "reason": why, "rows": [], "interrupted": []}
            emit({**result_doc(req, root, empty, ""), "plan": t, "dry_run": False})
        else:
            console.print(f"[red]{why}[/]")
        raise typer.Exit(code=1)
    if not doc["totals"]["columns_to_compress"] and not doc["interrupted"]:
        if a.as_json:
            empty = {"state": "completed", "reason": "", "rows": [], "interrupted": []}
            emit({**result_doc(req, root, empty, ""), "plan": doc["totals"], "dry_run": False})
        else:
            console.print("[green]nothing to do[/]")
        return
    safety.confirm(
        f"Compress {doc['totals']['columns_to_compress']} column(s) of {root}?", yes=a.yes
    )
    audit = compress_plan.Audit.open(_paths(), subject=str(root), process="offline")
    started = time.monotonic()
    try:
        res = engine.apply(paths, req, None if a.as_json else compress_offline_show.progress)
    except engine.QExited as exc:
        # It rewrote columns, then died (#3345 CLIA3-8): what it reported is on
        # the record and in the document, the run failed, and the error names
        # the exit code rather than the protocol's lines.
        res = exc.result or {"state": "failed", "reason": "", "rows": exc.columns,
                             "interrupted": []}  # fmt: skip
        out = result_doc(req, root, {**res, "state": "failed", "reason": str(exc)}, "")
        out["audit"] = _record(audit, out, started, failed=f"exit code {exc.code}")
        if a.as_json:
            emit({**out, "dry_run": False})
        else:
            compress_offline_show.print_result(out)
        raise typer.Exit(code=1) from None
    except UqsError as exc:
        audit.settle([], {"partition": str(root), "error": "refused"}, 0.0)
        raise exc
    out = result_doc(req, root, res, "")
    out["audit"] = _record(audit, out, started)
    if a.as_json:
        emit({**out, "dry_run": False})
    else:
        compress_offline_show.print_result(out)
    if res["signalled"]:
        raise typer.Exit(code=q_child.EXIT_INTERRUPTED)
    if not out["ok"]:
        raise typer.Exit(code=1)
