"""Seeding one runtime's HDB from another's: `uqs data seed` (#766).

Each runtime keeps its own HDB, and a fresh one holds only the starter pack's
two sample partitions. Comparing torq against uqf on the same history means
copying uqf's partitions of the tables both declare. The copying is
scripts/hdb/seed.q, which re-enumerates every symbol column
against the target's sym file - a plain file copy would decode, in the
target, to whatever its sym file holds at the source's indices.
"""

from __future__ import annotations

import os
import subprocess
import tempfile
from datetime import date
from pathlib import Path

from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack import coverage_loss, hdb_migrate
from uqs.stack.env import with_interpreter
from uqs.stack.hdb_fill import fill_hdb_partitions
from uqs.stack.hdb_shape import declared_tables
from uqs.stack.replay_refills import WriterOf

#: The q that copies, relative to the scripts directory.
SEED_SCRIPT = "hdb/seed.q"
#: The dry run's column check, seconds: it reads every partition, and waits on nothing.
CHECK_TIMEOUT = 600


def seed(
    target: UqsPaths,
    source: UqsPaths,
    tables: list[str] | None = None,
    first: date | None = None,
    last: date | None = None,
    overwrite: bool = False,
    dry_run: bool = False,
    hdb: Path | None = None,
    schema: Path | None = None,
    writer_of: WriterOf | None = None,
) -> str:
    """Copy `source`'s HDB partitions of `tables` (every table the target
    declares when None), dated `first`..`last` inclusive, into `target`'s.

    The target must be bootstrapped (its schema written); the source is only
    read. Returns the script's report; raises naming the table and column
    when a schema differs, with nothing written. Then fills the target's
    partitions, so a table the source lacked a column of is rectangular.
    With `dry_run`, the source's partitions in range are named and nothing
    is written, after the copy's own schema comparison (seed.q -check).
    `hdb` is the destination, `--hdb DIR`, filled and re-enumerated against
    the target runtime's schema; None, the target runtime's own HDB (#2237).
    `schema` is the database.q to copy against, None the target's bootstrapped
    one: `--hdb DIR` passes the declared schema, so this runtime's own data
    directory is neither bootstrapped nor written (#3182).
    Rows a backfill published that `overwrite` replaces lose their coverage claims, and the
    plan says so (stack/coverage_loss.py); `writer_of` is replay_tables.settle's.
    """
    if target.runtime == source.runtime:
        raise UqsError(
            f"--from-runtime {source.runtime} is the runtime being seeded - name another"
        )
    # absolute before any check: q runs with cwd at the repository root, so a
    # relative --hdb checked against this cwd would be another directory to q (STACKA-3)
    src_hdb = source.hdb_dir.absolute()
    dst_hdb = (hdb if hdb is not None else target.hdb_dir).absolute()
    if not src_hdb.is_dir():
        raise UqsError(
            f"the {source.runtime} runtime has no HDB at {src_hdb} - start it once, "
            "or backfill into it, before seeding from it"
        )
    if first is not None and last is not None and first > last:
        raise UqsError(f"no partition date lies in the range: {first} is after {last}")
    # every refusal the copy would make about the two roots, before the plan
    # too: a plan of a seed --apply refuses is a wrong answer (STACKA-11, STACK3-8)
    if hdb is not None and not dst_hdb.is_dir():
        raise UqsError(f"--hdb {dst_hdb}: no such directory on this machine")
    _refuse_roots(src_hdb, dst_hdb)
    if dry_run:
        declared = declared_tables(target)
        # seed.q's refusal of an undeclared table, before the plan too: the plan
        # counted it, and --apply then refused what the operator confirmed (#3398)
        if undeclared := [t for t in tables or () if t not in declared]:
            raise UqsError(
                f"hdb_seed: the target does not declare {', '.join(undeclared)} - only a "
                "table both runtimes declare can be seeded"
            )
    schema = (schema if schema is not None else target.generated_schema).absolute()
    env = with_interpreter(target)
    q = q_interpreter(env)
    argv = [
        str(q),
        str(target.scripts_dir / SEED_SCRIPT),
        str(src_hdb),
        str(dst_hdb),
        str(schema),
        ",".join(tables) if tables else "-",
        first.strftime("%Y.%m.%d") if first else "-",
        last.strftime("%Y.%m.%d") if last else "-",
        "1" if overwrite else "0",
    ]

    def lost(names: list[str] | None) -> list[coverage_loss.Emptied]:
        if not overwrite:
            return []
        held = _held(_pairs(src_hdb, dst_hdb, names, first, last), dst_hdb, target)
        return coverage_loss.lost(
            target, dst_hdb, held, undone="nothing was written", writer_of=writer_of
        )

    if dry_run:
        # seed.q's own pass one: a column the target declares another type is refused
        # here too (runtimes#8). shortcut: with no q or no schema the plan cannot check
        # the columns, as --apply then refuses to run at all
        if q is not None and schema.is_file() and dst_hdb.is_dir():
            try:  # -check waits on no claim; the timeout is for a q that hangs anyway
                checked = subprocess.run(
                    [*argv, "-check"], stdin=subprocess.DEVNULL, capture_output=True,
                    text=True, errors="replace", check=False, cwd=target.repo_root, env=env,
                    timeout=CHECK_TIMEOUT,
                )  # fmt: skip
            except subprocess.TimeoutExpired:
                raise UqsError(
                    f"hdb_seed: checking the source's columns did not finish in {CHECK_TIMEOUT}s "
                    "- nothing was written"
                ) from None
            if checked.returncode != 0:
                raise UqsError(_failure(checked))
        names = tables or sorted(declared)
        plan = _plan(src_hdb, dst_hdb, names, first, last, overwrite, target)
        return "\n".join([plan, *(line for e in lost(names) for line in e.said())])
    if not (dst_hdb.is_dir() and schema.is_file()):
        raise UqsError(f"the {target.runtime} runtime is not bootstrapped: no {dst_hdb}")
    if q is None:
        raise UqsError("seeding needs q, and no interpreter is runnable - set QCMD")
    argv += ["-holder", str(os.getpid())]
    # ONE HOLD over the copy and the fill after it (#3239): each took its own, so a
    # writer could land between them. Taken here, through lock.q, for this pid; the
    # two q children adopt it (-holder), and it is given back however they end.
    code = target.scripts_dir.parent  # the checkout seed.q loads its lock modules from
    try:
        hdb_migrate._write_lock(target, q, env, "acquire", dst_hdb, op="uqs data seed", code=code)
    except UqsError as exc:
        raise UqsError(
            f"hdb_seed: the target's HDB write lock is held - {exc}; stop the writers, "
            "or run it again once they have ended - nothing was written"
        ) from exc
    try:
        # stdin closed: a q whose script signals waits on stdin, so an inherited
        # terminal hung the seed silently (#1513). No timeout: killing q mid-copy
        # would leave the target half-written.
        with coverage_loss.withdrawn(target, lost(tables), writer_of=writer_of):
            result = subprocess.run(
                argv,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                errors="replace",
                check=False,
                cwd=target.repo_root,
                env=env,
            )
        if result.returncode != 0:
            raise UqsError(_failure(result))
        fill_hdb_partitions(target, hdb=dst_hdb, schema=schema, strict=True, holder=os.getpid())
    finally:
        hdb_migrate._write_lock(target, q, env, "release", dst_hdb, code=code)
    return result.stdout.strip()


def _failure(result: subprocess.CompletedProcess) -> str:
    """What a failed seed said: a refusal's one line as it is; a q error's
    message and where it was raised, not only the caret under it."""
    said = [line.rstrip() for line in (result.stderr or result.stdout).strip().splitlines()]
    said = [line for line in said if line.strip() not in ("", "^")]
    if not said:
        return f"seeding failed (exit {result.returncode})"
    if said[-1].startswith("hdb_seed: "):
        return said[-1]
    return f"seeding failed (exit {result.returncode}):\n" + "\n".join(said[:2] + said[2:][-6:])


def _refuse_roots(src_hdb: Path, dst_hdb: Path) -> None:
    """The refusals seed.q makes of its two roots, made here before a plan: one
    HDB seeded into itself or into a directory inside it - judged on the resolved
    paths, so `./` or a symlink is no way round it (STACK3-4) - and a segmented
    root (par.txt), whose partitions are in its segments (STACKA-11)."""
    src, dst = src_hdb.resolve(), dst_hdb.resolve()
    if src == dst or src in dst.parents or dst in src.parents:
        raise UqsError(
            f"the source {src_hdb} and the destination {dst_hdb} are the same HDB, or one "
            "lies inside the other - nothing was written"
        )
    for side, root in (("source", src_hdb), ("destination", dst_hdb)):
        if (root / "par.txt").exists():
            raise UqsError(
                f"the {side} is a segmented HDB (par.txt), {root}: not seeded yet - "
                "nothing was written"
            )


#: seed.q's held_rows for each table directory, as 1 or 0: the rows of the first
#: column its `.d` names.
_HELD_Q = (
    "held:{[d] if[()~key f:` sv d,`.d; :0b]; c:get f;"
    " $[count c; 0<count get ` sv d,first c; 0b]};\n"
)


def _q_string(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _held(
    candidates: list[tuple[str, str]], dst_hdb: Path, target: UqsPaths
) -> list[tuple[str, str]]:
    """The (partition, table) pairs among `candidates` that hold rows, as seed.q's
    held_rows judges them. Asked of q; with none runnable every one that has a `.d` is
    taken as held, which can over-count what the filler left empty."""
    if not candidates:
        return []
    env = with_interpreter(target)
    q = q_interpreter(env)
    if q is None:
        return candidates
    dirs = ";".join(_q_string(str(dst_hdb / d / t)) for d, t in candidates)
    script = f'{_HELD_Q}-1 "," sv string held each hsym each `$1_("";{dirs});\nexit 0\n'
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "held.q"
        path.write_text(script)
        done = subprocess.run(
            [str(q), str(path), "-q"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",
            check=False,
            timeout=60,
            env=env,
        )
    said = done.stdout.strip().splitlines()
    flags = said[0].split(",") if said else []
    if len(flags) != len(candidates):
        return candidates
    return [c for c, flag in zip(candidates, flags, strict=True) if flag == "1"]


def _pairs(
    src_hdb: Path, dst_hdb: Path, tables: list[str] | None, first: date | None, last: date | None
) -> list[tuple[str, str]]:
    """The (partition, table) pairs in range that both HDBs have, of `tables` or of any."""
    return [
        (d.name, t.name)
        for d in _days(src_hdb, first, last)
        for t in sorted(d.iterdir())
        if (tables is None or t.name in tables) and (dst_hdb / d.name / t.name / ".d").exists()
    ]


def _days(src_hdb: Path, first: date | None, last: date | None) -> list[Path]:
    """The source's day directories in range."""
    return sorted(
        d
        for d in src_hdb.iterdir()
        if d.is_dir()
        and len(d.name) == 10
        and d.name.replace(".", "").isdigit()
        and (first is None or d.name >= first.strftime("%Y.%m.%d"))
        and (last is None or d.name <= last.strftime("%Y.%m.%d"))
    )


def _plan(
    src_hdb: Path,
    dst_hdb: Path,
    tables: list[str],
    first: date | None,
    last: date | None,
    overwrite: bool,
    target: UqsPaths,
) -> str:
    """A dry run's report: the source partitions in range, and the table
    partitions the copy would write - seed.q's own count, which skips a table
    the destination already holds unless `overwrite` (STACK3-8). A table is held
    when it has rows: the empty one the filler writes into every new partition is
    not (held_rows, #3508)."""
    days = [d.name for d in _days(src_hdb, first, last)]
    pairs = [(d, t) for d in days for t in tables if (src_hdb / d / t).is_dir()]
    held = _held(_pairs(src_hdb, dst_hdb, tables, first, last), dst_hdb, target)
    writes = len(pairs) - (0 if overwrite else len(held))
    span = f"{days[0]}..{days[-1]}" if days else "none"
    kept = f"; {len(held)} the destination already holds would be " + (
        "replaced" if overwrite else "skipped"
    )
    return (
        f"would copy {writes} table partition(s) of {', '.join(tables) or 'no table'} from "
        f"{len(days)} partition(s) ({span}) of {src_hdb}{kept if held else ''}"
    )
