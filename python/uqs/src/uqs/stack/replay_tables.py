"""Which tables a `uqs data replay` empties: the ones its log holds, and no other.

TorQ's `tablelist` defaults to `all`, and under it `cleanhdb` (tickerlogreplay.q) removes
the day's WHOLE partition: every table a backfill or another writer put there too, which
nothing in the log brings back. So a day the HDB already holds is always replayed with a
`tablelist`, the tables that have rows in the log's messages. A table stpmeta lists is not
enough: a plant opens a log for every table it knows, a backfilled one included.

TorQ deletes first and reads the logs second, so whatever it would die on after the delete
is refused here, before it starts: a name the log or the schema does not have (its
partition was gone, and then the run stopped on the name), a torn or missing log file
(`-11!` throws at the tear, before any row is saved), a gzipped log off Linux, rows logged
under other columns than the schema's (stack/replay_schema.py).

A table that has log rows AND rows a backfill published loses the backfill's: they are not
in the log. etl_coverage says which those are, so such a table is refused until it is
named (`--replace-backfilled`), and its claims over the day are withdrawn before the
replay starts, so that `uqs job backfill` plans them again.

A day the HDB lacks, or a table of it - an end of day that never was (left_over.py), an older
HDB put back beside a newer ledger - may be claimed too. Its rows are gone already, so nothing is
asked, but the replay writes every schema table the day lacks, empty at least, and from then on
nothing shows that they are missing: those claims are withdrawn as well, and the refill said.
"""

from __future__ import annotations

import json
import re
from collections.abc import Iterable
from dataclasses import replace
from pathlib import Path
from typing import TYPE_CHECKING, Any

from uqs.logger import get_logger
from uqs.model import load_plan_q
from uqs.paths import UqsError, UqsPaths, UqsUsageError, same_tree
from uqs.stack import attach_state, hdb_shape, left_over, runs
from uqs.stack.attach_config_check import CONFIG_FILE
from uqs.stack.backfill_status import STATE_SUBDIR
from uqs.stack.replay_plan import ReplayPlan
from uqs.stack.replay_probe import probe, shown
from uqs.stack.replay_refills import WriterOf, attachment_of, refills, standing
from uqs.stack.replay_schema import require_logged_columns

if TYPE_CHECKING:
    from uqs.stack.coverage_loss import Emptied

log = get_logger()

#: What reaches q as a table name.
TABLE_NAME = re.compile(r"[A-Za-z][A-Za-z0-9_.]*")

#: Tables TorQ itself defines in every process, tpreplay1 included, so no schema file has to.
_TORQ_TABLES = frozenset({"heartbeat", "logmsg"})


def _holds_day(hdb_dir: Path, day: str) -> bool:
    """Whether the HDB has a partition for `day`."""
    return any((root / day).exists() for root in hdb_shape.roots(hdb_dir))


def _require_one_segment(plan: ReplayPlan, day: str, seg: list[Any]) -> None:
    """Refuse a segmented HDB in which the replayed day would end up in two segments: TorQ
    writes only where .Q.par puts it, and q maps a day from every segment that has one, so
    its old rows stay and a table missing from either copy fails every query.

    `seg` is PROBE_Q's: the day's directory by .Q.par, and those there are of it, each with
    its tables that have rows. A day already in both is replayed when the other copy holds no
    row of the tables: that leaves nothing worse than it was.

    @raise UqsError naming the segment and the way out"""
    if not seg:
        return
    par = plan.hdb_dir / "par.txt"
    aim = (plan.hdb_dir / seg[0]).resolve()
    if aim.parent not in {root.resolve() for root in hdb_shape.roots(plan.hdb_dir)[1:]}:
        why = (
            f"{par} holds a blank line, which q counts as a segment, and {day} would be written "
            f"into {aim.parent} for it - remove the line first (a day q then assigns to another "
            "segment is refused, naming where it belongs)"
        )
        raise UqsError(shown(why))
    copies = {Path(at).resolve(): tables for at, tables in seg[1]}
    for at, tables in copies.items():
        if at == aim:
            continue
        both = set(tables) & set(plan.tables)
        if aim not in copies:
            why = (
                f"{day} is in {at.parent}, but a replay writes it into {aim.parent}, where "
                f"{par} puts it now (a segment added or moved in it reassigns days), and the "
                f"day would be in both. With nothing using the HDB, move {at} to {aim}, then "
                "replay"
            )
        elif both:
            why = (
                f"{day} is in two segments of {par}, and a replay empties only the copy in "
                f"{aim.parent}: the rows of {_listed(both)} in {at.parent} would stay beside "
                f"the log's. Merge {at} into {aim} first, or replay other tables with --table"
            )
        else:
            continue
        raise UqsError(shown(why))


def _listed(names: Iterable[str]) -> str:
    return ", ".join(sorted(names)) or "none"


def settle(
    paths: UqsPaths,
    plan: ReplayPlan,
    *,
    replace_backfilled: Iterable[str] = (),
    writer_of: WriterOf = lambda ledger, run: None,
) -> ReplayPlan:
    """`plan` with the tables it will empty, the day it writes and the coverage it withdraws.
    `writer_of` tells the receiver an attached run wrote through (attach.backfill_remote's,
    which this layer may not import), for its refill.

    @raise UqsUsageError for a named table the log holds no row of, or the schema lacks
    @raise UqsError when what the log holds cannot be told, or a table holds rows a
      backfill published and `replace_backfilled` does not name it"""
    from uqs.stack import coverage_loss  # noqa: PLC0415 - it imports this module

    named = plan.tables
    found = probe(paths, plan, named)
    held, schema = set(found["held"]), set(found["schema"]) | _TORQ_TABLES
    here = f"the log {plan.log_dir}"
    if absent := [t for t in named if t not in found["listed"]]:
        raise UqsUsageError(
            f"{here} has no table {_listed(absent)} (it lists: {_listed(found['listed'])}) - "
            "nothing was replayed"
        )
    if bad := found["bad"]:
        raise UqsError(
            f"{here} cannot be replayed whole, and TorQ empties a table before it reads its "
            f"log: {'; '.join(bad)}. Leave out the tables of those files with --table, or "
            "repair the log first (docs/guides/when-it-breaks.md, a day never reached the HDB)"
        )
    if empty := [t for t in named if t not in held]:
        raise UqsUsageError(
            f"{here} holds no row of {_listed(empty)}, so replaying it would only empty it - "
            f"nothing was replayed (with rows: {_listed(held)})"
        )
    if not held:
        if found["days"] and (left_over.wdb_dir(paths) / found["days"][0]).is_dir():
            return replace(plan, day=found["days"][0], day_in_hdb=False)  # only its copy to clear
        raise UqsError(f"{here} holds no rows, so there is nothing to replay")
    if unknown := held - schema:
        raise UqsUsageError(
            f"the schema file {plan.schema_file} does not define {_listed(unknown)}, which "
            f"{here} holds - name the tables to replay with --table, or its --schema-file"
        )
    require_logged_columns(here, plan.schema_file, found["shapes"])
    if len(found["days"]) != 1 or not found["days"][0]:
        raise UqsError(f"{here} holds files of more than one day, or of none its names tell")
    day = found["days"][0]
    settled = replace(
        plan,
        tables=named or tuple(sorted(held)),
        named=bool(named),
        day=day,
        day_in_hdb=_holds_day(plan.hdb_dir, day),
        # as a clean: a ledger that may be another HDB's too is left as it is, and named
        leaving=tuple(coverage_loss._shared(paths, plan.hdb_dir)),  # noqa: SLF001
        absent=_absent(plan.hdb_dir, day, found["schema"]),
    )
    if not settled.day_in_hdb:  # nothing is deleted: an unreadable ledger is named, and no bar
        settled = replace(settled, leaving=(*settled.leaving, *_unreadable(paths, settled)))
    _require_one_segment(settled, day, found["seg"])
    claims = _claims(paths, settled)
    left = coverage_loss.elsewhere(paths, settled, writer_of)
    confirmed = set(replace_backfilled)
    if stray := confirmed - set(settled.tables):
        raise UqsUsageError(
            f"--replace-backfilled {_listed(stray)}: not a table this replay writes "
            f"({_listed(settled.tables)})"
        )
    unread = any(not t for t, _ in left)  # it may claim rows of any of them
    told_of = set(settled.tables) if unread else {t for t, _ in left}
    gone = {t for _, t in settled.absent}  # no row of theirs is there to lose
    if unconfirmed := ({c["table"] for c in claims} | told_of) - confirmed - gone:
        notes = "".join(f". {x}" for _, x in left if "_refill" not in x)
        flags = " ".join(f"--replace-backfilled {t}" for t in sorted(unconfirmed))
        raise UqsError(
            f"{_listed(unconfirmed)} {'may hold' if unread else 'holds'} rows for {day} that a "
            "backfill published (etl_coverage claims them), and a replay deletes the table's day: "
            f"rows that are not in the log are lost until they are backfilled again. {flags} "
            "accepts that, "
            f"{'withdraws the claims and says how to refill them; ' if claims else ''}"
            f"{'' if unread else '--table replays the others'}{notes}"
        )
    told = {
        t: refills(paths, [c for c in claims if c["table"] == t], [day], writer_of)
        for t in dict.fromkeys(c["table"] for c in claims)
    }
    return replace(
        settled,
        claims=tuple(claims),
        left=tuple(left),
        refills=tuple(c for commands, _ in told.values() for c in commands),
        by_hand=(*(h for _, hs in told.values() for h in hs), *(said for _, said in left)),
        told=tuple(
            (t, x) for t, (cs, hs) in told.items() for x in (*map("refill: {}".format, cs), *hs)
        ),
    )


def _absent(hdb_dir: Path, day: str, schema: Iterable[str]) -> frozenset[tuple[str, str]]:
    """The tables of the schema the HDB does not hold for `day`."""
    roots = hdb_shape.roots(hdb_dir)
    return frozenset(
        (day, t) for t in schema if not any((root / day / t / ".d").exists() for root in roots)
    )


def _unreadable(paths: UqsPaths, plan: ReplayPlan) -> list[Path]:
    """The ledgers of the HDB whose claims over `plan` cannot be read, but those it leaves."""
    out = []
    for ledger in (d for d in _ledgers(paths, plan.hdb_dir)[0] if d not in plan.leaving):
        try:
            _claimed(paths, plan, ledger)
        except UqsError:
            out.append(ledger)
    return out


def _pins(state: Path, here: Path) -> bool | None:
    """Whether the attachment of `state` pins the HDB `here` on this machine - where the attached
    data commands look for it (attach/hdb_where.ssh_destination); None when its configuration
    is gone or names no HDB."""
    from uqs.stack.replay_hdb import _local  # noqa: PLC0415,PLC2701 - replay_hdb imports replay

    try:
        folder = attach_state.directory(str(attachment_of(state)))
        config = json.loads((folder / CONFIG_FILE).read_text())
        pinned = config["storage"]["hdb_dir"]
        stack = config["stack"]
        at = str(stack.get("ssh") or stack["host"]).rpartition("@")[2]
    except UqsError, OSError, ValueError, KeyError, TypeError, AttributeError:
        return None
    if not pinned:
        return None
    return _local(at) and same_tree(Path(pinned), here)


def _ledgers(paths: UqsPaths, hdb_dir: Path) -> tuple[list[Path], list[Path]]:
    """The status directories whose etl_coverage describes `hdb_dir` - this runtime's for its own
    HDB, else the one beside the database, where a runtime keeps it, and that of each attachment
    pinning it - and the attached ones that cannot be told to be another HDB's."""
    own = [runs.status_dir(paths), runs.recorded_status_dir(paths)]
    if same_tree(*own):
        own.pop()
    here = hdb_dir.resolve()
    ours = own if same_tree(hdb_dir, paths.hdb_dir) else [hdb_dir.parent / "status"]
    unknown = []
    for state in (s for d in own for s in sorted((d / STATE_SUBDIR).glob("*-*"))):
        pins = _pins(state, here)
        if pins is None:
            unknown.append(state)
        elif pins:
            ours.append(state)

    def kept(dirs: list[Path]) -> list[Path]:
        return [d for d in dirs if (d / "etl_coverage").exists()]

    return kept(ours), kept(unknown)


def _ledger_q(paths: UqsPaths, plan: ReplayPlan | Emptied, ledger: Path, expr: str) -> list[dict]:
    """`expr` over `ledger`, given (tables; days). The names reach q as symbols.

    @raise UqsError naming the ledger's file when it cannot be read"""
    if odd := [t for t in plan.over if not TABLE_NAME.fullmatch(t)]:
        raise UqsError(f"no table can be called {_listed(odd)} - {plan.undone}")
    names = "".join(f"`{t}" for t in plan.over)
    return runs.query(
        paths, f"{expr}[(),{names};(),{' '.join(plan.days)}]",
        directory=ledger, attach=False, loads=(),
        lines=load_plan_q.selected_tree(()), what=f"the coverage ledger {ledger / 'etl_coverage'}",
    )  # fmt: skip


def _claimed(paths: UqsPaths, plan: ReplayPlan | Emptied, ledger: Path) -> list[dict[str, Any]]:
    """The claims of `ledger` over the rows `plan` is about. Of a table a replay finds gone, those
    that say they held rows: a window that held none is as well claimed as ever."""
    found = _ledger_q(paths, plan, ledger, ".qetl.retention.claims_on")
    gone = {t for _, t in plan.absent} if isinstance(plan, ReplayPlan) else set()
    if not any(c["dataset"] in gone for c in found):
        return found
    key = ("dataset", "partition", "source_version", "range_from", "range_to")
    held = {tuple(str(c[k]) for k in key) for c in standing(paths, ledger, "rows_published<>0")}
    return [c for c in found if c["dataset"] not in gone or tuple(str(c[k]) for k in key) in held]


def _claims(paths: UqsPaths, plan: ReplayPlan | Emptied) -> list[dict[str, Any]]:
    """The coverage claims over the rows that go; none on a day the HDB lacks."""
    if not any(map(plan.holds, plan.days)) and not plan.absent:
        return []
    ours, unknown = _ledgers(paths, plan.hdb_dir)
    for ledger in (u for u in unknown if u not in plan.leaving):
        try:
            says = _ledger_q(paths, plan, ledger, ".qetl.retention.claims_on") and "claims rows"
        except UqsError as exc:  # no one may ever repair it, and it may be of another HDB
            says = f"cannot be read ({str(exc).splitlines()[:2][-1]}) and may claim rows"
        if says:
            log.warning(
                "{} {} of these tables for {}, and the attachment it belongs to is gone, so "
                "whether they are in {} cannot be told: any that are will be deleted",
                ledger / "etl_coverage", says, ", ".join(plan.days), plan.hdb_dir,
            )  # fmt: skip
    return [
        {"table": c.pop("dataset"), **c, "ledger": str(ledger)}
        for ledger in ours
        if ledger not in plan.leaving
        for c in _claimed(paths, plan, ledger)
    ]
