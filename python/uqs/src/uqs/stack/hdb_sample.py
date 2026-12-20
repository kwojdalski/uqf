"""A row-limited rehearsal copy of HDB tables: `uqs data sample` (#2812).

A schema migration is rehearsed on a small HDB, not on production volumes.
scripts/hdb/sample.q does the reading and the writing: at most `limit` rows
per table per day, every symbol column decoded against the source's sym file
and enumerated against the destination's, the schema checked before anything
is written. This module resolves and refuses the paths, runs the q, and moves
each staged table into the destination.

Nothing partial is ever visible in the destination. The q stages each table
beside the destination root (`<root>.sample-<host>-<pid>-*`), outside it, and a
table is moved in only once complete - one rename, or an atomic exchange for
`--on-conflict replace`. A run that is interrupted leaves only its stage
directory, which the next applied run removes and reports: one whose process
uqs.liveness proves gone - on this host, and not a newcomer given its pid
since the stage was last written (#2985). The destination root's write lock,
the one every uqs and q writer shares (scripts/hdb/lock.q), is held while the
run writes.

A lock is named after a root as the writers are given it, made absolute but
not resolved, as hdb_migrate and `.qetl.io.hdb_lock` do: resolving a symlinked
root put this run's lock beside the target, where no writer looks (#2985).
Only the containment checks and the stage use the resolved roots.
"""

from __future__ import annotations

import contextlib
import glob
import json
import os
import re
import shutil
import socket
import subprocess
import tempfile
from datetime import UTC, date, datetime
from pathlib import Path
from typing import Any

from uqs.interpreter import q_interpreter
from uqs.liveness import process_gone
from uqs.paths import UqsError, UqsPaths, UqsUsageError
from uqs.qsaid import said as q_said
from uqs.stack.env import with_interpreter
from uqs.stack.hdb_lock_path import write_lock
from uqs.stack.hdb_migrate import _exchange, _write_lock

#: The q that samples, relative to the scripts directory.
SAMPLE_SCRIPT = Path("hdb") / "sample.q"
#: What `--on-conflict` may say; None refuses a table the destination holds.
CONFLICTS = ("ignore", "replace")
_NAME = re.compile(r"^[A-Za-z_][A-Za-z_0-9]*$")
#: A stage directory's name after its root's: `<root>.sample-<host>-<pid>-<random>`,
#: the random part mkdtemp's, which has no `-`.
# the host holds no `.sample-`, or another destination's stage would read as this one's
_STAGE = re.compile(r"\.sample-((?:(?!\.sample-).)+)-(\d+)-[^/.-]+")


def resolve_roots(source: Path, destination: Path) -> tuple[Path, Path]:
    """The source and destination roots, resolved, or refused: a source that
    is not a directory, a destination that is a file or has no parent, and two
    roots that are the same directory or one inside the other - a destination
    inside the source would write into the HDB being sampled."""
    src = source.expanduser().resolve()
    dst = destination.expanduser().resolve()
    if not src.is_dir():
        raise UqsError(f"--hdb {source}: no HDB directory there")
    if dst.exists() and not dst.is_dir():
        raise UqsError(f"--into-hdb {destination}: a file, not an HDB directory")
    if not dst.parent.is_dir():
        raise UqsError(f"--into-hdb {destination}: its parent {dst.parent} does not exist")
    if src == dst:
        raise UqsError(f"--hdb and --into-hdb are the same directory, {src}")
    if dst.is_relative_to(src):
        raise UqsError(f"--into-hdb {dst} is inside the source HDB {src}: it would write into it")
    if src.is_relative_to(dst):
        raise UqsError(f"the source HDB {src} is inside --into-hdb {dst}")
    for root, flag in ((src, "--hdb"), (dst, "--into-hdb")):
        if (root / "par.txt").exists():
            raise UqsError(f"{flag} {root} is a segmented HDB (par.txt): not sampled yet")
    if dst.is_dir() and not _holds_hdb(dst):  # CLIA3-14
        raise UqsError(
            f"--into-hdb {destination}: a directory holding other files, not an HDB (no sym "
            "file, no date partition) - name a new directory, or one holding a sample already"
        )
    return src, dst


_PARTITION = re.compile(r"^\d{4}\.\d{2}\.\d{2}$")


def _holds_hdb(root: Path) -> bool:
    """An empty directory (hidden files aside), or one holding a sym file or a date
    partition: a sample writes sym and partitions next to whatever else is there."""
    names = [p.name for p in root.iterdir() if not p.name.startswith(".")]
    return not names or "sym" in names or any(_PARTITION.match(n) for n in names)


def lock_root(root: Path) -> Path:
    """`root` as its write lock is named after it: absolute, symlinks kept."""
    return root.expanduser().absolute()


def writer_lock(root: Path) -> Path:
    """The root's write lock file, as .qetl.io.hdb_lock names it: beside it,
    after the root as given, `..` folded as q folds it (hdb_lock_path)."""
    return write_lock(root)


def stale_stages(dst: Path) -> list[Path]:
    """The stage directories interrupted runs left beside `dst`: those whose
    process is provably gone (uqs.liveness.process_gone), the stage's last
    write the time it was alive. A live run's is not one, nor another host's."""
    found = []
    for path in sorted(dst.parent.glob(f"{glob.escape(dst.name)}.sample-*")):
        m = _STAGE.fullmatch(path.name, len(dst.name))
        if not path.name.startswith(dst.name) or not m or not path.is_dir():
            continue
        written = datetime.fromtimestamp(path.stat().st_mtime, UTC).isoformat()
        if process_gone(m.group(1), int(m.group(2)), written):
            found.append(path)
    return found


def _run(
    paths: UqsPaths,
    q: Path,
    env: dict[str, str],
    argv: list[str],
    tag: str,
) -> dict[str, Any]:
    try:
        result = subprocess.run(
            [str(q), str(paths.scripts_dir / SAMPLE_SCRIPT), *argv],
            capture_output=True,
            text=True,
            errors="replace",  # q may print bytes that are not UTF-8
            check=False,
            cwd=paths.repo_root,
            env=env,
            stdin=subprocess.DEVNULL,
            timeout=3600,
        )
    except subprocess.TimeoutExpired:
        # A refusal naming the check, not a traceback (#3398).
        raise UqsError(f"{SAMPLE_SCRIPT} did not finish within 3600s") from None
    lines = [line for line in result.stdout.splitlines() if line.startswith(tag)]
    if result.returncode != 0 or len(lines) != 1:
        text = q_said(result.stderr or result.stdout)
        raise UqsError(text.removeprefix("hdb_sample: ") or "the sample failed")
    return json.loads(lines[0][len(tag) :])


def _move_in(dst: Path, stage: Path, row: dict[str, Any]) -> None:
    """Move one staged table into the destination: a rename, or for a table
    being replaced an atomic exchange, the old one then removed."""
    staged = stage / row["partition"] / row["table"]
    final = dst / row["partition"] / row["table"]
    final.parent.mkdir(exist_ok=True)
    if row["status"] == "replace":
        _exchange(staged, final)
        shutil.rmtree(staged)
        return
    if final.exists():
        raise UqsError(f"{final} appeared while the sample was being written; it was left as it is")
    staged.rename(final)


def sample(
    paths: UqsPaths,
    source: Path,
    destination: Path,
    tables: list[str],
    days: list[date],
    limit: int,
    on_conflict: str | None = None,
    *,
    apply: bool = False,
) -> dict[str, Any]:
    """Sample `tables` on `days` from `source` into `destination`; a dry run
    unless `apply`.

    Returns the plan - every (day, table) with its status and the rows it
    takes - and, applied, what was moved in and which interrupted stages were
    removed. Raises, with nothing written, on a path, schema or conflict
    refusal. The source is only read; a dry run writes nothing anywhere.
    """
    if not tables:
        raise UqsUsageError("name the tables to sample: --table TABLE, repeatable")
    for t in tables:
        if not _NAME.fullmatch(t):
            raise UqsError(f"{t!r} is not a q table name")
    if not days:
        raise UqsError("name the days to sample: --date D, or --from D --to D")
    if limit < 1:
        raise UqsError("--rows must be at least 1")
    if on_conflict is not None and on_conflict not in CONFLICTS:
        raise UqsError(f"--on-conflict {on_conflict!r}: a sample can ignore or replace")
    src, dst = resolve_roots(source, destination)
    locked = lock_root(destination)
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("sampling an HDB needs q, and no interpreter is runnable - set QCMD")
    argv = [
        str(src),
        str(dst),
        ",".join(dict.fromkeys(tables)),
        ",".join(f"{d:%Y.%m.%d}" for d in days),
        str(limit),
        on_conflict or "refuse",
    ]
    plan = _run(paths, q, env, [*argv, "plan", "-"], "PLAN|")
    doc: dict[str, Any] = {**plan, "on_conflict": on_conflict, "applied": False}
    doc["skipped_conflicts"] = sum(r["status"] == "ignore" for r in plan["partitions"])
    if not apply:
        doc["stale_stages"] = [str(p) for p in stale_stages(dst)]
        return doc

    _write_lock(paths, q, env, "acquire", locked, op="uqs data sample")
    dst.mkdir(exist_ok=True)  # after the lock: a refused run leaves no empty directory
    stage: Path | None = None
    moved: list[dict[str, Any]] = []
    try:
        recovered = [str(p) for p in stale_stages(dst)]
        for path in recovered:
            shutil.rmtree(path)
        prefix = f"{dst.name}.sample-{socket.gethostname()}-{os.getpid()}-"
        stage = Path(tempfile.mkdtemp(prefix=prefix, dir=dst.parent))
        staged = _run(paths, q, env, [*argv, "stage", str(stage)], "STAGED|")
        for row in staged["staged"]:
            _move_in(dst, stage, row)
            moved.append(row)
    except UqsError as exc:
        if moved:
            done = ", ".join(f"{r['table']} on {r['partition']}" for r in moved)
            raise UqsError(f"{exc} - already moved in, each complete: {done}") from exc
        raise
    finally:
        if stage is not None:
            shutil.rmtree(stage, ignore_errors=True)
        with contextlib.suppress(UqsError):
            _write_lock(paths, q, env, "release", locked)
    doc.update(
        applied=True,
        moved=moved,
        copied_rows=sum(r["rows"] for r in moved),
        recovered=recovered,
    )
    return doc


def render(doc: dict[str, Any]) -> str:
    """The plan or result, for a person to read."""
    head = "sampled" if doc["applied"] else "would sample"
    out = [
        f"{head} {', '.join(doc['tables'])} from {doc['source']} into {doc['destination']}, "
        f"at most {doc['limit']:,} row(s) per table per day"
    ]
    notes = {
        "copy": "{rows:,} of {source_rows:,} row(s)",
        "replace": "{rows:,} of {source_rows:,} row(s), replacing the table there",
        "fill": "an empty table, not sampled that day, so every partition holds every table",
        "ignore": "already there: kept (--on-conflict ignore)",
        "absent": "not in the source that day, already there: kept",
        "none": "the source has no partition that day: nothing written",
    }
    for row in doc["partitions"]:
        out.append(
            f"  {row['partition']}  {row['table']:<24} " + notes[row["status"]].format(**row)
        )
    if doc["applied"]:
        out.append(f"moved in {len(doc['moved'])} table(s), {doc['copied_rows']:,} row(s)")
        for path in doc["recovered"]:
            out.append(f"removed an interrupted run's stage: {path}")
    else:
        for path in doc.get("stale_stages", []):
            out.append(f"an interrupted run's stage, removed by --apply: {path}")
    return "\n".join(out)
