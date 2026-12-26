"""Every process's access list: the `U` column, q's `-U` file of logins.

THE one place a row gets it. A q started without `-U` takes any login, or none,
and runs any q it is sent - over IPC and over HTTP, where a page in the user's
browser can send it. The feeds, monitor1 and the sort workers used to start that
way. So stack/procs.py passes every row it composes - vendored, a pipeline's, an
installed bundle's, an override's - through here, and a row naming no list gets
ACCESS_LIST, the starter pack's. Every login a TorQ process connects out with is
in it (passwords/<proctype>.txt), as is the `admin` uqs and the frontend use.

THE ONE EXCEPTION is a site that keeps its credentials under KDBSECURE: its own
TorQ code decides who may connect. There a row stays without a list when its
application has none to name, or when an override clears `U`."""

from __future__ import annotations

import os
from pathlib import Path

from uqs.paths import UqsError, UqsPaths

#: Where a site keeps its encrypted credentials, for its own loader to read.
KDBSECURE_ENV = "KDBSECURE"
#: The starter pack's access list, under TORQAPPHOME.
STARTER_ACCESS_LIST = Path("appconfig") / "passwords" / "accesslist.txt"
#: The same, as process.csv names it.
ACCESS_LIST = f"${{TORQAPPHOME}}/{STARTER_ACCESS_LIST}"


def _site_authenticates() -> bool:
    return bool(os.environ.get(KDBSECURE_ENV, "").strip())


def composed(paths: UqsPaths, rows: list[dict[str, str]]) -> list[dict[str, str]]:
    """The composed rows, each without a list given ACCESS_LIST."""
    if _site_authenticates() and not (paths.torqapphome / STARTER_ACCESS_LIST).is_file():
        return rows
    return [{**row, "U": (row.get("U") or "").strip() or ACCESS_LIST} for row in rows]


def overridden(paths: UqsPaths, rows: list[dict[str, str]]) -> list[dict[str, str]]:
    """`rows` after the overrides: one that clears `U` does not open the process."""
    return rows if _site_authenticates() else composed(paths, rows)


def refuse_open_setting(procname: str, field: str, value: str) -> None:
    """`config set PROC U=`, which `overridden` would ignore."""
    if field == "U" and not value.strip() and not _site_authenticates():
        raise UqsError(
            f"{procname}.U cannot be empty: q would take any login and run any q it is sent. "
            f"`uqs config unset {procname} U` puts the default list back"
        )


def logins(paths: UqsPaths) -> list[str]:
    """The starter pack's `user:password` lines; UqsError when there are none. PeachQ
    takes an empty list as no list at all."""
    listed = paths.torqapphome / STARTER_ACCESS_LIST
    try:
        lines = [line.strip() for line in listed.read_text().splitlines() if line.strip()]
        why = "holds no login"
    except FileNotFoundError:
        lines, why = [], "does not exist"
    if lines:
        return lines
    raise UqsError(
        f"{listed} {why}: every process without an access list of its own is started with the "
        "starter pack's logins, so this stack cannot be prepared without it. Point "
        "TORQAPPHOME at a TorQ application that has one. A publisher attached to a stack "
        "uqf does not manage does not need it: start it on its own, `uqs start "
        "<publisher> --base-port <stack id>` (#1847)"
    )


def refuse_missing(paths: UqsPaths, rows: list[dict[str, str]]) -> None:
    """Refuse a start whose rows name the starter pack's list when it holds no login."""
    if any(row["U"] == ACCESS_LIST for row in rows):
        logins(paths)
