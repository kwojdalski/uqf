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
from datetime import date, timedelta
from pathlib import Path
from typing import Any

from uqs.logger import get_logger
from uqs.model import producers
from uqs.paths import UqsError, UqsPaths, same_tree
from uqs.stack import replay_claims, replay_tables, runs
from uqs.stack.backfill_status import STATE_SUBDIR
from uqs.stack.replay_plan import ReplayPlan
from uqs.stack.replay_refills import WriterOf, refills, standing

log = get_logger()

#: The runs of a table whose refill is told: each is asked of its ledger, by a q of its own.
TOLD_RUNS = 20
#: How many days that had no rows a line names.
_NAMED = 5
_VERSION = re.compile(r"((?:--source-version |^backfill .* at source version )[\w,.:@+-]+)")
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
    #: The (day, table) pairs whose rows were gone before.
    absent: frozenset[tuple[str, str]] = frozenset()
    #: The days that had no partition at all.
    missing: frozenset[str] = frozenset()

    def holds(self, day: str) -> bool:
        """Whether the HDB had the day's partition when this was planned."""
        return day not in self.missing

    def said(self) -> list[str]:
        """What the plan says of these claims."""
        n = {t: sum(c["table"] == t for c in self.claims) for t in self.tables}
        return [
            *(
                f"removes rows of {t} a backfill published: withdraws {n[t]} coverage claim(s)"
                for t in self.tables
                if n[t]
            ),
            *self._said_absent(),
            *(f"{t}: {text}" for t, text in self.told),
            *self.notes,
        ]

    def _said_absent(self) -> list[str]:
        """The days no row of which was there to remove, and that a claim covers all the same."""
        said = []
        for t in self.tables:
            wrote = {d for c in self.claims if c["table"] == t for d in _reach(c)}
            if gone := sorted(d for d, of in self.absent if of == t and d in wrote):
                more = f" and {len(gone) - _NAMED} more" if len(gone) > _NAMED else ""
                said.append(
                    f"{t} had no rows any more for {', '.join(gone[:_NAMED])}{more}, which these "
                    "claims still covered"
                )
        return said


def _reach(claim: dict[str, Any]) -> list[str]:
    """The partitions a claim may have rows in: those it says it wrote, else its window's days."""
    if claim["touched"]:
        return [str(d).replace("-", ".")[:10] for d in claim["touched"]]
    first, last = (date.fromisoformat(str(claim[k])[:10]) for k in ("range_from", "range_to"))
    ends_at_midnight = not str(claim["range_to"])[11:].strip("0:.")
    n = (last - first).days + (not ends_at_midnight)
    return [f"{first + timedelta(i):%Y.%m.%d}" for i in range(max(n, 1))]


def lost(
    paths: UqsPaths,
    hdb_dir: Path,
    gone: Iterable[tuple[str, str]],
    *,
    undone: str,
    leaving: tuple[Path, ...] = (),
    whole: bool = False,
    writer_of: WriterOf | None = None,
    absent: frozenset[tuple[str, str]] = frozenset(),
    missing: frozenset[str] = frozenset(),
) -> list[Emptied]:
    """The claims over `gone`, the (day, table) pairs that lose their rows, for tables losing the
    same days together; [] when nothing claims any. `whole`: the HDB goes, not these days alone,
    with the claims over what was `absent` of it, whole days (`missing`) or a table's."""
    days_of: dict[str, set[str]] = {}
    for day, table in gone:
        if replay_tables.TABLE_NAME.fullmatch(table):
            days_of.setdefault(table, set()).add(day)
    if whole:  # every table loses every day
        days_of = dict.fromkeys(days_of, set().union(*days_of.values()))
    groups: dict[tuple[str, ...], list[str]] = {}
    for table, days in sorted(days_of.items()):
        groups.setdefault(tuple(sorted(days)), []).append(table)
    shared = [s for s in _shared(paths, hdb_dir) if s not in leaving]
    found = []
    for days, tables in groups.items():
        plan = Emptied(
            hdb_dir,
            tuple(tables),
            days,
            undone,
            (*leaving, *shared),
            absent=absent,
            missing=missing,
        )
        notes = tuple(note for s in shared for _table, note in _left_standing(paths, plan, s))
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
        of_runs = list(dict.fromkeys(c["run_id"] for c in mine))
        commands, by_hand = refills(
            paths, mine, days, writer_of or (lambda ledger, run: None),
            whole=whole, told_runs=of_runs[:TOLD_RUNS],
        )  # fmt: skip
        told += [(table, f"refill: {x}") for x in commands] + [(table, x) for x in by_hand]
        if more := of_runs[TOLD_RUNS:]:
            told.append((table, f"and {len(more)} more run(s), which `uqs job runs list` names"))
    return tuple(told)


def _shared(paths: UqsPaths, hdb_dir: Path) -> list[Path]:
    """The status directories holding a ledger of this runtime's that is not kept beside `hdb_dir`:
    $UQF_STATUS_DIR names one for every runtime of the shell, and no claim says whose HDB it is of.
    An attachment's ledger is of the HDB it pins, wherever it is kept."""
    ours, _unknown = replay_tables._ledgers(paths, hdb_dir)  # noqa: SLF001 - as replay_claims
    own = [hdb_dir.parent / "status"]
    if same_tree(hdb_dir, paths.hdb_dir):  # by whichever name: through a link, too
        own.append(paths.torqdata / "status")
    return [
        s
        for s in ours
        if s.parent.name != STATE_SUBDIR and not any(same_tree(s, mine) for mine in own)
    ]


def _left_standing(
    paths: UqsPaths, plan: ReplayPlan | Emptied, state: Path
) -> list[tuple[str, str]]:
    """(table, what is said of its claims over `plan`) in the shared ledger of `state`; one of no
    table when it cannot be read."""
    try:
        n = Counter(
            c["dataset"]
            for c in replay_tables._ledger_q(  # noqa: SLF001 - as replay_claims
                paths, plan, state, ".qetl.retention.claims_on"
            )
        )
    except UqsError as exc:
        return [("", f"{state / 'etl_coverage'} cannot be read, and is left as it is: {exc}")]
    why = (
        "$UQF_STATUS_DIR keeps it for every runtime"
        if state == runs.status_dir(paths)  # its default is never shared
        else "this runtime was last started with it, and others may keep theirs there"
    )
    return [
        (
            table,
            f"{k} coverage claim(s) of {table} over these days are left in "
            f"{state / 'etl_coverage'}: {why}, and it does not say whose HDB a claim is of. "
            f"If they are of {plan.hdb_dir}, a backfill of them answers that they are covered and "
            "writes nothing: run it again under another --source-version",
        )
        for table, k in sorted(n.items())
    ]


def elsewhere(paths: UqsPaths, plan: ReplayPlan, writer_of: WriterOf) -> list[tuple[str, str]]:
    """`_left_standing` of each ledger a replay leaves as it is, and what refills the day where the
    claims are of this HDB: they stand, so it takes another source version."""
    said = []
    for state in plan.leaving:
        said += (found := _left_standing(paths, plan, state))
        if not any(table for table, _ in found):
            continue
        claims = [
            {"table": c.pop("dataset"), **c, "ledger": str(state)}
            for c in replay_tables._ledger_q(  # noqa: SLF001 - as replay_claims
                paths, plan, state, ".qetl.retention.claims_on"
            )
        ]
        for table in sorted({c["table"] for c in claims}):
            commands, by_hand = refills(
                paths, [c for c in claims if c["table"] == table], plan.days, writer_of
            )
            for text in (*(f"refill: {c}" for c in commands), *by_hand):
                other = _VERSION.sub(r"\1_refill", text)
                said.append((table, f"if those claims are of {plan.hdb_dir}, {other}"))
    return said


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
    going = {at.resolve() for at in taken}
    leaving = tuple(
        state
        for states in replay_tables._ledgers(paths, hdb)  # noqa: SLF001 - as replay_claims
        for state in states
        if going & {(e := (state / "etl_coverage").resolve()), *e.parents}
    )
    here = set(gone)
    if whole:  # a claim over a day that went before is let go too: nothing else would
        gone += [(d, c["table"]) for c in _all_claims(paths, hdb, leaving) for d in _reach(c)]
        gone = sorted({(d, t) for d in {d for d, _ in gone} for t in {t for _, t in gone}})
    if not gone:
        return []
    days = {day for day, _table in gone} - {day.name for day in partitions(hdb)}
    return [
        *lost(
            paths, hdb, gone, undone="nothing was removed",
            leaving=leaving, whole=whole, writer_of=writer_of,
            absent=frozenset(gone) - here, missing=frozenset(days),
        ),
        *_derived(paths, hdb, set(gone)),
    ]  # fmt: skip


def _derived(paths: UqsPaths, hdb: Path, gone: set[tuple[str, str]]) -> list[Emptied]:
    """What rebuilds the tables of `gone` a reaction writes while the rows it reads stay: no claim
    is of those tables, and the reaction's outcome says its windows are done."""
    if not gone:
        return []
    made = producers.producers(paths.repo_root)
    found = []
    for table in sorted({t for _day, t in gone}):
        for reads in sorted(
            {p.job.partition("~")[0] for p in made.get(table, ()) if p.kind == producers.REACTION}
        ):
            days = sorted(d for d, t in gone if t == table and (d, reads) not in gone)
            fills = [p.job for p in made.get(reads, ()) if p.kind == producers.BOUNDED]
            if days and fills:
                note = _rebuild(paths, table, reads, days, " or ".join(fills))
                found.append(Emptied(hdb, (table,), tuple(days), "", notes=(note,)))
    return found


def _rebuild(paths: UqsPaths, table: str, reads: str, days: list[str], fills: str) -> str:
    state = runs.status_dir(paths)
    forget = f"remove {state}/etl_reactions*"
    if state.is_relative_to(paths.torqdata):
        at = re.escape(str(state.relative_to(paths.torqdata)))
        forget = f"`uqs clean --match '^{at}/etl_reactions'`"
    first, last = (date.fromisoformat(d.replace(".", "-")) for d in (days[0], days[-1]))
    return (
        f"{table} is computed by a reaction as {reads} is backfilled, and that backfill alone "
        f"answers that these days are done. To rebuild it: {forget}, so that no reaction counts "
        f"as run, then `uqs job backfill {fills} --from {first} --to {last + timedelta(days=1)} "
        "--source-version V` with the version it ran at (`uqs job runs list`): days that are "
        "covered are not written again, and their reactions run"
    )


def _all_claims(paths: UqsPaths, hdb: Path, leaving: tuple[Path, ...]) -> list[dict[str, Any]]:
    """Every claim of the ledgers that are of `hdb` alone, but for windows that held nothing."""
    ours, _unknown = replay_tables._ledgers(paths, hdb)  # noqa: SLF001 - as replay_claims
    skip = {*leaving, *_shared(paths, hdb)}
    return [
        {"table": c.pop("dataset"), **c}
        for state in ours
        if state not in skip
        for c in standing(paths, state, "rows_published<>0")
    ]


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
