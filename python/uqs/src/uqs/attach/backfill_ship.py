"""A backfill shipped to the stack's machine rather than streamed to it (#3548).

`uqs job backfill W --attachment NAME --writer [USER@]HOST:/ABS/PATH` runs the extractor with
`-spool`: each window's message is kept in a local spool, in the shape and chunks the wire would
carry (src/etl/core/io_remote_spool.q), and nothing is written anywhere. The spool is then
copied to the stack's machine - `rsync -a --partial` over `ssh -o BatchMode=yes`, so a dropped
link resumes - and `uqs job receiver import` is run there over ssh: it replays the spool
through the receiver's own admission, journal and fenced HDB writer and prints which batches it
committed. Coverage here moves only for those (scripts/jobs/attached_ship_cover.q).
The remote HDB is written only by that import.

A re-run is safe at every step: rsync resumes, a batch the journal holds is a duplicate, and a
window already covered is not covered twice.
"""

from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from uqs.attach import backfill_remote, backfill_run, receiver_contract, ship_writer
from uqs.attach.backfill import state_dir_of
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths

COVER = Path("scripts") / "jobs" / "attached_ship_cover.q"
#: Where a shipped spool waits on the stack's machine, under its uqf root.
REMOTE_SPOOLS = "state/ship"
SSH = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=30"]
Runner = Callable[..., subprocess.CompletedProcess]


def _quote(text: str) -> str:
    return shlex.quote(text)


def copy(
    to: ship_writer.Ship, spool: Path, remote_spool: str, runner: Runner = subprocess.run
) -> None:
    """Copy the spool to `remote_spool` on the stack's machine; run again, it resumes."""
    made = runner(
        ["ssh", *SSH, to.ssh, f"mkdir -p {_quote(remote_spool)}"],
        capture_output=True, text=True, check=False,
    )  # fmt: skip
    if made.returncode != 0:
        raise UqsError(f"ssh to {to.ssh} failed: {(made.stderr or '').strip()}")
    sent = runner(
        ["rsync", "-a", "--partial", "--exclude", "*.tmp", "-e", f"ssh {' '.join(SSH)}",
         f"{spool}/", f"{to.ssh}:{remote_spool}/"],
        capture_output=True, text=True, check=False,
    )  # fmt: skip
    if sent.returncode != 0:
        raise UqsError(
            f"rsync to {to.ssh}:{remote_spool} failed (run the command again to resume): "
            f"{(sent.stderr or '').strip()}"
        )


def run_import(
    to: ship_writer.Ship,
    contract: str,
    attachment: str,
    remote_spool: str,
    runner: Runner = subprocess.run,
) -> dict[str, Any]:
    """`uqs job receiver import` on the stack's machine: the one JSON line it prints. It exits
    non-zero for a refused batch yet still prints, so the line - not the exit - is what is read."""
    command = (
        f"cd {_quote(to.root)} && uqs job receiver import --contract {_quote(contract)} "
        f"--attachment {_quote(attachment)} --spool {_quote(remote_spool)}"
    )
    done = runner(["ssh", *SSH, to.ssh, command], capture_output=True, text=True, check=False)
    for line in reversed((done.stdout or "").splitlines()):
        if line.startswith("{"):
            return json.loads(line)
    raise UqsError(
        f"the import on {to.ssh} printed no report (exit {done.returncode}): "
        f"{(done.stderr or done.stdout or '').strip()}"
    )


def cover(paths: UqsPaths, state_dir: Path, spool: Path, report: dict[str, Any]) -> list[str]:
    """File coverage here for the batches the import committed, and only those."""
    committed = list(report.get("committed", []))
    if not committed:
        return []
    q = q_interpreter(os.environ)
    if q is None:
        raise UqsError("no q interpreter - set $QCMD, or put q on PATH; coverage is filed by q")
    argv = [str(q), str(paths.repo_root / COVER), "-spool", str(spool),
            "-committed", ",".join(committed)]  # fmt: skip
    if report.get("unreloaded"):
        argv += ["-unreloaded", ",".join(report["unreloaded"])]
    done = subprocess.run(
        argv, cwd=paths.repo_root, env={**os.environ, "UQF_STATUS_DIR": str(state_dir)},
        stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False,
    )  # fmt: skip
    if done.returncode != 0:
        raise UqsError(f"coverage not filed (batches are committed): {done.stdout}{done.stderr}")
    return committed


def ship(
    paths: UqsPaths,
    attachment: str,
    worker: str,
    version: str,
    bound_from: datetime,
    bound_to: datetime,
    *,
    writer: str,
    guard: Callable[[], None],
    mode: str,
    on_conflict: str | None = None,
    verbose: bool = False,
    trace: bool = False,
    runner: Runner = subprocess.run,
) -> tuple[dict[str, Any], int]:
    """Extract into a spool, ship it, import it there, and file coverage for what it committed.
    Returns the report and the exit code: the extractor's when it failed, else 1 for a refused
    batch and 3 for committed rows a reader does not show yet."""
    to = ship_writer.parse(writer)
    guard()  # the layer above refuses an inspection-only target before anything reaches it
    contract = receiver_contract.export(paths, worker).identity
    run_id = datetime.now(UTC).strftime("%Y%m%dT%H%M%S%fZ")
    state_dir = state_dir_of(paths, attachment)
    spool = state_dir / "ship" / run_id / "spool"
    spool.mkdir(parents=True)
    try:
        launched, plan = backfill_remote.launch_remote(
            paths, attachment, worker, version, bound_from, bound_to, writer=writer, mode=mode,
            on_conflict=on_conflict, verbose=verbose, trace=trace, spool=spool,
        )  # fmt: skip
    except BaseException:  # refused before it started: nothing to keep
        shutil.rmtree(spool.parent, ignore_errors=True)
        raise
    code, result = backfill_run.follow(launched)
    report: dict[str, Any] = {"mode": mode, "job": worker, "writer": writer, "plan": plan,
                              "spool": str(spool), "extract": result}  # fmt: skip
    if not any(spool.glob("*.msg")):  # a dry run, or nothing to fetch
        return {**report, "shipped": False}, code
    remote_spool = f"{to.root}/{REMOTE_SPOOLS}/{attachment}/{run_id}"
    copy(to, spool, remote_spool, runner)
    imported = run_import(to, contract, attachment, remote_spool, runner)
    filed = cover(paths, state_dir, spool, imported)
    report |= {"shipped": True, "remote_spool": remote_spool, "import": imported, "covered": filed}
    if code:
        return report, code
    return report, 1 if imported.get("refused") else 3 if imported.get("unreloaded") else 0
