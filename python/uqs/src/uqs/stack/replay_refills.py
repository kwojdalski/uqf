"""What puts back the backfilled rows a `uqs data replay` deletes (stack/replay_tables.py).

A replay withdraws whole every coverage claim that may hold a row of the replayed day, and only
that day's rows were deleted. For a run that upserts or replaces, repeating it is the refill. For
one that appended it is not: the rows of its other days would be stored twice.
"""

from __future__ import annotations

from collections.abc import Callable, Iterable
from pathlib import Path
from typing import Any

from uqs.model import load_plan_q
from uqs.model.declarations import read_declarations
from uqs.paths import UqsError, UqsPaths
from uqs.stack import rerun, runs
from uqs.stack.backfill_status import STATE_SUBDIR

#: (state directory, ledger run) -> what the run recorded of its writer, or None.
WriterOf = Callable[[Path, dict[str, Any]], dict[str, Any] | None]


def attachment_of(ledger: Path) -> str | None:
    """The attachment an attached destination's state directory belongs to; None for a
    runtime's own status directory."""
    return ledger.name.rpartition("-")[0] if ledger.parent.name == STATE_SUBDIR else None


def _refill(
    paths: UqsPaths, claims: list[dict[str, Any]], day: str, writer_of: WriterOf
) -> tuple[bool, str]:
    """(is it a command, what puts back the rows behind `claims`), the claims of one run.

    The run repeated: coverage skips the windows it still has. Else, for a claim that names no
    run, the one worker that fills the table. An attached stack's names the attachment, and the
    writer it went through, or it would fill this runtime's own HDB.

    A claim is withdrawn whole, and only the replayed day was deleted. A run that appended would
    store its other days' rows a second time, so its command is given only when `day` is all
    each claim wrote; so is that of a run whose strategy cannot be told."""
    claim, ledger = claims[0], Path(claims[0]["ledger"])
    attach = attachment_of(ledger)
    ran, facts = (
        runs.show(paths, claim["run_id"], directory=ledger) if _attributed(claim) else ([], [])
    )
    writer = writer_of(ledger, ran[0]) if ran and attach else None
    strategy = _strategy(paths, ran[0], facts, writer) if ran else None
    written = {str(d).replace("-", ".")[:10] for c in claims for d in c["touched"]}
    told = all(c["touched"] for c in claims)
    if strategy in (None, "append") and not (told and written == {day}):
        return False, _by_hand(claims, strategy, written - {day} if told else None)
    if ran:
        command = rerun.rerun_command(ran[0], attach, writer, facts)
    else:
        workers = [
            d.name for d in read_declarations(paths.repo_root) if d.dataset == claim["table"]
        ]
        command = (
            rerun.rerun_command({**claim, "worker": workers[0]}, attach)
            if len(workers) == 1
            else None
        )
    return (True, command) if command else (False, f"backfill {_what(claims)}")


def _strategy(
    paths: UqsPaths, run: dict[str, Any], facts: list[dict[str, Any]], writer: dict | None
) -> str | None:
    """How `run` wrote a row already stored: what it was given, else what its worker declares;
    None when neither can be told. The forced writer only appends."""
    if writer and writer.get("forced"):
        return "append"
    if given := [str(f["text"]) for f in facts if str(f.get("label")) == "on_conflict"]:
        return given[0]
    worker = str(run.get("worker") or "")
    try:
        (row,) = runs.query(
            paths,
            f"enlist {{(enlist `s)!enlist $[`on_conflict in key x; x`on_conflict; "
            f".qetl.io.default_strategy]}} .qetl.job.bounded.def `{worker}",
            attach=False, loads=(), lines=load_plan_q.selected_tree([worker]),
            what=f"the declaration of {worker}",
        )  # fmt: skip
    except UqsError, ValueError:
        return None
    return str(row["s"])


def _what(claims: list[dict[str, Any]]) -> str:
    """The table and the whole range of one run's claims, in words."""
    c = claims[0]
    start = min(str(c["range_from"]) for c in claims)
    end = max(str(c["range_to"]) for c in claims)
    version = runs.untagged(str(c["source_version"]))
    return f"{c['table']}{_slice(c)} for [{start}, {end}) at source version {version}"


def _by_hand(claims: list[dict[str, Any]], strategy: str | None, others: set[str] | None) -> str:
    """What to do for a run that must not simply be repeated. `others`: the days it wrote
    beside the replayed one; None when it did not record them."""
    how = "appended" if strategy else "may have appended (how it wrote cannot be told)"
    days = "the days around the replayed one" if others is None else ", ".join(sorted(others))
    table = claims[0]["table"]
    return (
        f"do not repeat the backfill of {_what(claims)}: it {how}, so running it again would "
        f"store the rows {table} still has on {days} twice. Clear those days of {table} first, "
        "or refill with --on-conflict upsert if the table has a key and its writer allows it"
    )


def _slice(claim: dict[str, Any]) -> str:
    """The partition of its dataset a claim is for, if the dataset has any."""
    return f" partition {claim['partition']}" if claim["partition"] else ""


def _attributed(claim: dict[str, Any]) -> bool:
    """Whether a claim names the run that made it: what a cut leaves of one has q's null guid."""
    return bool(str(claim["run_id"] or "").strip("0-"))


def refills(
    paths: UqsPaths,
    claims: Iterable[dict[str, Any]],
    day: str,
    writer_of: WriterOf = lambda ledger, run: None,
) -> tuple[tuple[str, ...], tuple[str, ...]]:
    """What puts back the backfilled rows of `day` behind `claims`: the commands, and what to do
    where there is none to give. A run is asked for once, however many windows it claimed."""
    by_run: dict[object, list[dict[str, Any]]] = {}
    for i, c in enumerate(claims):
        by_run.setdefault((c["table"], c["run_id"] if _attributed(c) else i), []).append(c)
    said = [_refill(paths, group, day, writer_of) for group in by_run.values()]
    commands, by_hand = (
        tuple(dict.fromkeys(text for is_command, text in said if is_command is wanted))
        for wanted in (True, False)
    )
    return commands, by_hand
