"""`uqs data compress --offline`: compress an HDB in a local q process, with no
housekeeping, no IPC and no reload.

scripts/hdb/compress_offline.q does the work, one column at a time, with a
durable journal, a verified copy, and a claim on `table/partition` for each
partition it works on (`.qetl.io.claimed`, in that q process). This module
resolves and refuses the paths, asks the q for its plan or its run, and reads the
result back; cli/data/compress_offline.py is the command.

NOTHING HERE STARTS, STOPS OR RELOADS ANYTHING. The operator quiesces readers and
writers (`--quiesced`), and reloads the readers afterwards.

Where it writes, and so what a preview must say (`writes`):
  scratch   <tmp-dir>/uqs-compress-<id>/ - the copy being made, the backup of the
            source while it is swapped in, and the journal. <id> is a hash of the
            HDB's path, so two HDBs sharing a --tmp-dir keep apart.
  claims    <hdb>.write.claims, beside the HDB, while a partition is worked on.
  the HDB   the column files themselves, replaced by rename.
The scratch must be on the HDB's filesystem, so the install is a rename and
never a copy.
"""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
import tempfile
from collections.abc import Callable
from dataclasses import dataclass
from datetime import UTC, date, datetime
from pathlib import Path
from typing import Any

from uqs.interpreter import q_interpreter
from uqs.liveness import process_gone
from uqs.paths import UqsError, UqsPaths
from uqs.stack.compression import COMPRESSION_CONFIG
from uqs.stack.env import with_interpreter
from uqs.stack.hdb_lock_path import claims_register, normalized, write_lock

#: The q the command runs, relative to the scripts directory.
SCRIPT = Path("hdb") / "compress_offline_main.q"
#: The algorithms q's `set` writes, by number; `none` (decompressing) is the managed path's.
ALGO_NUMBERS = {"qipc": 1, "gzip": 2, "snappy": 3}
#: The states a column, a partition and a run end in. A run is only the first four.
#: A column is `changed` - listed, never touched - when a writer kept replacing its table.
#: A column is also `held` - listed, never touched - when the policy leaves it
#: uncompressed, no policy row reaches it, or it is younger than its minimum age.
RUN_STATES = ("completed", "stopped", "failed", "recovery-required")
#: A partition's states rank worst first.
_RANK = ("recovery-required", "failed", "stopped", "pending", "completed")
BLOCKSIZES = range(12, 21)
LEVELS = range(0, 10)


@dataclass(frozen=True)
class Request:
    """What to ask the q: the HDB, the tables, the partitions, the codec and the limits.

    Each column takes its codec and its minimum age from the compression policy, as
    managed compression does (scripts/hdb/compress_offline.q, THE POLICY, #3374);
    `algo`, `blocksize` and `level` replace the policy's for this run when given."""

    root: Path
    tables: tuple[str, ...]
    #: first and last partition, both included; None for open. Naming either sets the
    #: policy's minimum age aside, as a managed run that names its days does.
    first: date | None
    last: date | None
    #: the least age, in whole days, on top of each column's policy minimum age (in
    #: its place when a partition is named) - managed compression's --older-than
    older: int = 0
    algo: str | None = None
    blocksize: int | None = None
    level: int | None = None
    #: the policy's CSV; None for this tree's (scripts/torqconfig/compressionconfig.csv)
    policy: Path | None = None
    tmp_dir: Path | None = None
    stop_file: Path | None = None
    stop_at: datetime | None = None
    reserve_bytes: int = 0


def scratch_dir(req: Request) -> Path:
    """This HDB's own scratch directory under --tmp-dir: named after the root as its
    write lock is (hdb_lock_path.normalized), so `hdb/`, `./hdb` and the absolute
    spelling share one scratch directory and one lock (STACK3-3)."""
    assert req.tmp_dir is not None
    digest = hashlib.sha1(normalized(req.root).encode()).hexdigest()[:12]
    return req.tmp_dir / f"uqs-compress-{digest}"


def validate(req: Request) -> Request:
    """The request, or a refusal that names the option at fault."""
    if not req.root.is_dir():
        raise UqsError(f"no HDB directory at {req.root}")
    if (req.root / "par.txt").exists():
        raise UqsError(f"{req.root} is a segmented HDB (par.txt): not compressed offline yet")
    if req.algo is not None and req.algo not in ALGO_NUMBERS:
        raise UqsError(
            f"--algo {req.algo}: offline compression writes {', '.join(ALGO_NUMBERS)}; "
            "decompressing is not offered"
        )
    if req.blocksize is not None and req.blocksize not in BLOCKSIZES:
        raise UqsError(f"--blocksize {req.blocksize}: a power of two from 12 to 20 (16 is 64 KB)")
    if req.level is not None and req.level not in LEVELS:
        raise UqsError(f"--gzip-level {req.level}: gzip's level is 0 to 9")
    if req.algo not in (None, "gzip") and req.level:
        raise UqsError(f"--gzip-level is gzip's: it means nothing to --algo {req.algo}")
    if req.older < 0:
        raise UqsError("--older-than cannot be negative")
    if req.reserve_bytes < 0:
        raise UqsError("--reserve-bytes cannot be negative")
    if req.tmp_dir is None:
        raise UqsError("name the scratch directory: --tmp-dir DIR, on the HDB's filesystem")
    tmp = req.tmp_dir
    if not tmp.is_dir():
        raise UqsError(f"--tmp-dir {tmp}: no such directory - create it on the HDB's filesystem")
    if tmp.resolve().is_relative_to(req.root.resolve()):
        raise UqsError(f"--tmp-dir {tmp} is inside the HDB {req.root}")
    if tmp.stat().st_dev != req.root.stat().st_dev:
        raise UqsError(
            f"--tmp-dir {tmp} is not on the HDB's filesystem: the install is a rename, and "
            "across filesystems it would be a copy of every column"
        )
    return req


def writes(req: Request) -> list[dict[str, str]]:
    """Every place a run writes, for a preview and a report to disclose."""
    scratch = scratch_dir(req)
    return [
        {
            "what": "scratch",
            "path": str(scratch),
            "note": "the compressed copy of one column, "
            "the backup of its source while it is swapped in, the probe of the codec",
        },
        {
            "what": "journal",
            "path": str(scratch / "journal"),
            "note": "one file per column, "
            "rewritten by temp file, fsync and rename: started, installing, installed",
        },
        {
            "what": "lock",
            "path": str(write_lock(req.root)),
            "note": "the root's write lock, taken for an instant each time a claim is made or "
            "given up",
        },
        {
            "what": "claims",
            "path": str(claims_register(req.root)),
            "note": "one claim, table/partition, while a partition's table is worked on",
        },
        {
            "what": "hdb",
            "path": str(req.root),
            "note": "each column's files replaced by rename, once its copy is verified",
        },
    ]


def _q_stamp(moment: datetime) -> str:
    return moment.astimezone(UTC).strftime("%Y.%m.%dD%H:%M:%S.%f") + "000"


def _day(day: date | None) -> str:
    return "none" if day is None else f"{day:%Y.%m.%d}"


def _given(value: int | None) -> str:
    return "none" if value is None else str(value)


def _argv(req: Request, mode: str, policy: Path) -> list[str]:
    assert req.tmp_dir is not None
    return [
        mode,
        str(req.root),
        ",".join(req.tables),
        _day(req.first),
        _day(req.last),
        str(req.older),
        _given(None if req.algo is None else ALGO_NUMBERS[req.algo]),
        _given(req.blocksize),
        _given(req.level),
        str(policy),
        str(scratch_dir(req)),
        "none" if req.stop_file is None else str(req.stop_file),
        "none" if req.stop_at is None else _q_stamp(req.stop_at),
        str(req.reserve_bytes),
        sys.executable or "none",
    ]


def _q(paths: UqsPaths) -> tuple[Path, dict[str, str]]:
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError(
            "compressing an HDB offline needs q, and no interpreter is runnable - set QCMD"
        )
    return q, env


#: A line of the q script's protocol (`COLUMN|{...}`, `RESULT|{...}`): data, never
#: the words of a refusal.
_PROTOCOL = re.compile(r"^[A-Z]+\|")


class QExited(UqsError):
    """The q exited non-zero after it had reported work (#3345 CLIA3-8): an OOM or
    a kill -9 after its last column. `columns` are the COLUMN rows it reported -
    those columns were rewritten - and `result` its RESULT, when it got that far."""

    def __init__(
        self, message: str, code: int, columns: list[dict], result: dict[str, Any] | None
    ) -> None:
        super().__init__(message)
        self.code, self.columns, self.result = code, columns, result


def _refusal(stderr: str, stdout: str, code: int) -> str:
    """The q's own last words, without its protocol lines; else its exit code."""
    said = [ln for ln in (stderr or stdout).strip().splitlines() if not _PROTOCOL.match(ln)]
    if not said and stderr:
        said = [ln for ln in stdout.strip().splitlines() if not _PROTOCOL.match(ln)]
    text = " ".join(said[-3:]).removeprefix("compress_offline: ")
    return text or f"the q script exited with code {code}"


def _run(
    paths: UqsPaths, req: Request, mode: str, tag: str, on_column: Callable[[dict], None] | None
) -> dict[str, Any]:
    """Run the q for `mode`; `on_column` sees each COLUMN line as it arrives."""
    q, env = _q(paths)
    policy = req.policy or paths.scripts_dir / COMPRESSION_CONFIG
    cmd = [str(q), str(paths.scripts_dir / SCRIPT), *_argv(req, mode, policy)]
    out: list[str] = []
    columns: list[dict] = []
    result: dict[str, Any] | None = None
    with tempfile.TemporaryFile("w+") as err:
        proc = subprocess.Popen(  # noqa: S603 - argv, never a shell
            cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=err,
            text=True, errors="replace", cwd=paths.repo_root, env=env,
        )  # fmt: skip
        assert proc.stdout is not None
        for line in proc.stdout:
            out.append(line)
            if line.startswith("COLUMN|"):
                columns.append(json.loads(line[len("COLUMN|") :]))
                if on_column:
                    on_column(columns[-1])
            elif line.startswith(tag + "|"):
                result = json.loads(line[len(tag) + 1 :])
        code = proc.wait()
        err.seek(0)
        stderr = err.read()
    if code != 0 and mode == "apply" and (columns or result is not None):
        said = _refusal(stderr, "".join(out), code)
        converted = sum(1 for c in columns if c.get("state") == "converted")
        raise QExited(
            f"the q exited with code {code} after converting {converted} column(s) - {said}",
            code, columns, result,
        )  # fmt: skip
    if code != 0 or result is None:
        raise UqsError(_refusal(stderr, "".join(out), code))
    return result


def plan(paths: UqsPaths, req: Request) -> dict[str, Any]:
    """What the q finds: the partitions' columns and their state, the newest
    partition, and the journal's unfinished work. Reads only; refuses the newest
    partition and an unreadable HDB."""
    doc = _run(paths, validate(req), "plan", "PLAN", None)
    doc["writes"] = writes(req)
    doc["scratch"] = str(scratch_dir(req))
    return doc


def apply(
    paths: UqsPaths, req: Request, on_column: Callable[[dict], None] | None = None
) -> dict[str, Any]:
    """Compress the columns the plan names; the q's RESULT, whose `state` is
    completed, stopped, failed or recovery-required. Raises, with nothing
    touched, when the codec cannot be written by this q."""
    return _run(paths, validate(req), "apply", "RESULT", on_column)


def worst(states: list[str]) -> str:
    """The worst of `states`, by _RANK."""
    return next((s for s in _RANK if s in states), "completed")


def partitions(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The run's rows grouped by (partition, table): each with its state, its
    columns and its bytes before and after."""
    out: dict[tuple[str, str], dict[str, Any]] = {}
    for r in rows:
        g = out.setdefault(
            (r["partition"], r["table"]),
            {"partition": r["partition"], "table": r["table"], "columns": []},
        )
        g["columns"].append({k: v for k, v in r.items() if k not in ("partition", "table")})
    for g in out.values():
        cols = g["columns"]
        g["state"] = worst(
            [{"converted": "completed", "skipped": "completed", "absent": "completed",
              "held": "completed", "changed": "completed"}.get(
                c["state"], c["state"]) for c in cols]
        )  # fmt: skip
        g["bytes_before"] = sum(c.get("bytes_before", 0) for c in cols)
        g["bytes_after"] = sum(c.get("bytes_after", 0) for c in cols)
    return list(out.values())


def totals(rows: list[dict[str, Any]]) -> dict[str, Any]:
    """Columns by state, and the bytes of the columns converted before and after."""
    by: dict[str, int] = {}
    for r in rows:
        by[r["state"]] = by.get(r["state"], 0) + 1
    done = [r for r in rows if r["state"] == "converted"]
    return {
        "columns": by,
        "bytes_before": sum(r["bytes_before"] for r in done),
        "bytes_after": sum(r["bytes_after"] for r in done),
    }


def live_holders(root: Path) -> list[str]:
    """Who holds the root's write lock or a claim on it, provably alive: what
    `--quiesced` refuses to be told over. A holder that is gone leaves its lock
    or claim behind, and the coordinator breaks it (`take_lock_file`), so a
    killed run does not block its own recovery. An entry with no readable owner
    is a holder being made, and counts."""
    found = []
    for entry in (write_lock(root), *sorted(claims_register(root).glob("c.*"))):
        if not entry.exists():
            continue
        try:
            owner = json.loads((entry / "owner").read_text())
            host, pid = str(owner["host"]), int(owner["pid"])
            gone = process_gone(host, pid, owner.get("started"), owner.get("pid_space"))
        except OSError, ValueError, KeyError:
            found.append(f"{entry} (no readable owner)")
            continue
        if not gone:
            found.append(f"{entry} (process {pid} on {host})")
    return found
