"""`uqs data locks`: an HDB root's lock register, and with --break its stale entries freed.

Every decision - who is stale, how to remove one without racing a live holder - is
scripts/hdb/locks.q's, which uses the coordinator's own rule (stack/hdb_locks.py runs it).
"""

from __future__ import annotations

from typing import Annotated, Any

import typer

from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import Effect, marked
from uqs.cli.common.shared import _die, console, data_app
from uqs.cli.data.hdb_scope import (
    ON_TARGET,
    AttachOpt,
    HdbOpt,
    done_without_default_hdb,
    local_hdb,
    resolve,
)
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import hdb_locks

LocksJson = json_opt(
    '{"ok", "hdb", "broke", "left", "entries": [{kind, path, pid, host, started, mode, '
    'resources, state, note, freed}], "exit_code"}'
)
BreakOpt = Annotated[
    bool,
    typer.Option(
        "--break",
        help="Free the stale entries - and only those: a live or other-host holder is named, "
        "never removed",
    ),
]


@data_app.command("locks", cls=marked(Effect.READ_ONLY, acts_when="--break"))
def locks(
    attach: AttachOpt = None,
    hdb: HdbOpt = None,
    break_: BreakOpt = False,
    as_json: LocksJson = False,
) -> None:
    """List an HDB root's lock register: the root lock, claims, pending markers, sym mutex.

    Each entry is live, stale (its holder is gone from this host), other-host (another
    machine, or another pid space on this hostname: a pid means nothing here) or unreadable
    (no owner record). With --break, every stale entry is removed, the way the coordinator
    removes one: the owner is re-read and a live lock is never taken. Exit 0 when nothing is
    left; 1 when a live, other-host or unreadable entry
    remains - remove such a one by hand once its holder is known dead."""
    try:
        if ON_TARGET.get() is not None:
            raise UqsUsageError("data locks runs on this machine: run it on the target's host")
        root = local_hdb(
            attach,
            hdb,
            command="data locks",
            why="a stale lock is judged by its holder's process on the machine it runs on",
        )
        handle = resolve(None, root, writes=False, command="data locks")
        done_without_default_hdb(handle, hdb, as_json, "list")
        doc = hdb_locks.run(handle.paths, handle.hdb, free=break_)
    except UqsError as exc:
        _die(exc)
    ok = not (break_ and doc["left"])
    if as_json:
        emit({**doc, "ok": ok})
    else:
        _show(doc, break_)
    raise typer.Exit(code=int(doc["exit_code"]))


def _show(doc: dict[str, Any], broke: bool) -> None:
    console.print(str(doc["hdb"]), markup=False)
    if not doc["entries"]:
        console.print("no locks or claims")
    for e in doc["entries"]:
        what = "freed" if e["freed"] else e["state"]
        console.print(
            f"{what:<10} {e['kind']:<8} pid {e['pid'] or '-'} on {e['host'] or '-'}"
            f" since {e['started'] or '-'} {e['mode']} {','.join(e['resources'])} {e['path']}",
            markup=False,
        )
        if e.get("note"):
            console.print(f"           {e['note']}", markup=False, highlight=False)
    if broke:
        for e in doc["entries"]:
            if not e["freed"]:
                console.print(
                    f"left in place: {e['path']} ({e['state']}) - remove it by hand once its "
                    "holder is known dead",
                    markup=False,
                )
    elif any(e["state"] == "stale" for e in doc["entries"]):
        console.print("`uqs data locks --break` frees the stale entries")
