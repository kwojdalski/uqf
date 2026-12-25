"""The coverage of the backfilled rows a `uqs data replay` deletes: withdrawn before tpreplay1
starts, with the batches a receiver wrote them in, and put back over rows it never deleted."""

# ruff: noqa: SLF001 - what replay_tables settled is read again the way it was read there

from __future__ import annotations

import contextlib
import json
import re
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import replay_tables
from uqs.stack.backfill_status import JOURNAL, journal_owner
from uqs.stack.replay_plan import ReplayPlan
from uqs.stack.replay_refills import attachment_of

log = get_logger()


@dataclass
class Withdrawal:
    """What `withdraw` withdrew for a replay, filled in as it goes, for `put_back` to undo:
    the claims, each table's directory as it was, and each journal's batches; then `kept`, the
    tables whose rows are all still there."""

    since: datetime = field(default_factory=lambda: datetime.now(UTC))
    claims: tuple[dict[str, Any], ...] = ()
    before: dict[str, tuple[int, int] | None] = field(default_factory=dict)
    batches: dict[Path, list[dict[str, Any]]] = field(default_factory=dict)
    kept: set[str] = field(default_factory=set)


_JOURNAL_PATH = f'.qetl.job.bounded.state.lock_dir[],"/{JOURNAL}"'
#: The batches of the ledger's own journal that go with the day; `%` 1b marks them.
_REPLACED = (
    f"{{[ds;d] .qetl.io.remote.replaced[{_JOURNAL_PATH};.qetl.retention.claims_on[ds;d];d;%s]}}"
)
_BATCH_ID = re.compile(r"\w+")


def withdraw(paths: UqsPaths, plan: ReplayPlan, done: Withdrawal | None = None) -> None:
    """Withdraw the claims `plan` was confirmed over, before tpreplay1 deletes their rows: a
    run stopped in between leaves rows nothing claims, never a claim over nothing. Called
    with the root held, so what the plan read is read again first, and a difference refuses.
    Batches a receiver wrote are withdrawn from its journal too (.qetl.io.remote.replaced),
    which it holds in memory: one that is running is refused. `done` is told what went."""
    assert plan.day is not None
    done = done or Withdrawal()
    if replay_tables._holds_day(plan.hdb_dir, plan.day) != plan.day_in_hdb:
        raise UqsError(
            f"{plan.hdb_dir} gained or lost its {plan.day} partition since the plan was made "
            "(a killed write's is put back first) - nothing was replayed; run this again"
        )
    if replay_tables._claims(paths, plan) != list(plan.claims):
        raise UqsError(
            "a backfill recorded coverage of these tables since the plan was made - "
            "nothing was replayed; run this again"
        )
    done.claims = plan.claims
    done.before = _stamps(plan)
    ledgers = [Path(p) for p in dict.fromkeys(c["ledger"] for c in plan.claims)]
    for state in (p for p in ledgers if (p / JOURNAL).exists()):
        if not (found := replay_tables._ledger_q(paths, plan, state, _REPLACED % "0b")):
            continue
        if held := journal_owner(state):
            raise UqsError(
                f"a receiver or an import (pid {held.get('pid', '?')} on {held.get('host', '?')}) "
                f"is working on {state / JOURNAL}, which counts rows this replay deletes as "
                "written: their refill would write nothing. Stop it (`uqs job receiver stop "
                f"--attachment {attachment_of(state)}`), then run this again. Nothing was replayed"
            )
        done.batches[state] = found
    for state in done.batches:  # before the claims: none stands over a batch sent again
        replay_tables._ledger_q(paths, plan, state, _REPLACED % "1b")
    for ledger in ledgers:
        replay_tables._ledger_q(
            paths, plan, ledger,
            "{[ds;d] ([] n:.qetl.retention.withdraw_on[;d] each ds)}",
        )  # fmt: skip


def _stamps(plan: ReplayPlan) -> dict[str, tuple[int, int] | None]:
    """What each claimed table's directory for the day is, to tell later whether TorQ deleted it."""

    def stamp(table: str) -> tuple[int, int] | None:
        for root in replay_tables._roots(plan.hdb_dir):
            with contextlib.suppress(OSError):
                at = (root / str(plan.day) / table).stat()
                return at.st_ino, at.st_mtime_ns
        return None

    return {t: stamp(t) for t in dict.fromkeys(c["table"] for c in plan.claims)}


def put_back(paths: UqsPaths, plan: ReplayPlan, done: Withdrawal) -> None:
    """Undo `withdraw` for each table whose directory is the one it was: the replay was refused,
    or died, before it deleted the rows, and refilled under append they are stored twice. The
    receiver's batches first: a run stopped in between leaves rows nothing claims, which a
    receiver still answers as written. `done.claims` keeps those that stay withdrawn."""
    now = _stamps(plan)
    kept = done.kept = {t for t, was in done.before.items() if now[t] == was}
    for state, batches in done.batches.items():
        ids = [str(b["batch_id"]) for b in batches if b["target"] in kept]
        if not ids or not all(map(_BATCH_ID.fullmatch, ids)):
            continue
        if held := journal_owner(state):  # it read the journal as it started, and writes that back
            log.warning(
                "a receiver or an import (pid {} on {}) has started since the replay did, and "
                "takes {} batch(es) of {} for deleted, though their rows are still there: sent or "
                "imported again under append they are stored twice. Do not send them again before "
                "you have stopped it and run in q, in the uqf checkout: "
                'system "l src/init.q"; system "l src/etl/init.q"; '
                '.qetl.io.remote.put_back["{}";`$" " vs "{}"]; exit 0',
                held.get("pid", "?"), held.get("host", "?"), len(ids),
                ", ".join(sorted({str(b["target"]) for b in batches} & kept)),
                state / JOURNAL, " ".join(ids),
            )  # fmt: skip
        else:
            replay_tables._ledger_q(
                paths, plan, state,
                f"{{[ds;d] ([] n:enlist .qetl.io.remote.put_back[{_JOURNAL_PATH};"
                f'`$" " vs "{" ".join(ids)}"])}}',
            )  # fmt: skip
    left = [c for c in done.claims if c["table"] not in kept]
    for ledger in dict.fromkeys(c["ledger"] for c in done.claims):
        mine = [c for c in done.claims if c["ledger"] == ledger and c["table"] in kept]
        if mine:
            stands = replay_tables._ledger_q(
                paths, plan, Path(ledger), _put_back_q(mine, done.since)
            )
            left += [c for c, row in zip(mine, stands, strict=True) if not row["ok"]]
    done.claims = tuple(left)


def _put_back_q(claims: list[dict[str, Any]], since: datetime) -> str:
    """.qetl.retention.put_back over `claims`, given to q as JSON in a q string."""
    names = ("table", "partition", "source_version", "range_from", "range_to", "run_id")
    text = json.dumps([{n: str(c.get(n) or "") for n in names} for c in claims])
    text = text.replace("\\", "\\\\").replace('"', '\\"')
    return (
        f'{{[ds;d] t:.j.k "{text}"; ([] ok:.qetl.retention.put_back[([] dataset:`$t`table; '
        "partition:`$t`partition; source_version:`$t`source_version; "
        'range_from:"P"$t`range_from; range_to:"P"$t`range_to; run_id:"G"$t`run_id);'
        f"{since:%Y.%m.%dD%H:%M:%S.%f}])}}"
    )
