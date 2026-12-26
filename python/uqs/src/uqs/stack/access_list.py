"""Every process's access list: the `U` column, q's `-U` file of logins.

THE one place a row without one gets it. A q started without `-U` takes any login, or
none, and runs any q it is sent - over IPC and over HTTP, where a page in the user's
browser can send it. The feeds, monitor1 and the sort workers used to start that way. So
`given` gives ACCESS_LIST, the starter pack's, to every row that names no list once
stack/procs.py has composed it: vendored, a pipeline's, a bundle's, an override's.

TWO ROWS ARE LEFT AS THEY ARE. One whose `extras` already carries `-u FILE` or `-U FILE`
has a list (KDB-X exits on two). And under KDBSECURE a site's own TorQ code decides who
may connect, so an empty `U` is the site's choice, whatever files its application holds.

A LIST THE STACK'S OWN LOGINS ARE NOT ON stops the data: a site may keep its own
passwords/ and leave the starter pack's accesslist.txt where it shipped. A start warns of
that (stack/access_check.py).
"""

from __future__ import annotations

import os
import re
from pathlib import Path

from uqs.model.pipeline import ACCESS_LIST
from uqs.paths import UqsError, UqsPaths

#: Where a site keeps its encrypted credentials, for its own loader to read.
KDBSECURE_ENV = "KDBSECURE"
#: ACCESS_LIST, under TORQAPPHOME.
STARTER_ACCESS_LIST = Path("appconfig") / "passwords" / "accesslist.txt"

#: q's -u and -U in a start line's words, with what follows.
_FLAG = re.compile(r"(?:^|\s)-[uU](?:\s+(?!-)(\S+))?(?=\s|$)")
#: How a site whose logins are not the starter pack's goes on.
WAYS = (
    "If the site's own TorQ code decides who connects, export KDBSECURE as the site's "
    "processes see it; or name a list of your own for each process, "
    "`uqs config set PROC U=/path/to/list.txt`"
)


def site_authenticates() -> bool:
    return bool(os.environ.get(KDBSECURE_ENV, "").strip())


def secure_directory(refused: str, nothing: str) -> str:
    """The KDBSECURE directory, "" when it is not set; UqsError, worded by `refused` and
    `nothing`, when it names no directory."""
    secure = os.environ.get(KDBSECURE_ENV, "").strip()
    if secure and not Path(secure).is_dir():
        raise UqsError(
            f"{refused}: {KDBSECURE_ENV}={secure!r} is not a directory - it should be where "
            f"the site keeps the credentials its own TorQ code reads. {nothing}"
        )
    return secure


def flags(row: dict[str, str]) -> list[str]:
    """What follows each -u and -U in the row's extras."""
    return _FLAG.findall(row.get("extras") or "")


def unlisted(row: dict[str, str]) -> bool:
    return not (row.get("U") or "").strip()


def given(rows: list[dict[str, str]]) -> list[dict[str, str]]:
    """`rows`, overrides applied, each without a list given ACCESS_LIST."""
    if site_authenticates():
        return rows
    return [{**r, "U": ACCESS_LIST} if unlisted(r) and not flags(r) else r for r in rows]


def refuse_open_setting(procname: str, field: str, value: str) -> None:
    """`config set PROC U=`, which `given` would undo."""
    if field == "U" and not value.strip() and not site_authenticates():
        raise UqsError(
            f"{procname}.U cannot be empty: q would take any login and run any q it is sent. "
            f"`uqs config unset {procname} U` puts the default list back"
        )


def read_lines(path: Path) -> list[str]:
    """A list's or password file's lines, whatever bytes are in it: q reads any."""
    return path.read_text(errors="surrogateescape").splitlines()


def logins(paths: UqsPaths) -> list[str]:
    """The starter pack's `user:password` lines; UqsError when there are none (a q given
    a missing list exits, and one given an empty list refuses everyone)."""
    listed = paths.torqapphome / STARTER_ACCESS_LIST
    try:
        lines = [line.strip() for line in read_lines(listed) if line.strip()]
        why = "holds no login"
    except FileNotFoundError:
        lines, why = [], "does not exist"
    if lines:
        return lines
    raise UqsError(
        f"{listed} {why}: every process without an access list of its own is started with the "
        "starter pack's logins, so this stack cannot be prepared without it. Point "
        f"TORQAPPHOME at a TorQ application that has one. {WAYS}. A publisher attached to "
        "a stack uqf does not manage does not need it: start it on its own, `uqs start "
        "<publisher> --base-port <stack id>` (#1847)"
    )
