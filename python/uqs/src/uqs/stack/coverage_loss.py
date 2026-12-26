"""The coverage of backfilled rows that a `uqs clean` or a replacing `uqs data seed` removes.

As a replay does (stack/replay_claims.py): the claims are withdrawn before their rows go, and what
refills them is told. Left standing, they made every later backfill of those ranges answer "already
covered" and write nothing.
"""

from __future__ import annotations

import contextlib
import re
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

from uqs.paths import UqsPaths
from uqs.stack import replay_claims, replay_tables
from uqs.stack.replay_refills import WriterOf, refills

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
    #: Status directories whose own ledger goes too, so nothing in it is withdrawn.
    leaving: tuple[Path, ...] = ()
    claims: tuple[dict[str, Any], ...] = ()
    #: (table, what puts its rows back).
    told: tuple[tuple[str, str], ...] = ()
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
    found = []
    for days, tables in groups.items():
        plan = Emptied(hdb_dir, tuple(tables), days, undone, leaving)
        if not (claims := replay_tables._claims(paths, plan)):  # noqa: SLF001 - as replay_claims
            continue
        told = []
        for table in dict.fromkeys(c["table"] for c in claims):
            mine = [c for c in claims if c["table"] == table]
            runs = list(dict.fromkeys(c["run_id"] for c in mine))
            mine = [c for c in mine if c["run_id"] in runs[:TOLD_RUNS]]
            commands, by_hand = refills(
                paths, mine, days, writer_of or (lambda ledger, run: None), whole=whole
            )
            told += [(table, f"refill: {x}") for x in commands] + [(table, x) for x in by_hand]
            if more := runs[TOLD_RUNS:]:
                told.append(
                    (table, f"and {len(more)} more run(s), which `uqs job runs list` names")
                )
        found.append(replace(plan, claims=tuple(claims), told=tuple(told)))
    return found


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
def withdrawn(paths: UqsPaths, found: list[Emptied]) -> Iterator[None]:
    """Withdraw the claims while their rows are removed; put back those whose rows all stayed, and
    say what refills the others - however the removal ended."""
    done = [(plan, replay_claims.Withdrawal()) for plan in found]
    try:
        for plan, withdrawal in done:
            replay_claims.withdraw(paths, plan, withdrawal)
        yield
    finally:
        for plan, withdrawal in done:
            replay_claims.undo(paths, plan, withdrawal)
            replay_claims.tell(plan, withdrawal)
