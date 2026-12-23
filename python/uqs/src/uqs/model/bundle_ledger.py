"""The shape of src/etl/installed_bundles.json, read by every command (runtime_members, connectors):
a hand edit or a half-written file that is not this shape is refused by name, not as a traceback."""

from __future__ import annotations

from typing import Any

from uqs.paths import BUNDLE_LEDGER, UqsError

#: The entry fields read as lists.
LISTS = ("connectors", "jobs", "runtimes")


def check(ledger: Any) -> None:
    """Refuse a ledger that is not an object of bundle objects whose list fields are lists."""
    if not isinstance(ledger, dict) or not all(isinstance(e, dict) for e in ledger.values()):
        raise UqsError(f"{BUNDLE_LEDGER} is not an object of bundles - fix or remove it")
    for bundle, entry in ledger.items():
        for field in LISTS:
            if field in entry and not isinstance(entry[field], list):
                raise UqsError(f"{BUNDLE_LEDGER}: bundle {bundle}'s {field} is not a list - fix it")
