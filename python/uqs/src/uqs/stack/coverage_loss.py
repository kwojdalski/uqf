"""The coverage of backfilled rows that a `uqs clean` or a replacing `uqs data seed` removes.

As a replay does (stack/replay_claims.py): the claims are withdrawn before their rows go, and what
refills them is told. Left standing, they made every later backfill of those ranges answer "already
covered" and write nothing.
"""

from __future__ import annotations

import contextlib
import re
from collections import Counter
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import replay_claims, replay_tables
from uqs.stack.backfill_status import STATE_SUBDIR
from uqs.stack.replay_refills import WriterOf, refills

log = get_logger()

#: The runs of a table whose refill is told: each is asked of its ledger, by a q of its own.
TOLD_RUNS = 20
_DAY = re.compile(r"\d{4}\.\d\d\.\d\d")


@dataclass(frozen=True)
class Emptied:
    """Tables that lose their rows of some days, and the claims over those: what
    stack/replay_claims.py asks of a replay's plan."""

    hdb_dir: Path
    tables: tuple[str, ...]
    days: tuple[str, ...]
    #: What a refusal says was not done.
    undone: str
    #: Status directories in whose ledger nothing is withdrawn: it goes too, or it is shared.
    leaving: tuple[Path, ...] = ()
    claims: tuple[dict[str, Any], ...] = ()
    #: (table, what puts its rows back).
    told: tuple[tuple[str, str], ...] = ()
    #: What is said of claims left standing in a ledger that is not this HDB's alone.
    notes: tuple[str, ...] = ()
    day_in_hdb: bool = True

    def said(self) -> list[str]:
        """What the plan says of these claims."""
        n = {t: sum(c["table"] == t for c in self.claims) for t in self.tables}
        return [
            *(
                f"removes rows of {t} a backfill published: withdraws {n[t]} coverage claim(s)"
                for t in self.tables
                if n[t]
            ),
            *(f"{t}: {text}" for t, text in self.told),
            *self.notes,
        ]


def lost(
    paths: UqsPaths,
    hdb_dir: Path,
    gone: Iterable[tuple[str, str]],
    *,
    undone: str,
    leaving: tuple[Path, ...] = (),
    whole: bool = False,
    writer_of: WriterOf | None = None,
) -> list[Emptied]:
    """The claims over `gone`, the (day, table) pairs that lose their rows, for tables losing the
    same days together; [] when nothing claims any. `whole`: the HDB goes, not these days alone."""
    days_of: dict[str, set[str]] = {}
    for day, table in gone:
        if replay_tables.TABLE_NAME.fullmatch(table):
            days_of.setdefault(table, set()).add(day)
    groups: dict[tuple[str, ...], list[str]] = {}
    for table, days in sorted(days_of.items()):
        groups.setdefault(tuple(sorted(days)), []).append(table)
    shared = [s for s in _shared(paths, hdb_dir) if s not in leaving]
    found = []
    for days, tables in groups.items():
        plan = Emptied(hdb_dir, tuple(tables), days, undone, (*leaving, *shared))
        notes = tuple(note for s in shared for note in _left_standing(paths, plan, s))
        claims = tuple(replay_tables._claims(paths, plan))  # noqa: SLF001 - as replay_claims
        if claims or notes:
            told = {t: days for t in dict.fromkeys(c["table"] for c in claims)}
            found.append(
                replace(
                    plan,
                    claims=claims,
                    told=_told(paths, claims, told, whole, writer_of),
                    notes=notes,
                )
            )
    return found


def _told(
    paths: UqsPaths,
    claims: Iterable[dict[str, Any]],
    days_of: dict[str, tuple[str, ...]],
    whole: bool,
    writer_of: WriterOf | None,
) -> tuple[tuple[str, str], ...]:
    """(table, what puts back its rows behind `claims`), for the days each table lost."""
    told = []
    for table, days in days_of.items():
        mine = [c for c in claims if c["table"] == table]
        runs = list(dict.fromkeys(c["run_id"] for c in mine))
        first = set(runs[:TOLD_RUNS])
        commands, by_hand = refills(
            paths, [c for c in mine if c["run_id"] in first], days,
            writer_of or (lambda ledger, run: None), whole=whole,
        )  # fmt: skip
        told += [(table, f"refill: {x}") for x in commands] + [(table, x) for x in by_hand]
        if more := runs[TOLD_RUNS:]:
            told.append((table, f"and {len(more)} more run(s), which `uqs job runs list` names"))
    return tuple(told)


def _shared(paths: UqsPaths, hdb_dir: Path) -> list[Path]:
    """The status directories holding a ledger of this runtime's that is not kept beside `hdb_dir`:
    $UQF_STATUS_DIR names one for every runtime of the shell, and no claim says whose HDB it is of.
    An attachment's ledger is of the HDB it pins, wherever it is kept."""
    ours, _unknown = replay_tables._ledgers(paths, hdb_dir)  # noqa: SLF001 - as replay_claims
    own = (hdb_dir.parent / "status").resolve()
    return [s for s in ours if s.parent.name != STATE_SUBDIR and s.resolve() != own]


def _left_standing(paths: UqsPaths, plan: Emptied, state: Path) -> list[str]:
    """What is said of the claims over `plan` in the shared ledger of `state`."""
    try:
        n = Counter(
            c["dataset"]
            for c in replay_tables._ledger_q(  # noqa: SLF001 - as replay_claims
                paths, plan, state, ".qetl.retention.claims_on"
            )
        )
    except UqsError as exc:
        return [f"{state / 'etl_coverage'} cannot be read, and is left as it is: {exc}"]
    return [
        f"{k} coverage claim(s) of {table} over these days are left in {state / 'etl_coverage'}: "
        "$UQF_STATUS_DIR keeps it for every runtime, and it does not say whose HDB a claim is of. "
        f"If they are of {plan.hdb_dir}, a backfill of them answers that they are covered and "
        "writes nothing: run it again under another --source-version"
        for table, k in sorted(n.items())
    ]


def partitions(hdb_dir: Path) -> list[Path]:
    """The day directories of an HDB, its par.txt segments' included."""
    return [
        day
        for root in replay_tables._roots(hdb_dir)  # noqa: SLF001 - as replay_claims
        if root.is_dir()
        for day in sorted(root.iterdir())
        if _DAY.fullmatch(day.name) and day.is_dir()
    ]


def of_removed(
    paths: UqsPaths, targets: Iterable[Path], *, writer_of: WriterOf | None = None
) -> list[Emptied]:
    """What removing `targets` takes from this runtime's HDB while a ledger that claims it stays."""
    if not (taken := list(targets)):
        return []
    hdb = paths.hdb_dir
    whole = any(at == hdb or at in hdb.parents for at in taken)
    gone = []
    for day in partitions(hdb):
        tables = [t.name for t in day.iterdir() if t.is_dir()]
        if whole or day in taken:
            gone += [(day.name, t) for t in tables]
        else:  # a table, or a file of one: its rows cannot be read without it
            gone += [
                (day.name, t) for t in tables if any(day / t in (at, *at.parents) for at in taken)
            ]
    if not gone:
        return []
    going = {at.resolve() for at in taken}
    leaving = tuple(
        state
        for states in replay_tables._ledgers(paths, hdb)  # noqa: SLF001 - as replay_claims
        for state in states
        if going & {(e := (state / "etl_coverage").resolve()), *e.parents}
    )
    return lost(
        paths, hdb, gone, undone="nothing was removed",
        leaving=leaving, whole=whole, writer_of=writer_of,
    )  # fmt: skip


@contextlib.contextmanager
def withdrawn(
    paths: UqsPaths, found: list[Emptied], *, writer_of: WriterOf | None = None
) -> Iterator[None]:
    """Withdraw the claims while their rows are removed; put back those of the days whose rows
    stayed, and say what refills the others - however the removal ended."""
    for plan in found:
        for note in plan.notes:
            log.warning("{}", note)
    done = [(plan, replay_claims.Withdrawal()) for plan in found if plan.claims]
    try:
        for plan, withdrawal in done:
            replay_claims.withdraw(paths, plan, withdrawal)
        yield
    finally:
        for plan, withdrawal in done:
            replay_claims.undo(paths, plan, withdrawal)
            replay_claims.tell(_of_what_went(paths, plan, withdrawal, writer_of), withdrawal)


def _of_what_went(
    paths: UqsPaths, plan: Emptied, done: replay_claims.Withdrawal, writer_of: WriterOf | None
) -> Emptied:
    """`plan`, telling the refill of the days its tables did lose: over the others the plan's own
    would store the rows twice."""
    went = [c for c in done.claims if c.get("went")]
    part = {t: d for t, d in done.gone.items() if d and d != plan.days}
    if not part or not went:
        return plan
    told = tuple(x for x in plan.told if x[0] not in part)
    try:
        return replace(plan, told=told + _told(paths, went, part, False, writer_of))
    except UqsError as exc:
        said = f"what refills {{}} cannot be told ({exc}): look which rows are there first"
        return replace(plan, told=(*told, *((t, said.format(t)) for t in part)))
