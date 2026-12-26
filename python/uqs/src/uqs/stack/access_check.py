"""The start refused over an access list: a process it would leave open, or one that
would turn the stack's own logins away. stack/access_list.py says which list a row gets;
this asks, before anything stops or starts (start_policy.refuse_start), whether the
processes that connect to it are on that list. Only rows given the list are judged: a
site's own `U` is the site's.
"""

from __future__ import annotations

import hashlib
import re
from pathlib import Path

from uqs.paths import UqsError, UqsPaths
from uqs.stack import attach_state
from uqs.stack import procs as stack_procs
from uqs.stack.access_list import (
    STARTER_ACCESS_LIST,
    WAYS,
    flags,
    logins,
    site_authenticates,
    unlisted,
)
from uqs.stack.env import build_env

#: Proctypes only these connect to; any other is one every process may.
_CALLED_BY = {"sortworker": {"discovery", "monitor", "sort"}} | dict.fromkeys(
    ("feed", "monitor", "kill", "tickerlogreplay"), {"discovery", "monitor"}
)


def _login(row: dict[str, str], env: dict[str, str]) -> tuple[str, Path | None]:
    """The `user:password` the row's process connects out with, and its file, as TorQ's
    .servers.loadpassword reads passwords/: every name's file in one config layer, then
    the next layer's, the last found winning (scripts/torqcode/handlers/loadpassword.q)."""
    parent = re.search(r"-parentproctype\s+(\S+)", row.get("extras") or "")
    names = ["default", *(parent.groups() if parent else ()), row["proctype"], row["procname"]]
    found: tuple[str, Path | None] = ("", None)
    for layer in ("KDBCONFIG", "KDBSERVCONFIG", "KDBAPPCONFIG"):
        for name in names if layer in env else ():
            file = Path(env[layer]) / "passwords" / f"{name}.txt"
            if file.is_file():
                found = (file.read_text().splitlines() or [""])[0].strip(), file
    return found


def _holds(lines: list[str], login: str) -> bool:
    """Whether a -U list takes `login`: it may hold a password's MD5 or SHA-1 instead."""
    user, _, password = login.partition(":")
    raw = password.encode()
    forms = (password, hashlib.md5(raw).hexdigest(), hashlib.sha1(raw).hexdigest())  # noqa: S324
    return any(f"{user}:{form}" in lines for form in forms)


def _few(words: list[str], sep: str = ", ") -> str:
    return sep.join(words[:3]) + (f" and {len(words) - 3} more" if len(words) > 3 else "")


def refuse_unfit(paths: UqsPaths, procs: str) -> None:
    """Refuse a start of `procs` (start_policy.started_procs's words) that would leave a
    process open, or give one a list the stack's own processes are not on."""
    if site_authenticates():
        return
    rows = stack_procs.rows_as_set(paths, stack_procs._composed_rows(paths))
    named = set(procs.split())
    everyone = {r["procname"] for r in rows if r.get("startwithall") == "1"}
    started = everyone if named == {"all"} else named
    bare = [r for r in rows if r["procname"] in started and unlisted(r)]
    for row in bare:
        if any(not value or value.isdigit() for value in flags(row)):
            raise UqsError(
                f"{row['procname']} is given -u or -U with no file of logins (`-u 1` only stops "
                "a client's system commands), so q would take any login. Take it out of its "
                f"extras, or name a list after it: `uqs config set {row['procname']} "
                "'extras=... -u /path/to/list.txt'`. Nothing was started"
            )
    # an attachment's publisher started on its own: stack/attached_publisher.py decides
    if named <= {pub.procname for pub in attach_state.publishers()}:
        return
    if not (called := [r for r in bare if not flags(r)]):
        return
    lines, env = logins(paths), build_env(paths)
    refused: dict[tuple[str, Path | None], tuple[list[str], list[str]]] = {}
    for caller in (r for r in rows if r["procname"] in everyone | started):
        proctype = caller["proctype"]
        to = [r["procname"] for r in called if r is not caller
              and proctype in _CALLED_BY.get(r["proctype"], {proctype})]  # fmt: skip
        if to and not _holds(lines, (found := _login(caller, env))[0]):
            names, targets = refused.setdefault(found, ([], []))
            names.append(caller["procname"])
            targets.extend(t for t in to if t not in targets)
    if refused:
        said = [
            f"{_few(names)} connect{'s' * (len(names) == 1)} as "
            f"{login.partition(':')[0] or 'nobody'} "
            f"({'/'.join(file.parts[-3:]) if file else 'no passwords/ file'}) to {_few(targets)}"
            for (login, file), (names, targets) in refused.items()
        ]
        listed = paths.torqapphome / STARTER_ACCESS_LIST
        raise UqsError(
            "the stack's own connections would be refused. A process whose `U` is empty is "
            f"started with {listed}, which does not hold a login they use: {_few(said, '; ')}. "
            "Put each login in that file, in place of that user's line (q exits on two). "
            f"{WAYS}. Nothing was started"
        )
