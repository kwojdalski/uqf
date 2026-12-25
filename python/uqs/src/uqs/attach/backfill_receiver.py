"""The receiving half of a remote backfill (#1650): `uqs job receiver start|stop`.

On the STACK's machine, the receiver takes a contract approved there
(uqs.attach.receiver_contract), admits its destination exactly as an attached backfill does,
and starts scripts/jobs/attached_receiver.q, which commits each batch the extractor sends
through the fenced HDB writer. The extracting half, and the design of the two, is
uqs.attach.backfill_remote.
"""

from __future__ import annotations

import json
import os
import time
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, NamedTuple

from uqs.attach import (
    backfill_child,
    backfill_owner,
    config,
    journal_owner,
    receiver_contract,
    run_log_retention,
)
from uqs.attach.backfill import Destination, require_verified
from uqs.attach.backfill_admission import admit
from uqs.attach.backfill_coordination import assess
from uqs.attach.backfill_run import EXIT_STOPPED, LOG_STAMP, LOGS, REACH_PASSWORD_ENV, q_date
from uqs.attach.backfill_stop import run_alive
from uqs.attach.remote import Ipc
from uqs.interpreter import q_interpreter
from uqs.liveness import on_this_host
from uqs.paths import UqsError, UqsPaths
from uqs.process_stop import DEFAULT_GRACE_SECONDS, stop_pids
from uqs.stack import runs
from uqs.stack.backfill_status import journal_owners

RECEIVER = Path("scripts") / "jobs" / "attached_receiver.q"
#: The receiver's access file, in the destination's state directory.
ACCESS = "receiver.access"
#: The one line an import prints (scripts/jobs/attached_receiver.q), then its JSON.
IMPORT_LINE = "IMPORT "


def _access_file(dest: Destination, user: str, password: str) -> Path:
    """q's -U file for the one writer, readable by this account alone."""
    path = dest.state_dir / ACCESS
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        fh.write(f"{user}:{password}\n")
    os.chmod(path, 0o600)
    return path


class _Admitted(NamedTuple):
    """What a receiver - serving or importing - starts from: the contract and its approval, the
    destination admitted against the live stack, and the flags attached_receiver.q takes."""

    att: Any
    contract: Any
    binding: dict[str, Any]
    dest: Destination
    co: dict[str, Any]
    readers: str
    users: list[str]
    flags: list[str]
    q: Path


def _admitted(
    paths: UqsPaths, attachment: str, contract_id: str, ipc: Ipc, attach_root: Path | None
) -> _Admitted:
    """Admit the destination of the contract `contract_id` approved for `attachment` against the
    live stack, and build the flags both modes of scripts/jobs/attached_receiver.q share."""
    q = q_interpreter(os.environ)
    if q is None:
        raise UqsError(
            "no q interpreter - set $QCMD, or put q on PATH; the receiver is a q process"
        )
    contract, binding, dest, record = receiver_contract.approved(
        paths, attachment, contract_id, attach_root
    )
    att = config.load(attachment, attach_root)
    users = [str(u) for u in binding.get("users", [])]
    if att.stack.user not in users:
        raise UqsError(
            f"contract {contract.identity} was approved for writer(s) "
            f"{', '.join(users) or 'none'}, "
            f"but attachment {attachment} connects as {att.stack.user}: approve it again"
        )
    admission = admit(att, dest, ipc, attach_root)
    assert admission.observation is not None
    # never waived: `uqs job receiver start` takes no override, so the receiver always has its
    # end-of-day deadline (an extractor's --skip-eod-fence is refused before it gets here)
    co = assess(att, dest, admission.observation, admission.writers, ipc, []).as_dict()
    readers = ",".join(f"{r.procname}@{r.host}:{r.port}" for r in admission.reload_targets)
    gateways = ",".join(f"{g.procname}@{g.host}:{g.port}" for g in admission.gateways)
    flags = [
        "-contract", str(record), "-attachment", dest.attachment, "-destid", dest.identity,
        "-hdb", str(dest.hdb_dir),
        "-max_date", q_date(datetime.fromisoformat(co["last_writable_date"]).date()),
        "-deadline", runs.to_q_timestamp(datetime.fromisoformat(co["writes_stop_at"])),
        "-readers", readers or "_none_", "-gateways", gateways or "_none_",
        "-user", att.stack.user,
        *(["-calendar", co["calendar"]] if co.get("calendar") else []),
        "-journal", str(dest.state_dir / journal_owner.JOURNAL), "-writers", ",".join(users),
        "-max_rows", str(int(binding.get("max_rows", receiver_contract.DEFAULT_MAX_ROWS))),
    ]  # fmt: skip
    return _Admitted(att, contract, binding, dest, co, readers, users, flags, q)


def _until(co: dict[str, Any]) -> datetime:
    """When a receiver or an import admitted under `co` ends at the latest: at its -deadline."""
    return datetime.fromisoformat(co["writes_stop_at"])


def receive(
    paths: UqsPaths,
    attachment: str,
    contract_id: str,
    *,
    port: int,
    ipc: Ipc,
    attach_root: Path | None = None,
    dry_run: bool = False,
) -> dict[str, Any]:
    """Start the receiver for the contract `contract_id` approved for `attachment`,
    after admitting its destination against the live stack; what it serves, until
    when, and where it logs. Reads no worker: the contract and its binding are all
    it knows of the batches. With `dry_run`, every check runs and nothing starts:
    the pid and the log are None."""
    if not 0 < port < 65536:
        raise UqsError(f"--listen-port {port} is not a port")
    a = _admitted(paths, attachment, contract_id, ipc, attach_root)
    att, contract, binding, dest, co = a.att, a.contract, a.binding, a.dest, a.co
    receiver = f"{contract.dataset}.receiver"
    with config.locked(attachment, attach_root):
        require_verified(attachment, attach_root)
        backfill_owner.refuse_while_active(attachment, attach_root, then="start the receiver again")
        journal_owner.refuse_while_held(dest.state_dir, then="start the receiver again")
        if dry_run:
            return _served(None, port, dest, contract, binding, co, a.readers, None)
        access = _access_file(dest, att.stack.user, att.stack.password())
        flags = ["-p", str(port), "-U", str(access), *a.flags]
        logs = dest.state_dir / LOGS
        logs.mkdir(parents=True, exist_ok=True)
        run_log_retention.prune(logs, receiver)  # GROWTH3-5
        log = logs / f"{receiver}-{datetime.now(UTC).strftime(LOG_STAMP)}.log"
        env = {**os.environ, REACH_PASSWORD_ENV: att.stack.password()}
        try:
            with log.open("wb") as out:
                # it listens and commits only once an owner record names it (#3343)
                proc = backfill_child.start(
                    [str(a.q), str(paths.repo_root / RECEIVER), *flags],
                    cwd=paths.repo_root, env=env, out=out,
                    claim=lambda pid: backfill_owner.claim(
                        attachment, receiver, pid, dest.identity, attach_root,
                        journal=(dest.state_dir, _until(co)),
                    ),
                )  # fmt: skip
        except OSError as exc:
            raise UqsError(f"could not start the receiver: {exc}. See {log}") from None
    return _served(proc.pid, port, dest, contract, binding, co, a.readers, str(log))


def import_spool(
    paths: UqsPaths,
    attachment: str,
    contract_id: str,
    spool: Path,
    *,
    ipc: Ipc,
    attach_root: Path | None = None,
    dry_run: bool = False,
) -> dict[str, Any]:
    """Replay a shipped spool (#3548) through the receiver's own admission, journal and fenced HDB
    writer, once, and say what became of each batch: committed, duplicate, unreloaded, refused.
    The destination is admitted as `receive` admits it; the import holds the attachment as a
    receiver does, so it cannot overlap one or a backfill. A batch already in the journal is a
    duplicate, never a second append: importing the same spool again is safe. With `dry_run`
    nothing is replayed: the report lists the spool's batches and those the journal holds.

    A Ctrl-C never reaches q: it is asked to stop between two batches, and the attachment stays
    held until it has gone (backfill_child) - an import begun beside it would read a journal
    without its later batches, and append those a second time."""
    if not spool.is_dir():
        raise UqsError(f"--spool {spool} is not a directory")
    a = _admitted(paths, attachment, contract_id, ipc, attach_root)
    name = f"{a.contract.dataset}.receiver"
    logs = a.dest.state_dir / LOGS
    logs.mkdir(parents=True, exist_ok=True)
    run_log_retention.prune(logs, f"{name}-import")  # V5: its own logs, not the receiver's
    log = logs / f"{name}-import-{datetime.now(UTC).strftime(LOG_STAMP)}.log"
    stop = log.with_suffix(".stop")
    env = {**os.environ, REACH_PASSWORD_ENV: a.att.stack.password()}
    with config.locked(attachment, attach_root):
        require_verified(attachment, attach_root)
        backfill_owner.refuse_while_active(attachment, attach_root, then="import again")
        journal_owner.refuse_while_held(a.dest.state_dir, then="import again")
        try:
            with log.open("wb") as out:
                proc = backfill_child.start(
                    [str(a.q), str(paths.repo_root / RECEIVER), *a.flags, "-spool", str(spool),
                     "-stop_file", str(stop), *(["-dry_run"] if dry_run else [])],
                    cwd=paths.repo_root, env=env, out=out,
                    claim=lambda pid: backfill_owner.claim(
                        attachment, name, pid, a.dest.identity, attach_root, stop_file=stop,
                        journal=(a.dest.state_dir, _until(a.co)),
                    ),
                )  # fmt: skip
        except OSError as exc:
            raise UqsError(f"could not start the import: {exc}. See {log}") from None
    code = backfill_child.finish(
        proc, attachment, name, attach_root=attach_root, stop=stop, journal_of=a.dest.state_dir
    )
    if code == EXIT_STOPPED:
        raise UqsError(
            f"the import was stopped before the spool's end; import {spool} again for the rest "
            f"(what it committed is not written twice). See {log}"
        )
    lines = [ln for ln in log.read_text(errors="replace").split("\n") if ln.startswith(IMPORT_LINE)]
    if not lines:
        raise UqsError(f"the import reported nothing (exit {code}); see {log}")
    return {
        **json.loads(lines[-1][len(IMPORT_LINE) :]),
        "calendar": a.co.get("calendar") or "",
        "log": str(log),
    }


def _served(pid, port, dest, contract, binding, co, readers, log) -> dict[str, Any]:
    """What a receiver serves - or, with no pid, would serve."""
    return {
        "pid": pid,
        "port": port,
        "attachment": dest.attachment,
        "contract": contract.identity,
        "dataset": dest.dataset,
        "hdb_dir": str(dest.hdb_dir),
        "conflict_policies": binding.get("conflict_policies", contract.conflict_policies),
        "last_writable_date": co["last_writable_date"],
        "stops_at": co["writes_stop_at"],
        "readers": readers.split(",") if readers else [],
        "log": log,
    }


def stop_receivers(
    attachment: str,
    attach_root: Path | None = None,
    *,
    dry_run: bool = False,
    kill: bool = False,
    grace: float = DEFAULT_GRACE_SECONDS,
    paths: UqsPaths | None = None,
) -> list[dict[str, Any]]:
    """Stop this machine's receivers for `attachment` (`uqs job receiver stop`), so a
    detach here - which refuses while one runs - can go ahead. An extractor elsewhere
    then fails its next window without covering it, and nothing it sent half-way is
    written (a staged batch is committed only whole).

    An import is first asked to stop after the batch in hand, and given the grace for it: a
    signal lands inside the batch, which is then refused or left in doubt.
    Each gets the one stop policy (uqs/process_stop.py): SIGTERM, a grace to exit,
    SIGKILL only with `kill`. Its ownership is released only once it is gone - one
    still running keeps its record, so a detach still refuses (#2689). Returns each
    receiver's record with its `outcome`: stopped, killed or still running. A record is
    released only while it still names the stopped pid, under the attachment lock (#2984).
    `paths`: also the one started from another attach root, by its record beside the batch
    journal in that runtime's status directory."""
    known = backfill_owner.active(attachment, attach_root)
    shared = journal_owners(paths, attachment) if paths is not None else []
    known += [r for r in shared if r.get("pid") not in [k.get("pid") for k in known]]
    runs = [
        run
        for run in known
        if str(run.get("worker", "")).endswith(".receiver")
        and on_this_host(str(run.get("host", "")), run.get("pid_space"))
    ]
    if dry_run:  # the ones that would stop: nothing signalled, nothing released
        return runs
    # alive while the pid is still the receiver its record names: a pid given to another
    # process once the receiver exited is the receiver gone, never one to signal (#3343)
    alive = {backfill_owner.run_pid(run): run_alive(run) for run in runs}
    asked = {backfill_owner.run_pid(r): Path(r["stop_file"]) for r in runs if r.get("stop_file")}
    for stop in asked.values():
        stop.touch()
    deadline = time.monotonic() + grace
    while any(alive[pid](pid) for pid in asked) and time.monotonic() < deadline:
        time.sleep(0.05)
    done = stop_pids(list(alive), kill=kill, grace=grace, running=lambda pid: alive[pid](pid))
    gone = []
    for run, result in zip(runs, done, strict=True):
        run["outcome"] = result.verdict
        if result.gone:
            gone.append(run)
    if gone:
        # under the lock `receive` claims under, and only a record still naming the pid that
        # was stopped: while this waited, a `receiver start` may have seen the stopped run as
        # dead and claimed its name for a new receiver, whose record must stay (#2984)
        with config.locked(attachment, attach_root):
            for run in gone:
                backfill_owner.release(
                    attachment, str(run["worker"]), attach_root, pid=int(run["pid"])
                )
        for run in gone:
            for held in shared:
                if held.get("pid") == run["pid"]:
                    journal_owner.release(Path(held["file"]).parent, int(run["pid"]))
    return runs
