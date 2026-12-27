"""One table's maintenance across an HDB: the front end of scripts/hdb/alter.q (#1755).

`uqs data alter` and `uqs data check --table` are thin: every decision
about the database - which partitions hold the table, whether they agree, what
each would be written, the journal, the undo, the final check - is the q
script's, so the same script can be copied to a host with no uqf on it and run
there with the server's own q (stack/hdb_remote.py). This module says what to
ask the script, runs it on this machine, and reads its one JSON document back.

Also here, for the runtime's OWN HDB (what `uqs --target NAME data ...` runs
on the release): its write lock, which uqf's own writers honour, and the reload
of its HDB processes once a change is written.
"""

from __future__ import annotations

import contextlib
import json
import shlex
import subprocess
import tempfile
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from uqs.interpreter import q_command, q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.qsaid import said as q_said
from uqs.stack import hdb_migrate
from uqs.stack import render as stack_render
from uqs.stack.compress import refused
from uqs.stack.env import with_interpreter
from uqs.stack.listing import _list_processes
from uqs.stack.runtime import query

#: The script, under scripts/, and the vendored KX dbmaint it loads from
#: ../../lib/kx-dbmaint: the two files a host without uqf needs.
SCRIPT = Path("hdb") / "alter.q"
DBMAINT = Path("lib") / "kx-dbmaint" / "dbmaint.q"
#: What hdb/alter.q loads to take the HDB write lock (#2740), as hdb/lock.q does.
LOCK_FILES = (
    Path("src") / "etl" / "core" / "backfill_state.q",
    Path("src") / "etl" / "core" / "io_hdb.q",
    Path("src") / "etl" / "core" / "io_hdb_staging.q",
    Path("src") / "etl" / "core" / "io_hdb_claims.q",
)

#: The operations that change a table; one per run.
CHANGES = ("reorder", "rename", "attr", "cast", "map", "addcol")
#: Every operation the script takes: the consistency check alone, the fill
#: behind `data check --table`, the changes, and the undo of one.
OPERATIONS = ("check", "fill", *CHANGES, "undo")

#: Seconds a run may take: a cast rewrites a column in every partition.
TIMEOUT_S = 6 * 3600


@dataclass(frozen=True)
class Request:
    """What to ask the script: the HDB as the host that runs it names it."""

    hdb: str
    table: str | None
    operation: str
    value: str = ""
    #: a q file declaring the table, for a fill (copied with the script when remote)
    schema: Path | None = None
    template: str | None = None
    #: the journal a change writes: the path its dry run named
    journal: str | None = None

    def __post_init__(self) -> None:
        if self.operation not in OPERATIONS:
            raise UqsError(f"unknown operation {self.operation!r}")


def args(req: Request, *, apply: bool, schema_path: str | None = None) -> list[str]:
    """The script's command line after its path: -json always, the one stdout
    document this reads. `schema_path` is the declaration's path where the
    script runs (a remote copy's), defaulting to `req.schema`."""
    out = ["-hdb", req.hdb]
    if req.operation == "undo":
        out += ["-undo", req.value]
    else:
        if not req.table:
            raise UqsError("name the table")
        out += ["-table", req.table]
        if req.operation != "check":
            out += [f"-{req.operation}", *([req.value] if req.value else [])]
    schema = schema_path or (str(req.schema) if req.schema else None)
    if schema:
        out += ["-schema", schema]
    if req.template:
        out += ["-template", req.template]
    if req.journal:
        out += ["-journal", req.journal]
    if apply:
        out.append("-apply")
    return [*out, "-json", "-q"]


def parse(result: subprocess.CompletedProcess[str], where: str) -> dict[str, Any]:
    """The script's JSON document, with its exit code as `exit_code` (#2228) - or a refusal
    saying what it printed instead."""
    lines = [line for line in (result.stdout or "").split("\n") if line.startswith("{")]
    if not lines:
        text = q_said((result.stderr or "") + (result.stdout or ""), keep=5)
        raise UqsError(
            f"hdb/alter.q {where} printed no plan (exit {result.returncode}): {text or 'nothing'}"
        )
    try:
        doc = json.loads(lines[-1])
    except ValueError:
        raise UqsError(f"hdb/alter.q {where} printed something other than JSON") from None
    return {**doc, "exit_code": result.returncode}


def run_local(paths: UqsPaths, req: Request, *, apply: bool) -> dict[str, Any]:
    """Run the script on this machine, with this runtime's q."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError(f"no q interpreter ({q_command(env)!r} is not runnable) - set QCMD")
    try:
        result = subprocess.run(
            [str(q), str(paths.scripts_dir / SCRIPT), *args(req, apply=apply)],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",  # q may print bytes that are not UTF-8
            check=False,
            cwd=paths.repo_root,
            env=env,
            timeout=TIMEOUT_S,
        )
    except subprocess.TimeoutExpired:
        raise UqsError(f"hdb/alter.q did not finish within {TIMEOUT_S}s") from None
    return parse(result, "on this machine")


@contextlib.contextmanager
def declaration(schema_text: str, table: str | None, declared: set[str]) -> Iterator[Path | None]:
    """A temporary file holding this runtime's declarations when they declare
    `table`, else None: the fill then takes its schema from a partition."""
    if not table or table not in declared:
        yield None
        return
    with tempfile.TemporaryDirectory(prefix="uqf_hdb_alter_") as tmp:
        path = Path(tmp) / "database.q"
        path.write_text(schema_text)
        yield path


# ------------------------------------------------------------ this runtime's own HDB


@contextlib.contextmanager
def write_lock(paths: UqsPaths, *, wait_s: int | str = 0, op: str = "uqs") -> Iterator[None]:
    """Hold the runtime's HDB root exclusively while a change is written: the hold
    `uqs data migrate` and the end of day take, after the end of every live claim
    of a backfill or a compression. With `wait_s` 0 a writer that is running
    refuses this; otherwise this waits for it up to `wait_s` seconds, reporting
    the wait as it goes (#3076). `op` is recorded as the holder's operation.
    TorQ's own end of day takes it too, in a stack uqs runs (uqs_hdb_fence.q,
    #3076)."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("taking the HDB write lock needs q; set QCMD")
    hdb_migrate._write_lock(paths, q, env, "acquire", wait_s=wait_s, op=op)
    try:
        yield
    finally:
        hdb_migrate._write_lock(paths, q, env, "release")


#: How a reader that serves another directory answers `reload_q`, with that directory after it.
SERVES = "serves "


def reload_q(hdb: Path) -> str:
    """What a reader is sent: TorQ's own reload (hdbstandard.q), else `\\l .` - by the process that
    serves `hdb` alone. The ports are a base port's, and the stack there may be another."""
    test = stack_render.quoted(f"test . -ef {shlex.quote(str(hdb.resolve()))} || pwd -P")
    return (
        f'@[{{[d] if[count w:system "{test}"; :"{SERVES}",first w]; '
        '$[`reload in key `.; reload d; system "l ."]; "reloaded"}; .z.d; {[e] e}]'
    )


#: What asking a reader to reload came to: only "reloaded" is `ok` (#2122).
#: "down": nothing listens, so it maps the change when it starts; "skipped":
#: it serves another directory; "not asked": uqs cannot reach it.
READER_OUTCOMES = ("reloaded", "failed", "down", "skipped", "not asked")


def reader_row(process: str, outcome: str, detail: str) -> dict[str, Any]:
    """One reader's reload: `ok` a bool, as in every --json document, and
    `outcome` what happened - "skipped" and "down" are not failures, nor
    reloads."""
    assert outcome in READER_OUTCOMES, outcome
    return {"process": process, "ok": outcome == "reloaded", "outcome": outcome, "detail": detail}


def reload_own_readers(paths: UqsPaths, base_port: int | None = None) -> list[dict[str, Any]]:
    """Ask each HDB process this runtime declares to reload: one row per
    process, its `outcome` "reloaded", "failed" or "down". `base_port` is the
    running stack's (`--base-port`), None the runtime's own: a stack started on
    another base port listens on other ports (STACKA-6)."""
    out = []
    for row in _list_processes(paths, base_port):
        if row["proctype"] != "hdb":
            continue
        try:
            said = query(reload_q(paths.hdb_dir), int(row["port"]), timeout=30)
        except Exception as exc:  # noqa: BLE001 - kola raises its own, untyped, errors
            # only nothing listening is "down"; a reset connection answered (STACKA-5)
            out.append(reader_row(row["procname"], "down" if refused(exc) else "failed", str(exc)))
            continue
        text = said.decode(errors="replace") if isinstance(said, bytes) else str(said)
        if text.startswith(SERVES):
            why = f"it {text}, not {paths.hdb_dir} - give the stack's own --base-port"
            out.append(reader_row(row["procname"], "skipped", why))
            continue
        outcome = "reloaded" if text == "reloaded" else "failed"
        out.append(reader_row(row["procname"], outcome, text))
    return out
