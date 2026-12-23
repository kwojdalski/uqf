"""`uqs status`: the live schema changes of the day (experimental), one line each.

A change made with `uqs table apply --experimental` lives in the plant until the end of day or a
restart; both start again from plant_tables.q. The plant keeps the record
(`.qtorq.schema.status`), and this reads it from stp1 when stp1 is up. Nothing is asked of a stack
without the plant function: the answer is then empty.
"""

from __future__ import annotations

from typing import Any

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack.live_schema_plant import PLANT, IpcPlant, plant_login

log = get_logger()


def changes(paths: UqsPaths, port: int | None, up: set[str]) -> list[dict[str, Any]]:
    """Today's live changes (table, ts, version, columns, padded); empty unless stp1 is up and has
    the live schema function (the stack's switch is the plant's to say, not this shell's)."""
    if PLANT not in up:
        return []
    try:
        plant_login()
    except UqsError as exc:  # said once, not swallowed as "the plant has no changes"
        log.warning("live schema changes not shown: {}", exc)
        return []
    plant = IpcPlant(paths, port)
    try:
        if not plant.has_change_function():
            return []
    except UqsError as exc:
        log.warning("live schema changes not shown: {}", exc)
        return []
    return plant.status()


def line(change: dict[str, Any]) -> str:
    """`quote: live schema change at 14:02 (experimental), 312 old-shape rows padded`."""
    at = str(change["ts"])[11:16]
    text = (
        f"{change['table']}: live schema change at {at} (experimental), "
        f"{int(change['padded']):,} old-shape rows padded"
    )
    pubs = change.get("publishers") or []
    return text + (f"; still sending the old shape: {', '.join(pubs)}" if pubs else "")
