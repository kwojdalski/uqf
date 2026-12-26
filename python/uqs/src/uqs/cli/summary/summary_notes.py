"""The sentences `uqs status` prints under its table, each saying what happened.

The table shows a PID check, a heartbeat and a probe; what is left to say is WHY a
cell is blank or a process is flagged, and each reason is a different fact: a
monitor1 that is not started on this runtime is not one that died, a probe the
budget never ran is not one that timed out, a process monitor1 is not configured to
watch is not one the licence dropped. A sentence that names one cause for all of them
sends the reader to fix a process with nothing wrong (#3509: X02, Y01, Y03, Y05, O02,
I04). Every command a sentence advises goes through `remedy.command`, so it carries
the `--runtime` and `--base-port` the status ran under.
"""

from __future__ import annotations

from collections.abc import Sequence

from rich.markup import escape

from uqs import remedy
from uqs.logger import get_logger
from uqs.model import profiles
from uqs.paths import UqsError, UqsPaths
from uqs.stack import deployment, left_over, monitor_gaps, plant_consumers
from uqs.stack import procs as stack_procs

log = get_logger()

#: What each probe outcome that is not `ok` says (stack/probe.py), in the order printed.
_SILENT = {
    "timeout": "did not answer within {timeout:g}s",
    "rejected": "refused the status login (rejected)",
    "reset": "reset the connection (a process past its licence connection cap does)",
    "refused": "refused the connection on the port reported for them",
    "error": "could not be probed (a socket error)",
    "unprobed": "were not probed: the --timeout budget was spent before the probe ran",
}


def silent_notes(
    rows: Sequence[dict[str, str]], silent: Sequence[str], probe_timeout: float
) -> list[str]:
    """One line per probe outcome among the up processes that did not answer, by what
    happened: only a timeout is "did not answer within Ns"."""
    cell = {row["Process"]: row.get("Responds", "") for row in rows}
    by_outcome: dict[str, list[str]] = {}
    for name in silent:
        outcome = cell.get(name, "")
        by_outcome.setdefault(outcome if outcome in _SILENT else "timeout", []).append(name)
    return [
        f"[bold red]{len(names)} up process(es) "
        f"{_SILENT[outcome].format(timeout=probe_timeout)}:[/] {', '.join(names)}"
        for outcome in _SILENT
        if (names := by_outcome.get(outcome))
    ]


def stranded_notes(
    paths: UqsPaths, rows: Sequence[dict[str, str]], port: int | None = None
) -> list[str]:
    """One line per tickerplant that was restarted after its subscribers subscribed
    (#3516): they are `up` with heartbeat `ok` and receive nothing, so no cell of the
    table shows it. Advisory: a process list it cannot read names none."""
    try:
        plants = plant_consumers.plants_of(stack_procs.effective_process_rows(paths))
        found = plant_consumers.stranded(rows, plants)
    except Exception:  # noqa: BLE001 - advisory: unreadable, say nothing
        return []
    return [
        f"[yellow]{plant} was restarted after {' '.join(names)} subscribed to it: they are "
        "up, but what it published until they subscribed again (within 5 minutes) is missing "
        "from the RDB and, at end of day, from the HDB.[/] Restart them, which reads the day "
        f"again from its log: {remedy.command(f'restart {chr(32).join(names)}', port)}"
        for plant, names in found.items()
    ]


def delivery_notes(
    paths: UqsPaths, rows: Sequence[dict[str, str]], port: int | None = None
) -> list[str]:
    """One line per tickerplant that is up and publishes nothing."""
    return [
        f"[bold red]{plant} accepts rows and delivers none:[/] its timer is off or its hourly "
        "roll overdue, so nothing since reaches the RDB, the jobs or the HDB; it is all in its "
        f"log. Restart it: {remedy.command(f'restart {plant} rdb1 wdb1', port)}"
        for plant in not_delivering(paths, rows)
    ]


def not_delivering(paths: UqsPaths, rows: Sequence[dict[str, str]]) -> list[str]:
    """The tickerplants of `delivery_notes`; none when the process list cannot be read."""
    try:
        plants = plant_consumers.plants_of(stack_procs.effective_process_rows(paths))
    except Exception:  # noqa: BLE001 - advisory: unreadable, say nothing
        return []
    return plant_consumers.not_delivering(rows, plants)


def hdb_notes(
    paths: UqsPaths, rows: Sequence[dict[str, str]], port: int | None = None
) -> list[str]:
    """What the HDB lacks: its volume, or the days no end of day wrote."""
    if why := hdb_unmounted(paths):
        return [f"[bold red]{escape(why)}[/]"]
    return [
        f"[bold red]{escape(left_over.message(paths, day, port))}[/]"
        for day in days_not_in_hdb(paths, rows)
    ]


def hdb_unmounted(paths: UqsPaths) -> str | None:
    """Why the HDB reads as not mounted (left_over.unmounted); None when it cannot be told."""
    try:
        return left_over.unmounted(paths)
    except Exception as exc:  # noqa: BLE001 - advisory: the table is what was asked for
        log.debug("could not tell whether the HDB is mounted: {}", exc)
        return None


def days_not_in_hdb(paths: UqsPaths, rows: Sequence[dict[str, str]]) -> list[left_over.Day]:
    """The days no end of day wrote (stack/left_over.py), by the processes of `rows` that are up.
    Advisory: none when they cannot be told."""
    try:
        return left_over.days(paths, {r["Process"] for r in rows if r["Status"] == "up"})
    except Exception as exc:  # noqa: BLE001 - advisory: the table is what was asked for
        log.debug("could not tell which days the HDB lacks: {}", exc)
        return []


def monitor_started(paths: UqsPaths) -> bool:
    """Whether this stack starts monitor1 (by proctype, whatever an override names it): the
    recorded deployment holds it, or - with none recorded - its row is `startwithall=1`. On
    torq and PeachQ it is not (`startwithall=0`), and a stack that never started it did not
    lose it."""
    try:
        held = deployment.members(paths)
        rows = stack_procs.effective_process_rows(paths)
    except Exception:  # noqa: BLE001 - advisory: unreadable, say what the stack does by default
        return True
    monitors = [r for r in rows if r.get("proctype") == "monitor"]
    if held is not None:
        return any(r["procname"] in held for r in monitors)
    return any(r.get("startwithall") == "1" for r in monitors)


def heartbeat_note(
    paths: UqsPaths,
    monitor_up: bool,
    failure: str | None,
    port: int | None,
) -> str:
    """The dim line under the table when monitor1 could not be read, with the cause the
    evidence supports. `failure` is why the query failed (stack/heartbeat_failure.py),
    None when it was not asked."""
    if not monitor_up:
        if not monitor_started(paths):
            cause = (
                "It is not started on this runtime (startwithall=0), so heartbeats "
                "are not collected here"
            )
        else:
            cause = (
                "It is not running - it starts with the stack, so it died or was stopped. "
                f"Run {remedy.command('start monitor1', port)}"
            )
    elif failure == "reset":
        try:
            limit = profiles.licence_limit()
        except UqsError as exc:  # the table is printed already: say it, do not abort
            cause = f"It is up but reset the connection; the cap is unreadable: {exc}"
        else:
            cause = (
                f"It is up but reset the connection, which is what a process at its connection "
                f"cap ({limit} on this licence) does - it cannot accept another handle"
                if limit is not None
                else "It is up but reset the connection, and PeachQ has no connection cap"
            )
        cause += (
            " - check `err_monitor1.log`, which will still be recording the heartbeats it collected"
        )
    elif failure == "timeout":
        cause = (
            "It is up but did not answer within the --timeout budget - busy or still "
            "loading, not necessarily at a cap; run `uqs status` again in a moment"
        )
    elif failure == "access":
        cause = "It is up but refused the status login"
    elif failure == "refused":
        cause = "It is up by PID but nothing accepted the connection on its port"
    else:
        cause = "It is up but could not be queried (`uqs --debug status` says why)"
    return (
        f"[dim]Heartbeats not collected: monitor1 could not be reached. {escape(cause)}. "
        "Status above is a PID check, which cannot tell a hung process from a "
        "working one.[/]"
    )


def unheard_notes(paths: UqsPaths, unheard: Sequence[str]) -> list[str]:
    """What to say of up processes that show a `-` heartbeat though monitor1 answered:
    by the reason each has none, not the licence for every one of them."""
    try:
        gaps = monitor_gaps.monitor_watch_gaps(paths, deployment.members(paths))
    except Exception:  # noqa: BLE001 - advisory: say what is known, not nothing
        gaps = {}
    unwatched = [n for n in unheard if gaps.get(n) == "unwatched"]
    dropped = [n for n in unheard if gaps.get(n) == "dropped"]
    rest = [n for n in unheard if n not in unwatched and n not in dropped]
    lines = []
    if unwatched:
        lines.append(
            f"{', '.join(unwatched)}: not a proctype monitor1 is configured to watch "
            "(its `.servers.CONNECTIONS`), so no heartbeat is collected for them"
        )
    if dropped:
        lines.append(
            f"{', '.join(dropped)}: monitor1 gave their proctype up under its connection "
            f"budget ({profiles.licence_limit()} on this licence)"
        )
    if rest:
        lines.append(
            f"{', '.join(rest)}: monitor1 watches their proctype but holds no handle to them "
            "yet - a process that started after monitor1 is picked up when it retries its "
            "connections, every 5 minutes"
        )
    if not lines:
        return []
    return [
        f"[dim]No heartbeat collected for {len(unheard)} running process(es):[/]",
        *(f"[dim]  {escape(line)}[/]" for line in lines),
        "[dim]This is a monitoring gap, not a fault in those processes.[/]",
    ]
