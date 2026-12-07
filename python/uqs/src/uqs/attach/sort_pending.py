"""A `sort_rows` write whose outcome was never recorded (#1517, #3343): the run died, or
the answer was lost, between the bytes going into sort.csv and the manifest saying so.
The file's hash settles it, by one rule for apply's re-run and for detach alike."""

from __future__ import annotations

from pathlib import Path

from uqs.attach.manifest import CREATED, DONE, PENDING, REVERTED, Manifest, Op
from uqs.attach.sort_file import keys_of, read

#: The manifest operation that records rows added to (or reused in) one file for one table.
SORT_OPS = ("sort_rows",)


def probed_post(op: Op) -> dict:
    """The `post` of a pending write the file's hash shows was ours: the run it
    appended, as detach needs it to take exactly those rows out again."""
    rows = op.pre.get("rows", [])
    run = read(Path(op.process)).run(op.table, keys_of(rows))
    return {"path": op.process, "run": run, "rows": rows, "separator": ""}


#: A lost sort.csv write whose file hash is neither the one before it nor the one after.
UNKNOWN = "unknown"


def lost_write(op: Op, now: str) -> str:
    """How a `sort_rows` write whose outcome was never recorded ended, from the file's hash
    `now` ("" for no file): `created` - the hash planned after it; `reverted` - the hash
    before it, so it never happened; UNKNOWN otherwise, as when any other edit landed after
    it. The one rule apply's re-run and detach both settle it by (#3343): an inconclusive
    hash is never read as someone else's rows, which nothing would then remove."""
    if now and now == op.pre.get("expected_sha"):
        return CREATED
    if now and now == op.pre.get("sha"):
        return REVERTED
    return UNKNOWN


def unknown_outcome(op: Op) -> tuple[str, str, str]:
    """The blocker for a lost sort.csv write `lost_write` cannot settle."""
    return (
        "sort.csv",
        f"the sort.csv rows for {op.table} in {op.process} have an unknown outcome",
        f"check {op.process} for rows this attachment added and remove them by hand",
    )


def resolve_pending(m: Manifest, *, save: bool) -> list[tuple[str, str, str]]:
    """Settle a `sort_rows` write whose outcome was never recorded, from the file's
    hash: the hash planned after it -> ours; the hash before it -> it never
    happened; anything else -> a blocker naming the manual step."""
    out: list[tuple[str, str, str]] = []
    for op in m.operations:
        if op.op not in SORT_OPS or op.status != PENDING or op.ownership:
            continue
        path = Path(op.process)
        found = lost_write(op, read(path).sha if path.is_file() else "")
        if found == CREATED:
            op.status, op.ownership = DONE, CREATED
            op.note = "outcome probed: the file is as this attachment's write left it"
            op.post = probed_post(op)
        elif found == REVERTED:
            op.status, op.note = REVERTED, "outcome probed: it never took effect"
        else:
            out.append(unknown_outcome(op))
    if save:
        m.save()
    return out
