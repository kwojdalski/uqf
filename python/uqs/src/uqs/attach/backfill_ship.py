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
window already covered is not covered twice. A run with nothing left to fetch, on coverage the
readers never showed, ships an empty spool: that import only asks the readers again.
"""

from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
import tempfile
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, NamedTuple

from uqs import state
from uqs.attach import (
    backfill_child,
    backfill_owner,
    backfill_remote,
    backfill_run,
    config,
    receiver_contract,
    ship_state,
    ship_writer,
)
from uqs.attach.backfill import state_dir_of
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack import run_modes, runs

COVER = Path("scripts") / "jobs" / "attached_ship_cover.q"
#: Where a shipped spool waits on the stack's machine, under its uqf root.
REMOTE_SPOOLS = "state/ship"
#: The one line COVER prints, then its JSON.
COVERED_LINE = "COVERED "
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
        capture_output=True, text=True, errors="replace", check=False,
    )  # fmt: skip
    if made.returncode != 0:
        raise UqsError(f"ssh to {to.ssh} failed: {(made.stderr or '').strip()}")
    sent = runner(
        ["rsync", "-a", "--partial", "--exclude", "*.tmp", "-e", f"ssh {' '.join(SSH)}",
         f"{spool}/", f"{to.ssh}:{_quote(remote_spool)}/"],
        capture_output=True, text=True, errors="replace", check=False,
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
    """`uqs job receiver import` on the stack's machine: the one JSON line it prints, the last
    that is a report - a login banner or another command's answer may be JSON too. Its exit must
    be the one that report ends in: an import that was killed, or a link that dropped, is not
    one that finished, whatever was printed. Run again, its committed batches are duplicates.

    @raise UqsError when there is no report, or the exit is not its own"""
    # the project's own uqs when it has one: a non-interactive ssh often has none on PATH
    command = (
        f"cd {_quote(to.root)} && if [ -x .venv/bin/uqs ]; then U=.venv/bin/uqs; else U=uqs; fi; "
        f'"$U" job receiver import --contract {_quote(contract)} '
        f"--attachment {_quote(attachment)} --spool {_quote(remote_spool)}"
    )
    done = runner(
        ["ssh", *SSH, to.ssh, command],
        capture_output=True,
        text=True,
        errors="replace",
        check=False,
    )
    for line in reversed((done.stdout or "").splitlines()):
        if (report := _report_of(line)) is None:
            continue
        # as `receiver import` exits (cli/job/backfill_receive.py)
        ends = 1 if report["refused"] else 3 if readers_owe(report) else 0
        if done.returncode != ends:
            raise UqsError(
                f"the import on {to.ssh} did not end as it reported (exit {done.returncode}, "
                f"not {ends}): its spool is kept - run the command again to import it again. "
                f"{(done.stderr or '').strip()}"
            )
        return report
    if done.returncode == 127:
        raise UqsError(
            f"uqs was not found on {to.ssh}: tried {to.root}/.venv/bin/uqs and `uqs` on the "
            "login PATH - install the project there, or put uqs on that PATH"
        )
    raise UqsError(
        f"the import on {to.ssh} printed no report (exit {done.returncode}): "
        f"{(done.stderr or done.stdout or '').strip()}"
    )


def _report_of(line: str) -> dict[str, Any] | None:
    """`line` as an import's report - every batch by its outcome (.qetl.io.remote.spool.report) -
    or None when it is anything else: a banner, an error, another command's document."""
    if not line.startswith("{"):
        return None
    try:
        got = json.loads(line)
    except ValueError:
        return None
    named = [got.get(k) for k in ("committed", "duplicate", "unreloaded")]
    refused = got.get("refused")
    if not all(isinstance(ids, list) and all(isinstance(i, str) for i in ids) for ids in named):
        return None
    if not isinstance(refused, list) or not all(
        isinstance(r, dict) and isinstance(r.get("batch_id"), str) for r in refused
    ):
        return None
    return got


class Filed(NamedTuple):
    """What `cover` did: the batches it filed, whether a claim is still held back, the spool's
    batches the report did not name, and those it named that the spool does not hold - with any
    of these, nothing was filed."""

    ids: list[str]
    held: bool
    unnamed: list[str] = []
    foreign: list[str] = []


def cover(
    paths: UqsPaths,
    state_dir: Path,
    spool: Path,
    report: dict[str, Any],
    *,
    attachment: str,
    worker: str,
    owed: str | None = None,
    asked: datetime | None = None,
) -> Filed:
    """File coverage here for the batches the import committed, and only those, holding the
    attachment as `worker`'s run while q writes the ledger. `owed` names a dataset whose
    coverage earlier runs filed and could not release: it is, once the readers have reloaded.
    `asked` is when the import began: a claim filed since is not one its readers were asked for.
    The spool is read, so it also says which of its batches the report leaves out."""
    committed = list(report.get("committed", []))
    unreloaded = readers_owe(report)
    if not committed and (unreloaded or owed is None) and not any(spool.glob("*.msg")):
        return Filed([], False)
    q = q_interpreter(os.environ)
    if q is None:
        raise UqsError("no q interpreter - set $QCMD, or put q on PATH; coverage is filed by q")
    # a file, not an argument: Linux refuses one over 128 KiB, some 3,900 ids
    ids = spool.parent / "committed.ids"
    state.write_atomic(ids, "".join(f"{i}\n" for i in committed))
    refused = spool.parent / "refused.ids"
    state.write_atomic(refused, "".join(f"{r['batch_id']}\n" for r in report.get("refused", [])))
    argv = [str(q), str(paths.repo_root / COVER), "-spool", str(spool), "-committed", str(ids),
            "-refused", str(refused)]  # fmt: skip
    if unreloaded:
        argv += ["-unreloaded"]
    if owed is not None:
        argv += ["-owed", owed]
    if asked is not None:
        argv += ["-asked", runs.to_q_timestamp(asked)]
    if report.get("calendar"):  # the destination stack's roll calendar: claims name its partitions
        argv += ["-calendar", report["calendar"]]
    destination = state_dir.name.rpartition("-")[2]
    with tempfile.TemporaryFile() as out:
        with config.locked(attachment):
            backfill_owner.refuse_while_active(attachment, then=backfill_run.AGAIN)
            proc = backfill_child.start(
                argv, cwd=paths.repo_root, out=out,
                env={**os.environ, "UQF_STATUS_DIR": str(state_dir)},
                claim=lambda pid: backfill_owner.claim(attachment, worker, pid, destination),
            )  # fmt: skip
        code = backfill_child.finish(proc, attachment, worker)
        out.seek(0)
        said = out.read().decode(errors="replace")
    if code != 0:
        raise UqsError(f"coverage not filed (batches are committed): {said}")
    line = next(x for x in reversed(said.split("\n")) if x.startswith(COVERED_LINE))
    got = json.loads(line[len(COVERED_LINE) :])
    if got.get("foreign"):
        return Filed([], False, foreign=got["foreign"])
    return Filed(committed, got["held"] > 0, got.get("unnamed", []))


def readers_owe(report: dict[str, Any]) -> bool:
    """Whether the import's readers do not show the rows: a batch is named unreloaded, or the
    readers were asked and failed - all an import of an empty spool can say."""
    return bool(report.get("unreloaded")) or report.get("reload") == "failed"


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
    Returns the report and the exit code: the extractor's when it failed, else 1 for a batch
    refused or not reported and 3 for committed rows a reader does not show yet."""
    to = ship_writer.parse(writer)
    guard()  # the layer above refuses an inspection-only target before anything reaches it
    contract = receiver_contract.export(paths, worker).identity
    state_dir = state_dir_of(paths, attachment)
    backfill_owner.refuse_while_active(attachment, None, then="ship again")
    # what an earlier run left - extracted but not yet covered - goes first, to the same remote path
    # so rsync resumes; what it covers is then not planned again. A rehearsal (validate, plan,
    # dry-run) writes nothing: it only says what is waiting
    waiting = ship_state.pending(state_dir, worker, writer)
    rehearsal = mode in run_modes.REHEARSAL_MODES
    if not rehearsal:
        ship_state.drop_abandoned(state_dir)
        waiting = [run_dir for run_dir in waiting if ship_state.take(run_dir)]  # all, then deliver
    resumed = (
        []
        if rehearsal
        else [deliver(paths, to, attachment, run_dir, contract, 0, runner) for run_dir in waiting]
    )
    run_id = datetime.now(UTC).strftime("%Y%m%dT%H%M%S%fZ")
    run_dir = state_dir / "ship" / run_id
    spool = run_dir / "spool"
    spool.mkdir(parents=True)
    # marked before the extractor runs, so a spool from an interrupted extract is still shipped
    ship_state.write(
        run_dir, worker=worker, writer=writer, stage="extracting", uqs=ship_state.this_uqs(),
        remote_spool=f"{to.root}/{REMOTE_SPOOLS}/{attachment}/{run_id}",
    )  # fmt: skip
    try:
        launched, plan = backfill_remote.launch_remote(
            paths, attachment, worker, version, bound_from, bound_to, writer=writer, mode=mode,
            on_conflict=on_conflict, verbose=verbose, trace=trace, spool=spool,
        )  # fmt: skip
    except BaseException:  # refused before it started: nothing to keep
        shutil.rmtree(run_dir, ignore_errors=True)
        raise
    code, result = backfill_run.follow(launched)
    report: dict[str, Any] = {"mode": mode, "job": worker, "writer": writer, "plan": plan,
                              "spool": str(spool), "extract": result,
                              "resumed": [r for r, _ in resumed],
                              "pending": [w.name for w in waiting] * rehearsal}  # fmt: skip
    earlier = [c for _, c in resumed]
    shipped = any(spool.glob("*.msg"))  # none: a dry run, or nothing to fetch
    # rows an earlier run covered that its readers did not show: ask them again, now - unless
    # the spool just resumed has, and they failed
    owed = plan["dataset"] if plan.get("reload_owed") and not rehearsal else None
    # an extract that stopped short of its range (exit 1, #3317) fetched all there was all the same
    done = code == 0 or result.get("outcome") == "incomplete"
    ask = not shipped and done and owed is not None and 3 not in earlier[-1:]
    if shipped or ask:
        ship_state.write(run_dir, stage="spooled")
        try:
            delivered, last = deliver(
                paths, to, attachment, run_dir, contract, code, runner, owed=owed
            )
        finally:
            if ask:  # an empty spool holds nothing to resume
                shutil.rmtree(run_dir, ignore_errors=True)
        report |= delivered
        earlier.append(last)
    else:
        shutil.rmtree(run_dir, ignore_errors=True)
    # each import asks the readers for everything, so what they last answered settles an earlier 3
    settled = [c for c in earlier if c != 3] + earlier[-1:]
    final = next((c for c in [code, *settled] if c), 0)
    if result.get("queryable") and final:
        # the extractor's word is about its throwaway state; the import's is about the HDB
        outcome = "written_not_queryable" if final == 3 else "partial"
        report["extract"] = {**result, "queryable": False, "outcome": outcome}
    return {**report, "shipped": shipped, "asked_readers": ask}, final


def deliver(
    paths: UqsPaths,
    to: ship_writer.Ship,
    attachment: str,
    run_dir: Path,
    contract: str,
    extract_code: int,
    runner: Runner,
    *,
    owed: str | None = None,
) -> tuple[dict[str, Any], int]:
    """Take one spool as far as it has to go - copy, import, cover - from the stage it reached, and
    note each stage as it is done. When it is covered and nothing was refused, delete it here and
    there; a spool holding a refused batch is kept, and its path is in the report. So is one with
    a batch the report does not name (`unreported`): the next run imports it again."""
    info = ship_state.read(run_dir)
    spool, remote_spool = run_dir / "spool", info["remote_spool"]
    state_dir = run_dir.parent.parent
    if info["stage"] in ("extracting", "spooled"):
        copy(to, spool, remote_spool, runner)
        info = ship_state.write(run_dir, stage="copied")
    if info["stage"] == "copied":
        asked = datetime.now(UTC).isoformat()
        imported = run_import(to, contract, attachment, remote_spool, runner)
        info = ship_state.write(run_dir, stage="imported", report=imported, asked=asked)
    imported = info["report"]
    done = cover(
        paths, state_dir, spool, imported, attachment=attachment, worker=info["worker"], owed=owed,
        asked=datetime.fromisoformat(info["asked"]) if "asked" in info else None,
    )  # fmt: skip
    if done.foreign or done.unnamed:  # not this spool's report, or not all of it: import again
        ship_state.write(run_dir, stage="copied")
    if done.foreign:
        raise UqsError(
            f"the import on {to.ssh} reported batch(es) {', '.join(done.foreign[:5])}, which "
            f"{spool} does not hold: nothing was covered or deleted - run the command again"
        )
    if not done.unnamed:
        ship_state.write(run_dir, stage="covered")
    out: dict[str, Any] = {"import": imported, "covered": done.ids, "extract_code": extract_code}
    if done.unnamed:
        out["unreported"] = done.unnamed
    if imported.get("refused") or done.unnamed:
        out |= {"kept": True, "spool": str(spool), "remote_spool": remote_spool}
    else:
        runner(["ssh", *SSH, to.ssh, f"rm -rf {_quote(remote_spool)}"],
               capture_output=True, text=True, errors="replace", check=False)  # fmt: skip
        shutil.rmtree(run_dir, ignore_errors=True)
        out["kept"] = False
    failed = imported.get("refused") or done.unnamed
    return out, 1 if failed else 3 if readers_owe(imported) or done.held else 0
