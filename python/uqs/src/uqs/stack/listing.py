"""Generic listing - processes, fields, overrides, env.

One registry (LISTABLE_KINDS) rather than a function per kind, so a new
listable thing is one entry and both front ends get it at once."""

from __future__ import annotations

import time
from typing import Any

from uqs.cells import Shown
from uqs.interpreter import InterpreterStatus, interpreter_status
from uqs.logger import get_logger
from uqs.model import profiles
from uqs.model.declaration_files import declaration_paths
from uqs.model.declarations import declaration_calls, declared_outputs, symbols
from uqs.model.dependencies import dependency_rows, inputs_by_process, outputs_by_process
from uqs.model.jobs import job_rows
from uqs.model.registry import PIPELINES
from uqs.paths import WORKER_DIR, UqsError, UqsPaths
from uqs.stack import attach_inventory, backfill_status, runtime_report
from uqs.stack.env import build_env, with_interpreter
from uqs.stack.heartbeat_failure import heartbeat_failure
from uqs.stack.placeholders import resolve_process_config
from uqs.stack.procs import _read_overrides, effective_process_rows
from uqs.stack.runtime import query
from uqs.stack.site_fields import process_csv_fields

log = get_logger()


#: What `list processes` shows for a process that picks its input when it
#: starts (`tap1`, via `-tables`) - an empty cell would claim it reads nothing.
RUNTIME_INPUTS = "(chosen at start)"
#: ... and what its row holds: no inputs yet - `null` in `--json` (#1882).
CHOSEN_AT_START = Shown(None, RUNTIME_INPUTS)


def _worker_datasets(paths: UqsPaths) -> dict[str, str]:
    """{procname: the dataset it fills} for every bounded worker.

    A worker writes through its IO manager, not the tickerplant, so it has no
    publish edge and `outputs_by_process` has nothing for it - yet the dataset
    is exactly what it produces. Read from the `.qetl.job.bounded.define` literal, the name
    `uqs job new --outputs` gives it and its coverage is recorded under.
    """
    out: dict[str, str] = {}
    for path in declaration_paths(paths.repo_root / WORKER_DIR):
        for fn, name, fields in declaration_calls(path.read_text()):
            if fn != "qetl.job.bounded.define" or not (dataset := declared_outputs(fields, name)):
                continue
            procname = symbols(fields["procname"])[0] if "procname" in fields else f"{name}1"
            out[procname] = dataset[0]
    return out


def _list_processes(paths: UqsPaths, base_port: int | None) -> list[dict[str, Any]]:
    """Every process.csv row, resolved, with the tables it reads and writes.

    Inputs and outputs come from the same declarations `uqs status`'s graph
    columns and the generated `database.q` do, so the three cannot disagree.
    Static: this is what each process is declared to read and write, not
    whether anything is feeding it. A vendored TorQ process declares no edges
    and gets empty cells; a bounded worker's output is the dataset it fills.
    """
    env = build_env(paths, base_port=base_port)
    inputs = inputs_by_process()
    outputs = {**outputs_by_process(), **{p: (d,) for p, d in _worker_datasets(paths).items()}}
    dynamic = {p.procname for p in PIPELINES if p.subscribes_dynamic}
    items = []
    for row in effective_process_rows(paths):
        eff = resolve_process_config(row, env)
        items.append(
            {
                "procname": eff["procname"],
                "proctype": eff["proctype"],
                "port": int(eff["port"]) if str(eff["port"]).isdigit() else eff["port"],
                "startwithall": str(eff["startwithall"]).strip() == "1",
                "inputs": CHOSEN_AT_START
                if eff["procname"] in dynamic
                else list(inputs.get(eff["procname"], ())),
                "outputs": list(outputs.get(eff["procname"], ())),
            }
        )
    return items


def _list_fields(paths: UqsPaths, base_port: int) -> list[dict[str, str]]:
    return [{"field": f} for f in process_csv_fields()]


def _list_overrides(paths: UqsPaths, base_port: int) -> list[dict[str, str]]:
    return [
        {"procname": procname, "field": field, "value": value}
        for procname, fields in _read_overrides(paths).items()
        for field, value in fields.items()
    ]


def _list_env(paths: UqsPaths, base_port: int) -> list[dict[str, str]]:
    env = build_env(paths, base_port=base_port)
    rows = [{"name": name, "value": value} for name, value in env.items()]
    # Which q that QCMD is, beside it (#518): what the binary says when asked
    # (#1753). A problem is reported, never refused - this command only reads.
    status = interpreter_status(with_interpreter(paths))
    rows.append({"name": "q_impl (binary)", "value": _binary_impl(status)})
    if status.problem:
        log.warning("interpreter: {}", status.problem)
    return rows


def _binary_impl(status: InterpreterStatus) -> str:
    """What the binary is, or why that cannot be said."""
    if status.binary is None:
        return "not runnable"
    return status.actual or "unknown"


def interpreter_line(status: InterpreterStatus | None = None) -> str:
    """One line for the top of `uqs status`: which q runs the fleet, and the
    connection budget that follows from it.

    The budget is what decides whether a 20-process fleet is fine (PeachQ, no
    cap) or wedged past the licence (KDB-X), which nothing else on the screen
    says (#518).
    """
    status = status or interpreter_status()
    if status.binary is None:
        return f"interpreter: not runnable ({status.problem or 'no q found'})"
    impl = status.actual or "unknown"
    try:
        limit = profiles.licence_limit()
        budget = "no connection cap" if limit is None else f"{limit} connections"
    except UqsError as exc:
        budget = f"connection budget unreadable: {exc}"
    return f"interpreter: {impl} ({status.binary}) - {budget}"


def _list_dependencies(paths: UqsPaths, base_port: int) -> list[dict[str, str]]:
    """Who needs what, and who publishes it.

    Static: it reads the registry, not the fleet, so it answers "what would
    this process need" rather than "is it being fed". `uqs start` and
    `uqs status` answer the second, because only they know what is
    running.
    """
    return dependency_rows()


def _list_profiles(paths: UqsPaths, base_port: int) -> list[dict[str, Any]]:
    """Each named start set, what it resolves to, and whether it fits.

    `slots` is the column that matters - the connection slots the profile's
    plant holds, against the licence's `allowance` (none: no cap): two
    profiles can each fit and not fit together, and this is where an operator
    sees that before starting one.
    """
    rows = []
    slots = profiles.allowance()
    for name in paths.runtime_declaration.profiles:
        resolved = profiles.resolve([name])
        held = profiles.plant_slots(resolved)
        rows.append(
            {
                "profile": name,
                "leaves": list(profiles.PROFILES[name]),
                "processes": len(resolved),
                "slots": held,
                "allowance": Shown(None, "no cap") if slots is None else slots,
                "fits": slots is None or held <= slots,
            }
        )
    return rows


def _list_attachments(paths: UqsPaths, base_port: int) -> list[dict[str, str]]:
    """Every attachment: its lifecycle state and, separately, whether its publisher runs."""
    return attach_inventory.inventory(repo=paths.repo_root)


def _list_jobs(paths: UqsPaths, base_port: int) -> list[dict[str, str]]:
    """Every streaming job, normalizer and bounded worker, from its declaration."""
    return job_rows(paths.repo_root)


LISTABLE_KINDS: dict[str, Any] = {
    "attachments": _list_attachments,
    "backfills": backfill_status.rows,
    "jobs": _list_jobs,
    "processes": _list_processes,
    "profiles": _list_profiles,
    "runtimes": runtime_report.list_runtimes,
    "fields": _list_fields,
    "overrides": _list_overrides,
    "env": _list_env,
    "dependencies": _list_dependencies,
}


def list_items(paths: UqsPaths, kind: str, base_port: int | None = None) -> list[dict[str, str]]:
    """List every item of *kind* - 'processes' (procname/proctype/port/
    startwithall, resolved+overridden), 'fields' (process.csv's valid
    column names, for config set), 'overrides' (every process_overrides.csv
    entry currently set), 'env' (build_env()'s resolved KDBBASEPORT/
    KDBHDB/... values), 'dependencies' (each process's input tables and
    who publishes them), or 'jobs' (every declared ETL job, and whether it is
    still a scaffold). See LISTABLE_KINDS for the full, extensible set.
    """
    if kind not in LISTABLE_KINDS:
        raise UqsError(f"unknown list kind {kind!r} - {sorted(LISTABLE_KINDS)}")
    return LISTABLE_KINDS[kind](paths, base_port)


# ---------------------------------------------------------------------------
# summary parsing - TorQ's own `summary` output, with the ports it leaves out
# ---------------------------------------------------------------------------

#: The columns `uqs status` shows, in order.
SUMMARY_COLUMNS = ("Time", "Process", "Status", "PID", "Port", "Heartbeat")

#: Columns derived from the process GRAPH rather than from the process listing.
#:
#: They are not in SUMMARY_COLUMNS because that tuple is load-bearing for
#: parsing - `summary_rows` zips it against the pipe-separated cells torq.sh
#: prints, so a name added there would silently shift every column right.
#: These are attached to a row after it is parsed, which is the only reason
#: they are a separate tuple; both are shown by default.
SUMMARY_GRAPH_COLUMNS = ("Depends on", "Inputs", "Outputs")

#: Whether each up process completed the kdb+ handshake within the probe
#: timeout - see stack/probe.py. Attached after parsing, like the graph
#: columns, and for the same reason.
SUMMARY_PROBE_COLUMNS = ("Responds",)

#: Whether each streaming job's batches are failing - a third question beside
#: Status (a process exists) and Heartbeat (it answers its monitor): a job
#: whose every batch throws passes both. See stack/stream_health.py.
SUMMARY_BATCH_COLUMNS = ("Batches",)

SUMMARY_ALL_COLUMNS = (
    SUMMARY_COLUMNS + SUMMARY_PROBE_COLUMNS + SUMMARY_BATCH_COLUMNS + SUMMARY_GRAPH_COLUMNS
)

#: The process that aggregates heartbeats. TorQ's `monitor.q` is the only
#: process type that calls `.hb.storeheartbeat`, so `.hb.hb` is populated there
#: and nowhere else.
MONITOR_PROCNAME = "monitor1"

#: The heartbeat table itself, unkeyed for transport.
#:
#: `.hb.hb`, not monitor.q's `hbdata[]` accessor: that function is defined at
#: ROOT with no namespace, so it is one `\d` away from moving or colliding,
#: whereas `.hb.hb` is where `storeheartbeat` writes and is namespaced.
HEARTBEAT_QUERY = "0!.hb.hb"


def configured_ports(paths: UqsPaths, base_port: int | None = None) -> dict[str, str]:
    """procname -> the port that process is configured to listen on.

    The same resolution `_list_processes` does, keyed for lookup. Every
    process has one: `process.csv` carries `{KDBBASEPORT}+N` and
    `resolve_process_config` evaluates it, so a port is known whether or not
    anything is running.
    """
    return {row["procname"]: str(row["port"]) for row in _list_processes(paths, base_port)}


def heartbeat_states(
    paths: UqsPaths,
    base_port: int | None = None,
    timeout: int = 0,
    failure: list[str] | None = None,
) -> dict[str, str] | None:
    """procname -> heartbeat state, or None when monitor1 cannot be reached.

    **None and an empty dict mean different things, and conflating them is the
    trap this function exists to avoid.** None says "nobody is collecting
    heartbeats" - monitor1 is down. It starts with the stack (see
    VENDORED_STARTWITHALL_OVERLAY), so None means it died or was stopped
    rather than that it was never asked for. An empty dict would say
    "the collector is up and has
    heard from nobody", which is a fleet-wide outage. Rendering both as a
    blank column would turn a monitoring gap into an all-clear, or an
    all-clear into a panic.

    TorQ's `.hb.hb` carries `warning` and `error` booleans, set by
    `checkheartbeat` when a process has not heartbeated within
    `warningtolerance`/`errortolerance` times the publish interval. That is
    the signal a PID cannot give: a hung process still has a PID.

    `failure`, when given, gets why the query failed (heartbeat_failure).
    """
    started = time.monotonic()
    try:
        rows = query(HEARTBEAT_QUERY, _monitor_port(paths, base_port), timeout=timeout)
    except Exception as exc:  # noqa: BLE001
        # Deliberately broad: kola raises its own connection errors, and a
        # summary that dies because the optional monitor is down would be a
        # worse regression than the gap this closes. A timeout lands here too
        # and is the same answer - the column is a monitoring gap either way.
        if failure is not None:
            failure.append(heartbeat_failure(exc, time.monotonic() - started, timeout))
        return None
    return _heartbeat_by_procname(rows)


def _monitor_port(paths: UqsPaths, base_port: int | None) -> int:
    """monitor1's resolved port, from the registry rather than an assumption."""
    for row in _list_processes(paths, base_port):
        if row["procname"] == MONITOR_PROCNAME:
            return int(row["port"])
    raise UqsError(f"{MONITOR_PROCNAME} is not a declared process")


def _heartbeat_by_procname(rows: Any) -> dict[str, str]:
    """Flatten monitor1's heartbeat table to procname -> ok/warning/error."""
    records = rows.to_dicts() if hasattr(rows, "to_dicts") else (rows or [])
    out: dict[str, str] = {}
    for row in records:
        name = str(row.get("procname", ""))
        if not name:
            continue
        # error wins over warning: a process past the error tolerance is also
        # past the warning one, and reporting the lesser would understate it.
        if row.get("error"):
            out[name] = "error"
        elif row.get("warning"):
            out[name] = "warning"
        else:
            out[name] = "ok"
    return out


def summary_rows(
    stdout: str,
    ports: dict[str, str],
    heartbeats: dict[str, str] | None = None,
) -> list[dict[str, str]]:
    """Parse the status table (stack/alive.py, in `torq.sh summary`'s format)
    into rows, filling in the ports it omits.

    TorQ prints pid and port only for a process that is UP - a `down` row
    stops after its status field. So the port column was blank for exactly
    the processes whose port a reader is most likely to be looking up, since
    "what port will this be on when I start it" is a question you ask about
    something that is not currently running.

    The port is not unknown in that case, merely unreported: `process.csv`
    declares it as `{KDBBASEPORT}+N`. This fills it from there.

    A filled port is a DIFFERENT CLAIM from a reported one - "configured to
    listen here" rather than "listening here" - so each row records which it
    is in `PortSource`, and the caller renders them differently. Collapsing
    the two would mean a reader could not tell a running process from a
    planned one by looking at the port, which is worse than a blank.

    A reported port is never overwritten. If TorQ says a process is on a port
    that configuration disagrees with - someone restarted the stack with a
    different base port - the running truth wins, and the disagreement stays
    visible rather than being tidied away.
    """
    rows: list[dict[str, str]] = []
    for line in stdout.splitlines():
        cells = [c.strip() for c in line.split("|")]
        # "up" rows have all 5 fields; "down" rows omit pid/port entirely
        # rather than leaving them empty - pad instead of requiring an exact
        # width, or every down row vanishes.
        if len(cells) < 3 or cells[0] in ("", "TIME"):
            continue
        cells += [""] * (len(SUMMARY_COLUMNS) - len(cells))
        row = dict(zip(SUMMARY_COLUMNS, cells[: len(SUMMARY_COLUMNS)], strict=True))
        # Heartbeat state, which is a DIFFERENT question from Status.
        #
        # `up` comes from a PID lookup (torq.sh's `findproc` match). A
        # process that has hung still has a PID, so `up` means "a process
        # exists", not "it is working". The heartbeat is what distinguishes
        # them: TorQ's checkheartbeat flags a process that has not published
        # within its tolerance, whatever its PID is doing.
        #
        # Three states, deliberately distinct:
        #   ok/warning/error   monitor1 has heard from this process, or has
        #                      not heard recently enough
        #   "not collected"    monitor1 is down or was never started, so
        #                      NOTHING is known about any process
        #   "-"               monitor1 is up but has no row for this one
        if heartbeats is None:
            row["Heartbeat"] = "not collected"
        else:
            row["Heartbeat"] = heartbeats.get(row["Process"], "-")

        if row["Port"]:
            row["PortSource"] = "reported"
        elif row["Process"] in ports:
            row["Port"] = ports[row["Process"]]
            row["PortSource"] = "configured"
        else:
            # A process TorQ knows about that process.csv does not. Leave the
            # blank rather than inventing a port: this is the one case where
            # the answer genuinely is not known.
            row["PortSource"] = "unknown"
        rows.append(row)
    return rows
