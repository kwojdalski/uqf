"""The coverage of the backfilled rows a `uqs data replay` deletes - or a clean or a seed
(stack/coverage_loss.py): withdrawn before they go, with the batches a receiver wrote them in,
and put back over rows that were never deleted."""

# ruff: noqa: SLF001 - what replay_tables settled is read again the way it was read there

from __future__ import annotations

import contextlib
import re
import secrets
from collections.abc import Iterable
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import TYPE_CHECKING, Any

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import hdb_shape, replay_tables
from uqs.stack.backfill_status import JOURNAL, journal_owner
from uqs.stack.replay_plan import ReplayPlan
from uqs.stack.replay_refills import attachment_of

if TYPE_CHECKING:
    from uqs.stack.coverage_loss import Emptied

log = get_logger()


@dataclass
class Withdrawal:
    """What `withdraw` withdrew for a replay, filled in as it goes, for `put_back` to undo:
    the instant in the ledger that marks them as this one's, the claims, each table's directories
    as they were, and each journal's batches; then `gone`, the days each table did lose."""

    at: str = ""
    claims: tuple[dict[str, Any], ...] = ()
    before: dict[str, list[tuple[int, int] | None]] = field(default_factory=dict)
    batches: dict[Path, list[dict[str, Any]]] = field(default_factory=dict)
    gone: dict[str, tuple[str, ...]] = field(default_factory=dict)
    #: `before` of the tables whose claims stay in another's ledger (ReplayPlan.left).
    left: dict[str, list[tuple[int, int] | None]] = field(default_factory=dict)


_JOURNAL_PATH = f'.qetl.job.bounded.state.lock_dir[],"/{JOURNAL}"'
#: The batches of the ledger's own journal that go with the day; `%` 1b marks them.
_REPLACED = (
    f"{{[ds;d] .qetl.io.remote.replaced[{_JOURNAL_PATH};.qetl.retention.claims_on[ds;d];d;%s]}}"
)
_BATCH_ID = re.compile(r"\w+")


def withdraw(paths: UqsPaths, plan: ReplayPlan | Emptied, done: Withdrawal | None = None) -> None:
    """Withdraw the claims `plan` was confirmed over, before their rows are deleted: a
    run stopped in between leaves rows nothing claims, never a claim over nothing. Called
    with the root held, so what the plan read is read again first, and a difference refuses.
    Batches a receiver wrote are withdrawn from its journal too (.qetl.io.remote.replaced),
    which it holds in memory: one that is running is refused. `done` is told what went."""
    assert plan.days
    done = done or Withdrawal()
    for day in plan.days:
        if replay_tables._holds_day(plan.hdb_dir, day) != plan.holds(day):
            raise UqsError(
                f"{plan.hdb_dir} gained or lost its {day} partition since the plan was made "
                f"(a killed write's is put back first) - {plan.undone}; run this again"
            )
    if replay_tables._claims(paths, plan) != list(plan.claims):
        raise UqsError(
            "a backfill recorded coverage of these tables since the plan was made - "
            f"{plan.undone}; run this again"
        )
    # no other withdrawal has it, to the nanosecond
    done.at = f"{datetime.now(UTC):%Y.%m.%dD%H:%M:%S.%f}{secrets.randbelow(1000):03d}"
    done.claims = plan.claims
    if isinstance(plan, ReplayPlan):
        done.left = stamps(plan, (t for t, _ in plan.left if t))
    done.before = stamps(plan, (c["table"] for c in plan.claims))
    done.gone = dict.fromkeys(done.before, plan.days)
    ledgers = [Path(p) for p in dict.fromkeys(c["ledger"] for c in plan.claims)]
    for state in (p for p in ledgers if (p / JOURNAL).exists()):
        if not (found := replay_tables._ledger_q(paths, plan, state, _REPLACED % "0b")):
            continue
        if held := journal_owner(state):
            raise UqsError(
                f"a receiver or an import (pid {held.get('pid', '?')} on {held.get('host', '?')}) "
                f"is working on {state / JOURNAL}, which counts rows this deletes as "
                "written: their refill would write nothing. Stop it (`uqs job receiver stop "
                f"--attachment {attachment_of(state)}`), then run this again: {plan.undone}"
            )
        done.batches[state] = found
    for state in done.batches:  # before the claims: none stands over a batch sent again
        replay_tables._ledger_q(paths, plan, state, _REPLACED % "1b")
    for ledger in ledgers:
        replay_tables._ledger_q(
            paths, plan, ledger,
            f"{{[ds;d] ([] n:enlist .qetl.retention.withdraw_on[ds;d;{done.at}])}}",
        )  # fmt: skip


def stamps(
    plan: ReplayPlan | Emptied, tables: Iterable[str]
) -> dict[str, list[tuple[int, int] | None]]:
    """What each of `tables`' directory for each day is, to tell later whether one went."""
    roots = hdb_shape.roots(plan.hdb_dir)

    def stamp(day: str, table: str) -> tuple[int, int] | None:
        for root in roots:
            with contextlib.suppress(OSError):
                at = (root / day / table).stat()
                return at.st_ino, at.st_mtime_ns
        return None

    return {t: [stamp(day, t) for day in plan.days] for t in dict.fromkeys(tables)}


def put_back(paths: UqsPaths, plan: ReplayPlan | Emptied, done: Withdrawal) -> None:
    """Undo `withdraw` for the days of each table whose directory is the one it was: the replay was
    refused, or died, before it deleted the rows, and refilled under append they are stored
    twice. The receiver's batches first: a run stopped in between leaves rows nothing claims,
    which a receiver still answers as written. `done.claims` keeps those that stay withdrawn,
    `went` in each: for a day that did go, or for a claim another run filed over it since."""
    now = stamps(plan, (c["table"] for c in plan.claims))
    done.gone = {
        t: tuple(
            d
            for d, a, b in zip(plan.days, was, now[t], strict=True)
            if a != b or (d, t) in plan.absent
        )
        for t, was in done.before.items()
    }
    if all(days == plan.days for days in done.gone.values()):
        done.claims = tuple({**c, "went": True} for c in done.claims)
        return
    for state, batches in done.batches.items():
        went = replay_tables._ledger_q(paths, plan, state, _each_q(done, _GOES))
        lost = {b["batch_id"] for b in went}
        ids = [str(b["batch_id"]) for b in batches if b["batch_id"] not in lost]
        if not ids or not all(map(_BATCH_ID.fullmatch, ids)):
            continue
        if held := journal_owner(state):  # it read the journal as it started, and writes that back
            log.warning(
                "a receiver or an import (pid {} on {}) has started meanwhile, and "
                "takes {} batch(es) of {} for deleted, though their rows are still there: sent or "
                "imported again under append they are stored twice. Do not send them again before "
                "you have stopped it and run in q, in the uqf checkout: "
                'system "l src/init.q"; system "l src/etl/init.q"; '
                '.qetl.io.remote.put_back["{}";`$" " vs "{}"]; exit 0',
                held.get("pid", "?"), held.get("host", "?"), len(ids),
                ", ".join(sorted({str(b["target"]) for b in batches if b["batch_id"] not in lost})),
                state / JOURNAL, " ".join(ids),
            )  # fmt: skip
        else:
            replay_tables._ledger_q(
                paths, plan, state,
                f"{{[ds;d] ([] n:enlist .qetl.io.remote.put_back[{_JOURNAL_PATH};"
                f'`$" " vs "{" ".join(ids)}"])}}',
            )  # fmt: skip
    left: list[dict[str, Any]] = []
    for ledger in dict.fromkeys(c["ledger"] for c in done.claims):
        stay = _each_q(done, ".qetl.retention.put_back[enlist t;g;at]")
        left += [
            {"table": c.pop("dataset"), **c, "ledger": ledger}
            for c in replay_tables._ledger_q(paths, plan, Path(ledger), stay)
        ]
    done.claims = tuple(left)


#: The batches of a journal whose rows went with the days g of the table t, whatever their state.
_GOES = (
    f"{{[t;g;at] .qetl.io.remote.open hsym `$({_JOURNAL_PATH}); j:.qetl.io.remote.journal; "
    "went:.qetl.io.remote.goes[j;.qetl.retention.withdrawn_on[enlist t;g;at];g]; "
    "([] batch_id:(j`batch_id) where went)}[t;g;at]"
)


def _each_q(done: Withdrawal, expr: str) -> str:
    """A q lambda that razes `expr` over each table `t` with the days `g` it lost, `at` the instant
    of the withdrawal."""
    names = ",".join(f"`{t}" for t in done.gone)
    days = ";".join(f"(),{' '.join(g)}" if g else "`date$()" for g in done.gone.values())
    each = f"(),{names};{'enlist ' * (len(done.gone) == 1)}({days})"
    return f"{{[ds;d] raze {{[at;t;g] {expr}}}[{done.at}]'[{each}]}}"


def undo(paths: UqsPaths, plan: ReplayPlan | Emptied, done: Withdrawal) -> None:
    """`put_back` where something was withdrawn, a failure of it told and not raised."""
    if not done.claims:
        return
    try:
        put_back(paths, plan, done)
    except UqsError as exc:
        log.warning(
            "the coverage of rows that were not deleted could not be put back ({}): "
            "look whether they are still there before you refill any", exc,
        )  # fmt: skip
        return
    if not done.claims:
        log.info("no backfilled row was deleted, and their coverage is back")


def tell(plan: ReplayPlan | Emptied, done: Withdrawal) -> None:
    """Say what stays withdrawn, and what puts its rows back."""
    # not put back, and not known whether it is to be: only a table that lost every day is refilled
    went = {c["table"] for c in done.claims if c.get("went", done.gone[c["table"]] == plan.days)}
    for text in (x for table, x in plan.told if table in went):
        log.warning("coverage of replaced backfilled rows was withdrawn - {}", text)
    kept = [c for c in done.claims if not c.get("went", c["table"] in went)]
    for table in sorted({c["table"] for c in kept}):
        starts = sorted({str(c["range_from"])[:10] for c in kept if c["table"] == table})
        log.warning(
            "no row of {} for {} was deleted, but coverage of it stays withdrawn: "
            "another run filed coverage over the same window meanwhile, or it could not be put "
            "back. Look which rows are there before you refill any: a backfill that appends "
            "would store them twice", table, ", ".join(starts).replace("-", "."),
        )  # fmt: skip
    if isinstance(plan, ReplayPlan) and (now := stamps(plan, done.left)) != done.left:
        for table, text in plan.left:
            if table and now[table] != done.left[table]:
                log.warning("{}", text)
