"""A forced run's writer spelled short in one run and fully in another (ATTACH-19).

`--override any-writer` files a forced run's coverage under the writer's address
(backfill_remote.forced_destination). Case and DNS's root dot are folded, but
`kdb1` and `kdb1.example.com` stay two addresses: telling whether they are one
machine needs DNS, and a resolver's answer that changed between runs would move
coverage to a new ledger and re-run ranges already covered.

So nothing is resolved. Before a forced run, the writers already on record for
the attachment (each state directory's `writers.jsonl`) are read; when one names
the same port under a host that is this one's short form, or whose short form
this one is, the run is refused, naming both spellings and the ledger already
kept. Two full names (`kdb1.a.com`, `kdb1.b.com`) are different machines and pass,
and so does a dotted IPv4 address.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

from uqs.paths import UqsError


def canonical(host: str) -> str:
    """A host as a forced identity spells it: lower case, without DNS's root dot."""
    return host.lower().rstrip(".")


def _is_ipv4(host: str) -> bool:
    parts = host.split(".")
    return len(parts) == 4 and all(p.isdigit() for p in parts)


def may_be_one_host(a: str, b: str) -> bool:
    """Whether hosts `a` and `b` (canonical) can be one machine spelled short and in full:
    they differ, and one has no dot and is the other's first label."""
    if a == b or _is_ipv4(a) or _is_ipv4(b):
        return False
    short, full = sorted((a, b), key=lambda h: h.count("."))
    return "." not in short and "." in full and full.split(".", 1)[0] == short


def _forced_writers(state_dir: Path, writers_file: str) -> set[tuple[str, int]]:
    """The forced writers (host, port) recorded in one state directory."""
    found = set()
    try:
        lines = (state_dir / writers_file).read_text().splitlines()
    except OSError:
        return found
    for line in lines:
        try:
            note = json.loads(line)
            host, _, port = str(note["writer"]).rpartition(":")
            if note.get("forced") and host:
                found.add((canonical(host), int(port)))
        except json.JSONDecodeError, KeyError, TypeError, ValueError:
            continue
    return found


def refuse_other_spelling(
    attached: Path, attachment: str, host: str, port: int, mine: Path, writers_file: str
) -> None:
    """Refuse a forced run through `host:port` when another of `attachment`'s state
    directories under `attached` keeps a forced writer on the same port whose host may be
    this one spelled short or in full. `mine` is this run's own state directory."""
    me = canonical(host)
    # `fx-*` also matches attachment fx-ldn's directories: only fx-<12 hex digits> is fx's
    ours = re.compile(re.escape(attachment) + r"-[0-9a-f]{12}")
    for other in sorted(attached.glob(f"{attachment}-*")):
        if other == mine or not other.is_dir() or not ours.fullmatch(other.name):
            continue
        for seen, seen_port in sorted(_forced_writers(other, writers_file)):
            if seen_port == port and may_be_one_host(me, seen):
                raise UqsError(
                    f"writer {me}:{port} may be {seen}:{port}, which forced runs of "
                    f"{attachment} already wrote through (their coverage is in {other}). "
                    "Without DNS the two spellings keep two coverage ledgers, and ranges "
                    f"already covered would run again: pass --writer {seen}:{port} for the "
                    "same machine, or name a different machine by its full name or address"
                )
