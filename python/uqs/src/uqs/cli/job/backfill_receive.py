"""The two halves of a backfill whose HDB is on another machine (#1650).

`uqs job receiver start --contract CONTRACT --attachment ATTACHMENT --listen-port P`, on the
stack's machine,
starts the receiver for a receiver contract approved there (`uqs job attachment contract`);
`uqs job backfill JOB --attachment ATTACHMENT --writer HOST:P ...`, on the source's
machine, extracts and sends to it. What each decides is in
uqs.attach.backfill_remote and uqs.attach.backfill_receiver.
"""

from __future__ import annotations

import json
from collections.abc import Callable
from contextlib import AbstractContextManager, nullcontext
from datetime import datetime
from pathlib import Path
from typing import Annotated

import typer

from uqs.attach import (
    backfill_audit,
    backfill_forced,
    backfill_receiver,
    backfill_remote,
    backfill_run,
    backfill_ship,
    config,
    service,
    ship_writer,
)
from uqs.cli.common.concepts import attach_opt
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ChangesState, dry_run_note
from uqs.cli.common.shared import JOB_OPERATIONS_PANEL, _die, _paths, console, job_app
from uqs.cli.fleet.stop_options import KillOpt
from uqs.cli.job import backfill_ssh
from uqs.paths import UqsError, UqsUsageError
from uqs.stack.run_modes import READ_ONLY_MODES


def extract(
    attachment: str,
    worker: str,
    version: str,
    bound_from: datetime,
    bound_to: datetime,
    *,
    writer: str,
    mode: str,
    port: int | None,
    fixture: bool,
    on_conflict: str | None,
    as_json: bool,
    wait: bool,
    verbose: bool,
    trace: bool,
    force: bool = False,
    force_reason: str | None = None,
    forward: Callable[[Path, str, str], AbstractContextManager[int]] = backfill_ssh.forward,
) -> None:
    """`uqs job backfill --attachment ATTACHMENT --writer HOST:PORT`: plan or start the extractor.
    With `force`, HOST:PORT is any q process (a wdb), written to with nothing checked.
    With `writer_ssh` (split off an ssh:// --writer) the runner dials a local ssh forward,
    open for the run, while
    everything recorded still names `writer`."""
    from uqs.cli.job.backfill_attached import _report

    try:  # ssh://[USER@]HOST:PORT: the identity HOST:PORT, and how to reach it
        writer, writer_ssh = backfill_ssh.split(writer, wait=wait, mode=mode)
    except UqsError as exc:
        _die(UqsUsageError(str(exc)))

    if fixture:
        _die(
            UqsUsageError(
                "--fixture is refused with --attachment: a fixture in a native HDB is data"
            )
        )
    if port is not None:
        _die(
            UqsUsageError(
                "--base-port is not taken with --writer: the receiver's address is the stack's"
            )
        )
    if ship_writer.is_ship(writer):
        if force:
            _die(
                UqsUsageError(
                    f"--override {backfill_forced.ANY_WRITER} is refused with --writer "
                    "[USER@]HOST:/PATH: a shipped backfill has no receiver to bypass"
                )
            )
        if mode not in READ_ONLY_MODES:
            _shipped(
                attachment, worker, version, bound_from, bound_to, writer=writer, mode=mode,
                on_conflict=on_conflict, verbose=verbose, trace=trace, as_json=as_json,
            )  # fmt: skip

    if force:
        if on_conflict not in (None, "append"):
            _die(
                UqsError(
                    f"--override any-writer only appends: --on-conflict {on_conflict} would "
                    "need to read what the writer holds, and nothing is read there"
                )
            )
        on_conflict = "append"
    try:
        paths = _paths()
        if mode in READ_ONLY_MODES:
            _, plan = backfill_remote.remote_plan(
                paths, attachment, worker, version, bound_from, bound_to,
                writer=writer, on_conflict=on_conflict, force=force,
            )  # fmt: skip
            text = (
                f"{worker} -> attachment {attachment} "
                f"{'FORCED straight into' if force else 'through the receiver at'} {writer}: "
                f"{len(plan['windows'])} window(s) (nothing was written)"
            )
            _report(plan, as_json, text)
            raise typer.Exit(code=0)
        forwarded = forward(paths.repo_root, writer_ssh, writer) if writer_ssh else nullcontext()
        with forwarded as local:  # the forward spans the wait: closed on every way out
            run_, plan = backfill_remote.launch_remote(
                paths, attachment, worker, version, bound_from, bound_to,
                writer=writer, mode=mode, on_conflict=on_conflict, verbose=verbose,
                trace=trace, force=force, reason=force_reason,
                connect=None if local is None else f"127.0.0.1:{local}",
            )  # fmt: skip
            _report_run(
                run_, plan, attachment, worker, writer, mode, wait or bool(writer_ssh), as_json
            )
    except UqsError as exc:
        _die(exc)


def _shipped(attachment, worker, version, bound_from, bound_to, *, as_json, **how) -> None:
    """`uqs job backfill --writer [USER@]HOST:/PATH`: extract into a spool, ship it, import it
    there, and exit with the outcome (uqs.attach.backfill_ship)."""
    from uqs.cli.job.backfill_attached import _report

    paths = _paths()
    try:
        report, code = backfill_ship.ship(
            paths, attachment, worker, version, bound_from, bound_to,
            guard=lambda: backfill_ssh.refuse_ship(paths.repo_root, how["writer"]), **how,
        )  # fmt: skip
    except UqsError as exc:
        _die(exc)
    got = report.get("import", {})
    text = f"{worker} -> {how['writer']}: " + (
        f"{len(got.get('committed', []))} batch(es) committed, "
        f"{len(got.get('refused', []))} refused, "
        f"{len(got.get('unreloaded', []))} not yet queryable"
        if report["shipped"]
        else "nothing was shipped"
    )
    _report(report, as_json, text)
    raise typer.Exit(code=code)


def _report_run(run_, plan, attachment, worker, writer, mode, wait, as_json) -> None:
    """Report the started run, or wait for its outcome and exit with it."""
    from uqs.cli.job.backfill_attached import (
        _outcome_text,
        _report,
        exit_code,
        logs_command,
        outcome,
    )

    info = {"mode": mode, "job": worker, "writer": writer, "plan": plan, **run_.as_dict()}
    if not wait:
        _report(
            info,
            as_json,
            f"started {worker} (pid {run_.pid}) -> {writer}; log {run_.log}"
            f"\n  follow it with `{logs_command(attachment, worker)} -f`" + _recorded(run_),
        )
        raise typer.Exit(code=0)
    if not as_json:  # with --json, stdout is the one document below (#1685)
        console.print(
            f"[dim]waiting for {worker} (pid {run_.pid}); Ctrl-C stops waiting, not the run[/]"
        )
    runner, result = backfill_run.follow(run_)
    code = exit_code(runner)
    backfill_audit.outcome(
        run_.audit, run_.run_id, outcome=result.get("outcome") or result.get("state", "unknown"),
        exit_code=code, result=result,
    )  # fmt: skip
    _report(
        {**info, "result": result, **outcome(result.get("state") or "unknown", code)},
        as_json,
        _outcome_text(worker, run_, code, result) + _recorded(run_),
    )
    raise typer.Exit(code=code)


def _recorded(run_: backfill_run.Launched) -> str:
    """Where a forced run's override is recorded (#2928); nothing for a checked one."""
    return "" if run_.audit is None else f"\n  override recorded in {run_.audit}"


#: `uqs job receiver start|stop` (#1858): the receiver is a noun with two
#: verbs, as a connector's is, where `job receive --stop` turned the verb into
#: its opposite with a flag.
receiver_app = typer.Typer(
    no_args_is_help=True,
    add_completion=False,
    help="Receivers of another machine's backfill: start, stop.\n\nA backfill's HDB writer "
    "on the stack's machine, for an extractor on another.",
)
job_app.add_typer(receiver_app, name="receiver", rich_help_panel=JOB_OPERATIONS_PANEL)

AttachmentOpt = attach_opt(
    "The saved, verified attachment whose HDB it writes",
    required=True,
)
ContractOpt = Annotated[
    str | None,
    typer.Option(
        "--contract",
        help="The identity of the receiver contract approved for the attachment "
        "(`uqs job attachment contract approve`); a unique prefix will do",
    ),
]
ListenPortOpt = Annotated[
    int | None, typer.Option("--listen-port", help="The port the extractor connects to")
]
_STARTED = '{"attachment", "dataset", "contract", "port", "hdb_dir", "pid", "log", ...}'
ReceiverJson = json_opt(_STARTED)
StoppedJson = json_opt(
    '{"stopped": [{worker, pid, outcome, ...}], "still_running": [...], "dry_run"}'
)


@receiver_app.command("start", cls=ChangesState)
def receiver_start(
    attach: AttachmentOpt,
    contract: ContractOpt = None,
    port: ListenPortOpt = None,
    dry_run: Annotated[
        bool,
        typer.Option(
            "--dry-run",
            "-n",
            help="Admit the destination and show what it would serve; start nothing",
        ),
    ] = False,
    as_json: ReceiverJson = False,
) -> None:
    """Start the receiver for a backfill extracted on another machine.

    Run on the STACK's machine, which needs no code of the job: it serves the
    receiver contract --contract that `uqs job attachment contract approve` bound to the
    attachment here, and takes the row limit and the permitted conflict
    policies from that approval. It admits the attachment's destination against the
    live stack as `uqs job backfill --attachment` does - the pinned HDB, its writers and
    readers, the end-of-day fence - then listens on --listen-port for the extractor
    (`uqs job backfill JOB --attachment ATTACHMENT --writer THIS-HOST:PORT ...` on the
    source's machine). Every batch is checked against the contract - dataset,
    columns and types, window column, row key, partition, conflict policy - and
    committed through the fenced HDB writer; the readers are asked to reload as rows
    finish. It authenticates the attachment's stack user, and stops itself where the
    end-of-day fence begins. `uqs job receiver stop` stops it.
    """
    _start(attach, contract, port, dry_run, as_json)


@receiver_app.command("import", cls=ChangesState)
def receiver_import(
    attach: AttachmentOpt,
    contract: ContractOpt = None,
    spool: Annotated[
        Path | None,
        typer.Option("--spool", help="The spool directory a shipped backfill copied here"),
    ] = None,
) -> None:
    """Import a shipped backfill's spool into the attachment's HDB, once.

    Run on the STACK's machine - `uqs job backfill JOB --attachment ATTACHMENT --writer
    USER@THIS-HOST:/PATH` runs it for you over ssh. It admits the destination as `receiver
    start` does, then replays every spooled request through the receiver's own admission,
    journal and fenced HDB writer, and asks the readers to reload. A batch already in the
    journal is a duplicate, not a second append, so importing again is safe. Prints one JSON
    line: committed, duplicate, unreloaded (committed, readers not reloaded) and refused (each
    batch_id with its reason). Exits 1 when any batch was refused, 3 when readers have not
    reloaded."""
    if contract is None or spool is None:
        _die(UqsUsageError("--contract and --spool are required to import a spool"))
    try:
        att = config.load(attach)
        report = backfill_receiver.import_spool(
            _paths(), attach, contract, spool, ipc=service.ipc_for(att)
        )
    except UqsError as exc:
        _die(exc)
    print(json.dumps(report, sort_keys=True))
    raise typer.Exit(code=1 if report.get("refused") else 3 if report.get("unreloaded") else 0)


_AttachOpt = attach_opt(
    "The attachment whose receivers on this machine stop",
    required=True,
)


@receiver_app.command("stop", cls=ChangesState)
def receiver_stop(
    attach: _AttachOpt,
    kill: KillOpt = False,
    dry_run: Annotated[
        bool,
        typer.Option("--dry-run", "-n", help="Name the receivers that would stop; stop nothing"),
    ] = False,
    as_json: StoppedJson = False,
) -> None:
    """Stop this machine's receivers for an attachment, so a detach can go ahead.

    An extractor then fails its next window without covering it. One still
    running after SIGTERM and its grace keeps its ownership, is named, and the
    exit is 1 - unless `--kill` SIGKILLs it."""
    runs = backfill_receiver.stop_receivers(attach, dry_run=dry_run, kill=kill)
    if not runs:
        try:  # none running is an empty result - but a name that is no attachment is refused
            config.load(attach)
        except UqsError as exc:
            _die(exc)
    stopped = [r for r in runs if dry_run or r["outcome"] != "still running"]
    running = [r for r in runs if r not in stopped]
    if as_json:
        emit({"stopped": stopped, "still_running": running, "dry_run": dry_run})
    else:
        names = ", ".join(_receiver(r) for r in stopped) or "none was running"
        console.print(f"{'would stop' if dry_run else 'stopped'}: {names}", markup=False)
        if running:
            who = ", ".join(_receiver(r) for r in running)
            console.print(
                f"still running: {who} - kept as owner; `--kill` SIGKILLs it", markup=False
            )
        if dry_run:
            console.print(dry_run_note())
    raise typer.Exit(code=1 if running else 0)


def _receiver(run: dict) -> str:
    killed = ", killed" if run.get("outcome") == "killed" else ""
    return f"{run['worker']} (pid {run['pid']}{killed})"


def _start(attach: str, contract: str | None, port: int | None, dry_run: bool, as_json: bool):
    """Admit the destination and start the receiver - `job receiver start`."""
    if port is None:
        _die(
            UqsUsageError(
                "--listen-port is required to start a receiver: the port the extractor connects to"
            )
        )
    if contract is None:
        _die(
            UqsUsageError(
                "--contract is required to start a receiver: the identity of a contract "
                "approved for the attachment "
                f"(`uqs job attachment contract list --attachment {attach}`)"
            )
        )
    try:
        att = config.load(attach)
        out = backfill_receiver.receive(
            _paths(), attach, contract, port=port, ipc=service.ipc_for(att), dry_run=dry_run
        )
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit(out)
    elif dry_run:
        console.print(
            f"would receive {out['dataset']} (contract {out['contract']}) for attachment "
            f"{out['attachment']} on port {out['port']} into {out['hdb_dir']}: dates to "
            f"{out['last_writable_date']}, until {out['stops_at']}",
            markup=False,
        )
        console.print(dry_run_note())
    else:
        console.print(
            f"receiving {out['dataset']} (contract {out['contract']}) for attachment "
            f"{out['attachment']} on port {out['port']} "
            f"(pid {out['pid']}) into {out['hdb_dir']}: dates to {out['last_writable_date']}, "
            f"until {out['stops_at']}; log {out['log']}\n  follow it with "
            f"`uqs logs --attachment {out['attachment']} --worker {out['dataset']}.receiver -f`",
            markup=False,
        )
    raise typer.Exit(code=0)
