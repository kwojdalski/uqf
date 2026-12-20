"""The change log of deploy_targets.toml: deploy_targets.log.jsonl (#1756).

One JSON line per change `uqs` made to the file (deploy/target_changes.py):
when, who, from which machine, the command, each changed table's block before
and after, the diff, and the resulting file with its sha256. The file is per
machine and not in git, so this is its history; `uqs target log` reads it and
`uqs target revert` undoes an entry.

The last entry's file is what `uqs` last left. When the file differs from it,
it was edited by hand - which is allowed - and outside() makes the "edited
outside uqs" entry the next change records before its own.
"""

from __future__ import annotations

import difflib
import getpass
import hashlib
import io
import json
import os
import socket
import tomllib
from datetime import UTC, datetime
from pathlib import Path

from uqs import state, toml_blocks
from uqs.deploy import target_file, targets
from uqs.deploy.config import DeployError

#: Entry kinds that are not `uqs target <verb>` commands.
OUTSIDE = "edited outside uqs"
REGISTERED = "registered by push"
ADOPTED = "adopted"


def log_path(root: Path) -> Path:
    """deploy_targets.log.jsonl, beside the REAL file (state.real), as its lock is (#3251):
    worktrees whose file is a symlink to one shared file share its log and its intent, not one
    each - else each reads the other's changes as "edited outside uqs"."""
    path = state.real(targets.declaration_path(root))
    return path.with_name(f"{path.stem}.log.jsonl")


def digest(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()


def read_log(root: Path) -> list[dict]:
    """Every change recorded, oldest first; none when there is no log."""
    path = log_path(root)
    if not path.is_file():
        return []
    entries = []
    text = path.read_text()
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        try:
            entry = json.loads(line)
        except json.JSONDecodeError as exc:
            if not text.endswith("\n") and n == len(text.splitlines()):
                break  # a last line torn by a kill or a full disk: append() drops it
            raise DeployError(
                "arguments", f"{path}, line {n}: not a change log entry ({exc})"
            ) from None
        if isinstance(entry, dict):
            entries.append(entry)
    return entries


def append(root: Path, entries: list[dict]) -> None:
    path = log_path(root)
    if path.is_file() and (data := path.read_bytes()) and not data.endswith(b"\n"):
        # an earlier append was torn: end its line when it is whole, else drop the partial one
        head, tail = data[: data.rfind(b"\n") + 1], data[data.rfind(b"\n") + 1 :]
        try:
            json.loads(tail)
            head = data + b"\n"
        except ValueError:
            pass
        path.write_bytes(head)
    with open(path, "a") as handle:
        for entry in entries:
            handle.write(json.dumps(entry, sort_keys=True) + "\n")
        handle.flush()
        os.fsync(handle.fileno())


def _lines(text: str) -> list[str]:
    """The file's lines, split at newlines only: str.splitlines also breaks at
    form feeds, U+2028 and other separators, which are not line ends in TOML,
    so a value holding one was shown cut in two and every later hunk was
    off by one (V06)."""
    return io.StringIO(text, newline="\n").readlines()


def unified_diff(before: str, after: str, path: Path) -> str:
    return "".join(
        difflib.unified_diff(
            _lines(before),
            _lines(after),
            f"{path.name} (before)",
            f"{path.name} (after)",
        )
    )


def entry(kind: str, command: str, target: str | None, before: str, after: str, path: Path) -> dict:
    return {
        "at": datetime.now(UTC).isoformat(timespec="seconds"),
        "user": getpass.getuser(),
        "host": socket.gethostname(),
        "kind": kind,
        "command": command,
        "target": target,
        "tables": target_file.changed(before, after),
        "diff": unified_diff(before, after, path),
        "hash": digest(after),
        "file": after,
    }


def pending_outside_edit(root: Path) -> dict | None:
    """The "edited outside uqs" entry the next change would record first:
    the file differs from what the log's last entry left; else None. A change
    whose replace landed but whose entry is still to be settled is not one."""
    path = targets.declaration_path(root)
    current = target_file.text_of(path) if path.is_file() else ""
    if (owed := _intended(root)) and owed[-1].get("hash") == digest(current):
        return None
    return outside(read_log(root), current, path)


def intent_path(root: Path) -> Path:
    """Where a change's entries wait while the file is replaced."""
    return log_path(root).with_name(f"{log_path(root).name}.pending")


def begin(root: Path, entries: list[dict]) -> None:
    """Record the entries a change is about to log, before it replaces the
    file: an interrupt between the replace and the log's append left the
    change in the file with no entry, and the next change called it "edited
    outside uqs" (#3398). `settle` logs them on the next change."""
    state.write_atomic(intent_path(root), json.dumps(entries))


def finish(root: Path) -> None:
    """The change's entries are logged: nothing is owed."""
    intent_path(root).unlink(missing_ok=True)


def settle(root: Path, current: str) -> None:
    """Log what an interrupted change owes: its entries when its replace landed
    (`current` is what it wrote) and the log does not hold them yet; then
    forget it either way. Called under the change lock."""
    owed = _intended(root)
    if owed and owed[-1].get("hash") == digest(current):
        logged = read_log(root)
        if not logged or logged[-1] != owed[-1]:
            append(root, owed)
    finish(root)


def _intended(root: Path) -> list[dict]:
    try:
        owed = json.loads(intent_path(root).read_text())
    except OSError, ValueError:
        return []
    return [e for e in owed if isinstance(e, dict)] if isinstance(owed, list) else []


def outside(entries: list[dict], current: str, path: Path) -> dict | None:
    last = next((e for e in reversed(entries) if "hash" in e), None)
    if last is None or last["hash"] == digest(current):
        return None
    return entry(OUTSIDE, OUTSIDE, None, str(last.get("file", "")), current, path)


def keys_changed(table: dict) -> list[str]:
    """One table entry's changed settings, for a line of `uqs target log`:
    "+host", "-labels", "dest".  A whole table added or removed is "added"
    or "removed"."""
    if table["before"] is None:
        return ["added"]
    if table["after"] is None:
        return ["removed"]
    key = toml_blocks.key_of(table["table"])
    old = toml_blocks.lookup(tomllib.loads(table["before"]), key) or {}
    new = toml_blocks.lookup(tomllib.loads(table["after"]), key) or {}
    out = [f"+{k}" for k in new if k not in old]
    out += [f"-{k}" for k in old if k not in new]
    out += [k for k in new if k in old and new[k] != old[k]]
    return out
