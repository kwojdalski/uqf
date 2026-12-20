"""Can an attached stack take a live schema change? (#3674)

An attachment is refused by `uqs table apply --experimental` unless its attachment.json says
`"live_schema": true`. Opting in does not make the change safe, it asks this question: the attached
tickerplant must have the change function (started with UQF_EXPERIMENTAL_LIVE_SCHEMA=1 and this
tree's overlay) and every subscriber of the table must be registered as taking the notice. Any
capability missing is a refusal that names it. See docs/guides/live-schema-change.md.
"""

from __future__ import annotations

from collections.abc import Callable

from uqs.attach import config, service, topology
from uqs.attach.remote import Ipc, IpcError


def missing(att: config.Attachment, ipc: Ipc, table: str) -> list[str]:
    """What the attachment's plant and the table's subscribers lack; empty when nothing."""
    obs, _ = topology.observe(att, ipc)
    tp = obs.tickerplant
    if tp is None or not tp.up:
        return [f"attachment {att.name}: its tickerplant does not answer, so nothing was probed"]
    try:
        said = ipc.call(tp.endpoint, "live_schema", {"table": table})
    except IpcError as exc:
        return [f"attachment {att.name}: the tickerplant could not be probed: {exc.reason}"]
    if not said.get("change"):
        return [
            f"attachment {att.name}: its plant has no live schema change (not started with "
            "UQF_EXPERIMENTAL_LIVE_SCHEMA=1 and this tree's overlay)"
        ]
    return [
        f"attachment {att.name}: subscriber {s.get('who') or s.get('handle')} of {table} is not "
        "registered as taking the schema notice"
        for s in said.get("subscribers", [])
        if not s.get("capable")
    ]


def split(
    names: list[str], load: Callable[[str], config.Attachment] = config.load
) -> tuple[list[str], dict[str, Callable[[str], list[str]]]]:
    """(the attachments that did not opt in, the probe of each that did)."""
    refused: list[str] = []
    probes: dict[str, Callable[[str], list[str]]] = {}
    for name in names:
        att = load(name)
        if att.live_schema:
            probes[name] = lambda table, a=att: missing(a, service.ipc_for(a), table)
        else:
            refused.append(name)
    return refused, probes
