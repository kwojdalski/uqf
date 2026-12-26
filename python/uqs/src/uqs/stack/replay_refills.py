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
from uqs.stack.backfill_status import JOURNAL, STATE_SUBDIR

#: (state directory, ledger run) -> what the run recorded of its writer, or None.
WriterOf = Callable[[Path, dict[str, Any]], dict[str, Any] | None]


def attachment_of(ledger: Path) -> str | None:
    """The attachment an attached destination's state directory belongs to; None for a
    runtime's own status directory."""
    return ledger.name.rpartition("-")[0] if ledger.parent.name == STATE_SUBDIR else None


def _refill(
    paths: UqsPaths, claims: list[dict[str, Any]], days: set[str], whole: bool, writer_of: WriterOf
) -> tuple[list[str], list[str]]:
    """(the commands, what to do by hand) that put back the rows behind `claims`, those of one
    run - or one claim that names no run, for the one worker that fills the table. An attached
    stack's names the attachment, and the writer it went through, or it would fill this
    runtime's own HDB.

    A claim is withdrawn whole, and only `days` were deleted. Repeating a run that
    upserted or replaced is the refill, over their range. One that appended or, under `fail`,
    refuses a row already there - or whose strategy cannot be told - is repeated claim by claim:
    a window of its range that nothing covers may still hold its rows, and would be appended
    again. Not even that for a claim that wrote a day outside `days`, whose rows are still
    there. With `whole`, the table's every day went, so no row is left to be doubled."""
    claim, ledger = claims[0], Path(claims[0]["ledger"])
    attach = attachment_of(ledger)
    ran, facts = (
        runs.show(paths, claim["run_id"], directory=ledger) if _attributed(claim) else ([], [])
    )
    writer = writer_of(ledger, ran[0]) if ran and attach else None

    #: A receiver whose journal is not here answers its own batch sent again as written, and
    #: writes nothing (`uqs data replay` withdraws the batches of one that is).
    elsewhere = None
    if writer and not writer.get("forced") and not (ledger / JOURNAL).exists():
        elsewhere = str(writer["writer"])

    def refill(command: str, over: list[dict[str, Any]]) -> None:
        """`command` puts back the rows of `over`, once a receiver elsewhere has forgotten them."""
        if elsewhere:
            by_hand.append(_forget_first(elsewhere, ledger, over, command))
        else:
            commands.append(command)

    if ran:
        run = ran[0]
        given = [str(f["text"]) for f in facts if str(f.get("label")) == "on_conflict"]
        declared, keyed = _declared(paths, str(run.get("worker") or ""))
        forced = bool(writer and writer.get("forced"))
        strategy = "append" if forced else given[0] if given else declared
        # a worker that appends of its own accord has rows its key does not tell apart
        may_upsert = keyed and not forced and declared not in (None, "append")
    else:
        workers = [
            d.name for d in read_declarations(paths.repo_root) if d.dataset == claim["table"]
        ]
        run = {**claim, "worker": workers[0]} if len(workers) == 1 else {}
        strategy, may_upsert = None, False
    commands: list[str] = []
    by_hand: list[str] = []

    def repeat(over: list[dict[str, Any]], how: list[dict[str, Any]]) -> str | None:
        """The run repeated over the windows of `over` alone, recorded `how`."""
        start, end = _span(over)
        kept = [f for f in how if str(f.get("label")) != "dates"]
        return rerun.rerun_command(
            {**run, "range_from": start, "range_to": end}, attach, writer, kept
        )

    if whole or strategy not in (None, "append", "fail"):
        named_days = any(str(f.get("label")) == "dates" for f in facts)  # no range to narrow
        if command := (
            rerun.rerun_command(run, attach, writer, facts) if named_days else repeat(claims, facts)
        ):
            refill(command, claims)
        else:
            by_hand.append(f"backfill {_what(claims)}")
        return commands, by_hand

    unsafe = []
    for c in claims:
        if not c["touched"] or not _dates(c) <= days:
            unsafe.append(c)
        elif command := repeat([c], facts):
            refill(command, [c])
        else:
            by_hand.append(f"backfill {_what([c])}")
    if unsafe:
        upsert = [f for f in facts if str(f.get("label")) != "on_conflict"]
        upsert.append({"label": "on_conflict", "text": "upsert"})
        by_hand.append(
            _by_hand(unsafe, strategy, days, repeat(unsafe, upsert) if may_upsert else None)
        )
    return commands, by_hand


def _forget_first(writer: str, ledger: Path, over: list[dict[str, Any]], command: str) -> str:
    """What to do on the machine of a receiver whose journal still counts `over` as written: a
    batch's id is known to that journal alone, so it is asked for by its window."""
    windows = "|".join(
        "((range_from<{1})&(range_to>{0}))".format(
            *(str(c[k]).replace("-", ".").replace("T", "D") for k in ("range_from", "range_to"))
        )
        for c in over
    )
    return (
        f"the receiver {writer} counts the rows of {_what(over)} as written, in a journal that is "
        f"not here ({ledger / JOURNAL}), so a refill would write nothing. On its machine stop it, "
        "and in q, started in its uqf checkout, with STATUS its status directory, run: "
        'system "l src/init.q"; system "l src/etl/init.q"; '
        f'.qetl.io.remote.open hsym `$"STATUS/{STATE_SUBDIR}/{ledger.name}/{JOURNAL}"; '
        ".qetl.io.remote.forget each exec batch_id from .qetl.io.remote.journal where "
        f'target=`$"{over[0]["table"]}", state=`committed, {windows}; exit 0 - then start the '
        f"receiver again, and here run: {command}"
    )


def _declared(paths: UqsPaths, worker: str) -> tuple[str | None, bool]:
    """(how `worker` declares it writes a row already stored, whether its rows have a key);
    (None, False) when its declaration cannot be read."""
    try:
        (row,) = runs.query(
            paths,
            f"enlist {{`s`k!($[`on_conflict in key x; x`on_conflict; .qetl.io.default_strategy];"
            f"count (),x`target_key)}} .qetl.job.bounded.def `{worker}",
            attach=False, loads=(), lines=load_plan_q.selected_tree([worker]),
            what=f"the declaration of {worker}",
        )  # fmt: skip
    except UqsError, ValueError:
        return None, False
    return str(row["s"]), int(row["k"]) > 0


def _span(claims: list[dict[str, Any]]) -> tuple[str, str]:
    """The range from the first of these claims' start to the last one's end."""
    return min(str(c["range_from"]) for c in claims), max(str(c["range_to"]) for c in claims)


def _what(claims: list[dict[str, Any]]) -> str:
    """The table and the whole range of one run's claims, in words."""
    c = claims[0]
    start, end = _span(claims)
    version = runs.untagged(str(c["source_version"]))
    return f"{c['table']}{_slice(c)} for [{start}, {end}) at source version {version}"


def _by_hand(
    claims: list[dict[str, Any]], strategy: str | None, gone: set[str], upsert: str | None
) -> str:
    """What to do for claims whose run must not simply be repeated: `upsert`, the command that
    writes each row once, where there is one."""
    how = "appended" if strategy else "may have appended (how it wrote cannot be told)"
    twice = f"so {claims[0]['table']} would hold its rows on {{}} twice"
    if strategy == "fail":
        how, twice = "refuses a row that is already there", "and its rows on {} are"
    told = {d for c in claims for d in _dates(c)} - gone
    days = ", ".join(sorted(told))
    if not all(c["touched"] for c in claims):
        days = "the days around the one replaced"
    refuse = (
        f"do not repeat the backfill of {_what(claims)} as it ran: it {how}, {twice.format(days)}"
    )
    if upsert:
        return f"{refuse}. Refill it with: {upsert}"
    return (
        f"{refuse}, and it cannot be refilled under upsert. Remove from {days} only the rows "
        "this backfill wrote, then repeat it. Do NOT delete a whole day: it may hold rows of the "
        "log, the live stack or another backfill, which no refill brings back"
    )


def _dates(claim: dict[str, Any]) -> set[str]:
    """The partitions a claim says it wrote, as they are spelled on disk."""
    return {str(d).replace("-", ".")[:10] for d in claim["touched"]}


def _slice(claim: dict[str, Any]) -> str:
    """The partition of its dataset a claim is for, if the dataset has any."""
    return f" partition {claim['partition']}" if claim["partition"] else ""


def _attributed(claim: dict[str, Any]) -> bool:
    """Whether a claim names the run that made it: what a cut leaves of one has q's null guid."""
    return bool(str(claim["run_id"] or "").strip("0-"))


def refills(
    paths: UqsPaths,
    claims: Iterable[dict[str, Any]],
    days: Iterable[str],
    writer_of: WriterOf = lambda ledger, run: None,
    *,
    whole: bool = False,
) -> tuple[tuple[str, ...], tuple[str, ...]]:
    """What puts back the backfilled rows of `days` behind `claims`: the commands, and what to do
    where there is none to give. `whole`: every day the tables had
    goes, not these alone. A run is asked for once, however many windows it claimed."""
    by_run: dict[object, list[dict[str, Any]]] = {}
    for i, c in enumerate(claims):
        by_run.setdefault((c["table"], c["run_id"] if _attributed(c) else i), []).append(c)
    said = [_refill(paths, group, set(days), whole, writer_of) for group in by_run.values()]
    return (
        tuple(dict.fromkeys(text for commands, _ in said for text in commands)),
        tuple(dict.fromkeys(text for _, by_hand in said for text in by_hand)),
    )
