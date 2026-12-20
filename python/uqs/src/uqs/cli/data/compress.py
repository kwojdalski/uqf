"""`uqs data compress`: the HDB's compression, through TorQ's own `.cmp`.

Without --report, the plan - and with --apply, the run - of
cli/data/compress_plan.py (#2147, #2148): what TorQ's .cmp would compress, the
estimate, the disk it needs; then one partition at a time, audited.

`--report` reads what the HDB holds now (stack/hdb_compression.py): per table
and column the algorithm, block size and ratio, the largest uncompressed
partitions, and the partitions out of the order, or without the attribute,
that sort.csv declares. It only reports; it never compresses and never sorts.

`uqs --target TARGET data compress --report --hdb DIR` reads DIR on the target,
by a fixed helper over the target's ssh - for a TorQ server that has q and an
HDB but no uqf (#2219, stack/hdb_compression.py). It needs no remote uqs and no
deploy.env, and it is a read, so an inspection-only target runs it too. Without
--hdb the command is the release's own, run there, as before. `--apply` never
reaches a directory --hdb names on a target (cli/target/target.py refuses it): the
writer lock, the coverage hold and the reload are a managed deployment's.
"""

from __future__ import annotations

from pathlib import Path
from typing import Annotated, Any

import typer
from rich.table import Table

from uqs.cli.common import completion, safety
from uqs.cli.common.concepts import NonEmptyPath, limit_opt
from uqs.cli.common.json_out import Verbatim, emit, json_opt
from uqs.cli.common.range_options import DateOpt, DayFromOpt, DaysOpt, DayToOpt
from uqs.cli.common.safety import ConfirmsOnServer
from uqs.cli.common.shared import BasePortOpt, _die, console, data_app
from uqs.cli.common.vocabulary import duration
from uqs.cli.data import compress_offline, compress_plan
from uqs.cli.data.compress_offline import (
    OfflineOpt,
    QuiescedOpt,
    ReserveOpt,
    StopAtOpt,
    StopFileOpt,
    TmpDirOpt,
)
from uqs.cli.data.compress_plan import AlgoOpt
from uqs.cli.data.hdb_scope import AttachOpt, Handle, HdbOpt, resolve
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import hdb_compression

#: How many of the largest uncompressed partitions `--report` lists by default.
DEFAULT_LIMIT = 10

CompressJson = json_opt(
    "the plan's {ok, hdb, process, scope, config, policies, held, partitions, sample, ratios, "
    "disk, totals, result}; with --report {hdb, target, present, columns: [{table, column, "
    "files, compressed, algos, blocksizes, bytes, "
    "raw_bytes, ratio, compressed_ratio}], largest_uncompressed: [{table, partition, files, "
    "bytes}], sort_checked, sort_csv, unsorted: [{table, partition, rows, sort_by, sorted, "
    "missing_attr, declared_attr}], or null when sort_checked is false}"
)

#: Said once before a report reads: it writes nothing, but it is not free.
READ_IO_NOTE = (
    "the report writes nothing, but it reads every column file's header and the sort "
    "columns of every partition: on a large HDB that is substantial read I/O on {where}"
)
#: What the text report says when no sort.csv was given to judge by.
SORT_NOT_CHECKED = (
    "sorting not checked: no sort.csv to judge it by - give one with --sort-csv FILE "
    "(a path on the target, under --target)"
)


def _mb(n: float) -> str:
    return f"{n / 2**20:,.1f} MB"


def _ratio(x: float | None) -> str:
    return "-" if x is None else f"{x:,.1f}x"


def _ints(xs: list[int]) -> str:
    return ",".join(str(x) for x in xs) or "-"


def _why(u: dict[str, Any]) -> str:
    """What is wrong with one table directory, in words."""
    why = [] if u["sorted"] else [f"not sorted by {', '.join(u['sort_by'])}"]
    if u["missing_attr"]:
        declared = u["declared_attr"]
        why.append("missing " + ", ".join(f"{declared[c]}#{c}" for c in u["missing_attr"]))
    return "; ".join(why)


def _print_report(r: dict[str, Any], hdb: str) -> None:
    cols = r["columns"]
    if not cols:
        console.print(f"[yellow]no table files under {hdb}[/] - nothing to report")
        return
    t = Table(title=f"compression by column - {hdb}")
    right = ("files", "compressed", "on disk", "ratio")
    for h in ("table", "column", "files", "compressed", "algo", "block", "on disk", "ratio"):
        t.add_column(h, justify="right" if h in right else "left")
    for c in cols:
        t.add_row(
            c["table"], c["column"], str(c["files"]), str(c["compressed"]),
            _ints(c["algos"]), _ints(c["blocksizes"]), _mb(c["bytes"]),
            _ratio(c["compressed_ratio"]),
        )  # fmt: skip
    console.print(t)
    big = r["largest_uncompressed"]
    if big:
        b = Table(title="largest uncompressed partitions")
        for h in ("table", "partition", "files", "bytes"):
            b.add_column(h, justify="right" if h in ("files", "bytes") else "left")
        for p in big:
            b.add_row(p["table"], str(p["partition"]), str(p["files"]), _mb(p["bytes"]))
        console.print(b)
    else:
        console.print("[green]every column file is compressed[/]")
    bad = r["unsorted"]
    if bad is None:
        console.print(f"[yellow]{SORT_NOT_CHECKED}[/]")
        return
    if not bad:
        console.print("[green]every partition is in its sort.csv order, with its attributes[/]")
        return
    for u in bad:
        console.print(f"[yellow]{u['table']} {u['partition']}[/] ({u['rows']} rows): {_why(u)}")
    console.print(
        "\n[dim]Sorted data compresses far better than unsorted (KX's whitepaper "
        "measures 669x against 10x). This report never re-sorts: TorQ's wdb sorts "
        "and applies the attributes at end of day, from sort.csv.[/]"
    )


_LimitOpt = limit_opt("Show at most N of the largest uncompressed partitions")


@data_app.command("compress", cls=ConfirmsOnServer)
def compress(
    table: Annotated[
        list[str] | None,
        typer.Option(
            "--table",
            metavar="TABLE",
            help="Compress only this table; repeatable, and TABLE,TABLE also works",
            autocompletion=completion.plant_table,
        ),
    ] = None,
    older_than: Annotated[
        float | None,  # not rounded up to whole seconds: 0.99999d is not a day
        duration(
            "--older-than",
            wait=False,
            help="Only partitions at least this old, a DURATION in whole days (7d), on top "
            "of the policy's own minimum age (with --offline too)",
        ),
    ] = None,
    range_from: DayFromOpt = None,
    range_to: DayToOpt = None,
    day: DateOpt = None,
    last: DaysOpt = None,
    algo: AlgoOpt = None,
    blocksize: Annotated[
        int | None,
        typer.Option(
            "--blocksize",
            help="This run only: the logical block size, a power of two (16 is 64 KB), "
            "instead of the policy's",
        ),
    ] = None,
    level: Annotated[
        int | None,
        typer.Option(
            "--gzip-level",
            help="This run only: gzip's level, 0-9, instead of the policy's (`--level` is "
            "the log level everywhere)",
        ),
    ] = None,
    base_port: BasePortOpt = None,
    apply: safety.ApplyOpt = False,
    yes: safety.ApplyYesOpt = False,
    report: Annotated[
        bool,
        typer.Option(
            "--report",
            help="How the HDB is compressed now, per table and column, and which partitions "
            "are unsorted or lack their sort.csv attribute; changes nothing",
        ),
    ] = False,
    limit: _LimitOpt = DEFAULT_LIMIT,
    hdb: HdbOpt = None,
    attach: AttachOpt = None,
    sort_csv: Annotated[
        str | None,
        typer.Option(
            "--sort-csv",
            click_type=NonEmptyPath(path_type=str),
            metavar="FILE",
            help="With --report: judge sorting by this sort.csv, a path on the machine the "
            "report reads (the target's, under --target). Without it --hdb on a target is "
            "reported as sorting not checked",
        ),
    ] = None,
    offline: OfflineOpt = False,
    tmp_dir: TmpDirOpt = None,
    stop_file: StopFileOpt = None,
    stop_at: StopAtOpt = None,
    reserve_bytes: ReserveOpt = None,
    quiesced: QuiescedOpt = False,
    as_json: CompressJson = False,
) -> None:
    """The HDB's compression, through TorQ's own `.cmp`: plan, run or report it.

    Without --report: what TorQ's .cmp, in housekeeping1, would compress -
    the partitions and columns and their state now, which policy each table
    takes, the saving estimated on a sample, the free disk the run needs.
    Partitions the coverage ledger says are still being written are held.
    --date/--from/--to/--days name whole days, compressed whatever the
    policy's minimum age - a bound off a midnight is refused, and --days 3 is
    the three days before today; --algo/--blocksize/--gzip-level change this run alone. With
    --apply, after asking: one partition at a time, each checked, stopping at
    the first failure, then one HDB reload.

    `--report` lists, per table and column, the algorithm, block size and
    compression ratio `-21!` reads; the largest uncompressed partitions; and
    the partitions that are not sorted, or lack the attribute, that sort.csv
    declares - the order and attribute the wdb gives a partition at end of
    day. It reads file headers and the sort columns and writes nothing - on
    a large HDB that is still substantial read I/O. Without --hdb or
    --attachment (an attachment whose HDB is on this machine): this runtime's
    HDB (`uqs --target TARGET data compress --report` is a release's own).
    `uqs --target TARGET data compress --report --hdb DIR` reads DIR on the
    target, over its ssh with its q, and needs no uqf there; its sorting is
    checked only against --sort-csv's file.

    `--offline` compresses a local HDB in a q process of this command instead: no
    housekeeping, no IPC, no reload, and nothing stopped or started. It needs
    --table, a range or --older-than, --tmp-dir on the HDB's filesystem, and your
    word, --quiesced, that readers and writers are stopped, for --apply. It reads
    the compression policy as the managed run does: each column's algorithm, block
    size, level and minimum age; a column the policy leaves uncompressed is held.
    Each column is compressed into a copy, verified, and swapped in by rename,
    journaled in --tmp-dir; a rerun skips what is done. --stop-file and --stop-at
    end it cleanly before the next column. The newest partition is never touched.
    --report says how the selection is compressed and what an interrupted run left.
    """
    try:
        if limit != DEFAULT_LIMIT and (offline or not report):
            raise UqsUsageError(
                "--limit is for --report without --offline: how many of the largest "
                "uncompressed partitions it lists"
            )
        if offline:
            compress_offline.run(
                compress_offline.Args(
                    table, older_than, range_from, range_to, day, last, algo, blocksize, level,
                    hdb, attach, report, apply, yes, quiesced, tmp_dir, stop_file, stop_at,
                    reserve_bytes or 0, base_port, sort_csv, as_json,
                )
            )  # fmt: skip
            return
        if given := [
            f
            for f, v in (
                ("--tmp-dir", tmp_dir),
                ("--stop-file", stop_file),
                ("--stop-at", stop_at),
                ("--reserve-bytes", reserve_bytes),
                ("--quiesced", quiesced or None),
            )
            if v is not None
        ]:
            raise UqsUsageError(f"{given[0]} is for --offline")
        if not report:
            given = (("--hdb", hdb), ("--attachment", attach), ("--sort-csv", sort_csv))
            if flags := [f for f, v in given if v is not None]:
                raise UqsUsageError(
                    f"{flags[0]} is for --report: the plan and the run are housekeeping1's, on "
                    "this runtime's HDB (`uqs --target TARGET data compress` for a release's)"
                )
            sc = compress_plan.scope_given(
                table, older_than, base_port, range_from, range_to, day, last,
                algo, blocksize, level,
            )  # fmt: skip
            compress_plan.plan_and_apply(sc, apply=apply, yes=yes, as_json=as_json)
            return
        plan_options = {
            "--apply": apply, "--table": table, "--older-than": older_than, "--date": day,
            "--from": range_from, "--to": range_to, "--days": last, "--algo": algo,
            "--blocksize": blocksize, "--gzip-level": level, "--base-port": base_port,
        }  # fmt: skip
        # given is not None, never truthy: --gzip-level 0 is given (#3246)
        if given := [f for f, v in plan_options.items() if v is not None and v is not False]:
            raise UqsUsageError(
                f"--report reads the whole HDB and changes nothing: not with {', '.join(given)}"
            )
        handle = resolve(attach, hdb, writes=False)
        if handle.ssh:
            raise UqsUsageError(
                f"--report reads the HDB's files on this machine, and {attach}'s is on "
                f"{handle.ssh}: run `uqs data compress --report --hdb {handle.hdb}` there"
            )
        if handle.target is not None:
            r, shown = _target_report(handle, limit, sort_csv, as_json), handle.hdb
        else:
            root = Path(handle.hdb)
            if not root.is_dir():
                if as_json:
                    emit({"hdb": str(root), "present": False})
                else:
                    console.print(f"[yellow]no HDB at {root}[/] - nothing to report")
                return
            if not as_json:
                console.print(f"[dim]{READ_IO_NOTE.format(where='this machine')}[/]")
            sort = Path(sort_csv).expanduser().resolve() if sort_csv else None
            sort = sort or hdb_compression.sort_csv(handle.paths)
            r = hdb_compression.report(handle.paths, limit, hdb=root, sort=sort)
            shown = str(root)
    except UqsError as exc:
        _die(exc)
    target = handle.target.name if handle.target else None
    if as_json:
        unsorted = r["unsorted"]
        if unsorted is not None:
            unsorted = [{**u, "declared_attr": Verbatim(u["declared_attr"])} for u in unsorted]
        emit({"hdb": shown, "target": target, "present": True, **r, "unsorted": unsorted})
        return
    _print_report(r, f"{shown} on target {target}" if target else shown)


def _target_report(
    handle: Handle, limit: int, sort_csv: str | None, as_json: bool
) -> dict[str, Any]:
    """The report of a directory on a target, by the fixed helper over its ssh."""
    assert handle.target is not None
    if not as_json:
        where = f"target {handle.target.name}"
        console.print(f"[dim]{READ_IO_NOTE.format(where=where)}[/]")
    return hdb_compression.remote_report(
        handle.paths, handle.target, handle.hdb, limit, sort=sort_csv
    )
