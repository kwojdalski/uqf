"""What a start says about access lists before anything stops or starts
(start_policy.refuse_start). stack/access_list.py says which list a row gets.

REFUSED (`refuse_open`): what would leave a process open, or q would exit on. WARNED
(`warn`): a login the stack's own processes seem to connect with that the list lacks. Only
rows given the list are judged: a site's own `U` is the site's.
"""

from __future__ import annotations

import hashlib
import os
import re
from pathlib import Path

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import attach_state
from uqs.stack import procs as stack_procs
from uqs.stack.access_list import (
    STARTER_ACCESS_LIST,
    WAYS,
    flags,
    logins,
    read_lines,
    secure_directory,
    site_authenticates,
    unlisted,
)
from uqs.stack.env import build_env

log = get_logger()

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
                found = (read_lines(file) or [""])[0].strip(), file
    return found


def _holds(lines: list[str], login: str) -> bool:
    """Whether a -U list takes `login`: it may hold a password's MD5 or SHA-1 instead."""
    user, _, password = login.partition(":")
    raw = password.encode(errors="surrogateescape")
    hashes = (hashlib.md5(raw).hexdigest(), hashlib.sha1(raw).hexdigest())  # noqa: S324
    held = [stored for name, _, stored in (line.partition(":") for line in lines) if name == user]
    return any(stored == password or stored.lower() in hashes for stored in held)


def _few(words: list[str], sep: str = ", ") -> str:
    return sep.join(words[:3]) + (f" and {len(words) - 3} more" if len(words) > 3 else "")


def _started(paths: UqsPaths, procs: str) -> tuple[list[dict[str, str]], set[str], bool]:
    """The rows as set, the names `procs` (start_policy.started_procs's words) starts, and
    whether they are only attachments' publishers, which attached_publisher.py decides."""
    rows = stack_procs.rows_as_set(paths, stack_procs._composed_rows(paths))
    named = set(procs.split())
    everyone = {r["procname"] for r in rows if r.get("startwithall") == "1"}
    attached = named <= {pub.procname for pub in attach_state.publishers()}
    return rows, everyone if named == {"all"} else named, attached


def refuse_open(paths: UqsPaths, procs: str) -> None:
    """Refuse a start of `procs` that would leave a process open, or that q would exit on:
    a flag that names no list, no list to give, a KDBSECURE that is no directory."""
    rows, started, attached = _started(paths, procs)
    if site_authenticates():
        if not attached:
            secure_directory("The stack cannot be started", "Nothing was started.")
        return
    bare = [r for r in rows if r["procname"] in started and unlisted(r)]
    for row in bare:
        if any(not value or value.isdigit() for value in flags(row)):
            raise UqsError(
                f"{row['procname']} is given -u or -U with no file of logins (`-u 1` only stops "
                "a client's system commands), so q would take any login. Take it out of its "
                f"extras, or name a list after it: `uqs config set {row['procname']} "
                "'extras=... -u /path/to/list.txt'`. Nothing was started"
            )
    if not attached and any(not flags(r) for r in bare):
        logins(paths)


def warn(paths: UqsPaths, procs: str) -> None:
    """Say, before a start of `procs`, which of the stack's own logins may not be on the
    list a process is given. Never a refusal: a login may be set in code, or two processes
    never talk, and the files say neither."""
    rows, started, attached = _started(paths, procs)
    called = [r for r in rows if r["procname"] in started and unlisted(r) and not flags(r)]
    if site_authenticates() or attached or not called:
        return
    listed = paths.torqapphome / STARTER_ACCESS_LIST
    # as written: q takes `user:pw ` as another password
    lines = [line.lstrip() for line in read_lines(listed)]
    # KDBSERVCONFIG may be the site's own, where uqs sets none
    env = {**os.environ, **build_env(paths)}
    found: dict[tuple[str, Path], tuple[list[str], list[str]]] = {}
    for caller in rows:
        if caller["procname"] not in started and caller.get("startwithall") != "1":
            continue
        proctype = caller["proctype"]
        to = [r["procname"] for r in called if r is not caller
              and proctype in _CALLED_BY.get(r["proctype"], {proctype})]  # fmt: skip
        login, file = _login(caller, env)
        if to and file and not _holds(lines, login):
            names, targets = found.setdefault((login, file), ([], []))
            names.append(caller["procname"])
            targets.extend(t for t in to if t not in targets)
    if found:
        torq = Path(env["KDBCONFIG"])
        said = [
            f"{_few(names)} as {login.partition(':')[0]} to {_few(targets)} (read from {file}"
            f"{', which TorQ ships and the site may not use' if file.is_relative_to(torq) else ''})"
            for (login, file), (names, targets) in found.items()
        ]
        log.warning(
            "{} does not hold a login the stack's own processes may connect with: {}. If they "
            "do use it, those connections are refused and data may not flow; a login set in "
            "code is not seen here. If data stops: give the processes a login the list holds. {}",
            listed, _few(said, "; "), WAYS,
        )  # fmt: skip
