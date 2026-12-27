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
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
import tempfile
from collections.abc import Iterable
from dataclasses import replace
from pathlib import Path
from typing import TYPE_CHECKING, Any

from uqs.interpreter import q_interpreter
from uqs.logger import get_logger
from uqs.model import load_plan_q
from uqs.paths import UqsError, UqsPaths, UqsUsageError, same_tree
from uqs.stack import attach_state, runs
from uqs.stack.attach_config_check import CONFIG_FILE
from uqs.stack.backfill_status import STATE_SUBDIR
from uqs.stack.env import with_interpreter
from uqs.stack.replay_plan import ReplayPlan
from uqs.stack.replay_refills import WriterOf, attachment_of, refills
from uqs.stack.replay_schema import LOG_SCHEMA_Q, require_logged_columns

if TYPE_CHECKING:
    from uqs.stack.coverage_loss import Emptied

log = get_logger()

#: What reaches q as a table name.
TABLE_NAME = re.compile(r"[A-Za-z][A-Za-z0-9_.]*")

#: Reads a day's logs as tickerlogreplay.q would: the files stpmeta names, by the last part
#: of each name (a copied directory replays too), dated by the name. One file is read no
#: further than the first row of its last table, after -11!'s own check of the whole file.
#: Words: log directory, scratch directory, schema file, the tables asked for or "-", HDB root,
#: and the q that compares columns.
#: Of a segmented HDB (par.txt) it says where the replay would write the day, by q's own
#: .Q.par (KDB-X's names a relative segment against the working directory, so it stands in
#: the root), and which segments hold the day already, with the tables that have rows there.
_PROBE_Q = r"""
.probe.fail:{-1 "ERR ",ssr[x;"\n";" "]; exit 0};
.probe.dir:hsym `$.z.x 0;
.probe.want:$[(enlist "-")~.z.x 3; `symbol$(); `$"," vs .z.x 3];
@[system;"l ",.z.x 2;{.probe.fail "the schema file ",(.z.x 2)," does not load: ",x}];
.probe.schema:tables[];
.probe.gz:(`$"stpmeta.gz") in key .probe.dir;
/ "&& true": q adds a redirect of its own to the end of a system command
.probe.plain:{[f] if[not .probe.gz; :f]; to:(.z.x 1),"/log";
  system "gunzip -c '",(1_string f),".gz' > '",to,"' && true"; hsym `$to};
.probe.meta:@[{get .probe.plain .Q.dd[.probe.dir;`stpmeta]};::;
  {.probe.fail (.z.x 0)," has no readable stpmeta, so what its logs hold is not known: ",x}];
if[not all `logname`tbls in cols .probe.meta;
  .probe.fail (.z.x 0),"/stpmeta names no logs or tables"];
.probe.files:{distinct raze {(),x} each x} each .probe.meta[`tbls]
  group last each ` vs' .probe.meta`logname;
.probe.listed:distinct raze value .probe.files;
if[count .probe.want;
  .probe.files:(where 0<count each .probe.files inter\: .probe.want)#.probe.files];
system "l ",.z.x 5;
/ how each recorded shape of a log that has rows of a table differs from the schema file's;
/ null for a log that recorded none
.probe.shape:{[nm;t] if[not t in .probe.schema; :()];
  m:select from .probe.meta where nm=last each ` vs' logname, t in/: tbls;
  if[not `schema in cols m; :enlist (string t;::)];
  {[t;s] if[not 99h=type s; :(string t;::)]; if[not t in key s; :(string t;::)];
    (string t;.qtorq.logshape.differs[s t;value t])}[t] each m`schema};
.probe.shapes:();
.probe.held:`symbol$(); .probe.bad:();
.probe.left:`symbol$();
upd:{[t;x] if[t in .probe.left; if[0<$[98h=type x; count x; count first x];
  .probe.held,:t; .probe.left:.probe.left except t; if[0=count .probe.left; '"uqs_all_seen"]]]};
uqf_schema:{[t;nm;ty]};
.probe.read:{[nm;tbls] f:.Q.dd[.probe.dir;nm];
  if[()~key $[.probe.gz; `$string[f],".gz"; f]; :"is missing"];
  f:@[.probe.plain;f;{x}]; if[10h=type f; :"cannot be unzipped: ",f];
  c:@[-11!;(-2;f);{x}];
  if[10h=type c; :"cannot be read: ",c];
  if[1<count c; :"is torn after its first ",string[first c]," messages"];
  .probe.left:look:$[count .probe.want; tbls inter .probe.want; tbls];
  e:@[-11!;f;{x}];
  .probe.shapes,:raze .probe.shape[nm] each look except .probe.left;
  $[(not 10h=type e) or e~"uqs_all_seen"; ""; "cannot be replayed: ",e]};
.probe.said:.probe.read'[key .probe.files;value .probe.files];
.probe.names:string key .probe.files;
.probe.days:distinct {"D"$-6_-14#x} each .probe.names;
.probe.rows:{[day;t] @[{0<count get x};` sv day,t,`;1b]};
.probe.at:{[d;seg] day:` sv (hsym `$$["/"=first seg; seg; (.z.x 4),"/",seg]),`$string d; k:key day;
  $[()~k; (); enlist (1_string day; string k where .probe.rows[day] each k)]};
.probe.seg:$[(1<>count .probe.days) or ()~key .probe.par:hsym `$(.z.x 4),"/par.txt"; ();
  [system "cd ",.z.x 4; .probe.d:first .probe.days;
   (1_string first ` vs .Q.par[hsym `$.z.x 4;.probe.d;`t];
    raze .probe.at[.probe.d] each l where 0<count each l:trim each read0 .probe.par)]];
-1 "OK ",.j.j `days`listed`held`shapes`schema`seg`bad!(string .probe.days; string .probe.listed;
  string distinct .probe.held; distinct .probe.shapes; string .probe.schema; .probe.seg;
  {x," ",y}'[.probe.names;.probe.said] where 0<count each .probe.said);
exit 0
"""


#: Tables TorQ itself defines in every process, tpreplay1 included, so no schema file has to.
_TORQ_TABLES = frozenset({"heartbeat", "logmsg"})


def _shown(text: str) -> str:
    """`text` as it can be printed: a byte of a path that is not UTF-8, kept until here so the
    path is still the one on disk, shown as the replacement character."""
    return text.encode("utf-8", "surrogateescape").decode("utf-8", "replace")


def _probe(paths: UqsPaths, plan: ReplayPlan, named: tuple[str, ...]) -> dict[str, list[Any]]:
    """What the log of `plan` holds, as _PROBE_Q answers it."""
    if (plan.log_dir / "stpmeta.gz").exists() and not sys.platform.startswith("linux"):
        raise UqsError(
            f"{plan.log_dir} is gzipped, and TorQ replays a gzipped log on Linux only - "
            "gunzip its files first"
        )
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("no q interpreter to read what the log holds - set QCMD")
    with tempfile.TemporaryDirectory() as tmp:
        script = Path(tmp) / "probe.q"
        script.write_text(_PROBE_Q)
        words = [
            str(plan.log_dir), tmp, str(plan.schema_file), ",".join(named) or "-",
            str(plan.hdb_dir.absolute()), str(paths.scripts_dir / "processes" / LOG_SCHEMA_Q),
        ]  # fmt: skip
        done = subprocess.run(  # noqa: S603 - argv, never a shell
            [str(q), str(script), "-q", *words],
            cwd=paths.repo_root, env=env, stdin=subprocess.DEVNULL,
            capture_output=True, text=True, errors="surrogateescape",
        )  # fmt: skip
    said = [ln for ln in done.stdout.split("\n") if ln.startswith(("OK ", "ERR "))]
    if not said or said[-1].startswith("ERR "):
        why = said[-1][4:] if said else (done.stdout + done.stderr).strip()[:300]
        raise UqsError(
            f"cannot tell which tables the log holds, so nothing is replayed: {_shown(why)}"
        )
    return json.loads(said[-1][3:])


def _roots(hdb_dir: Path) -> list[Path]:
    """Where the HDB's partitions may lie: its root and its par.txt segments."""
    par = hdb_dir / "par.txt"
    lines = par.read_text(errors="surrogateescape").split("\n") if par.is_file() else []
    return [hdb_dir, *(hdb_dir / ln.strip() for ln in lines if ln.strip())]


def _holds_day(hdb_dir: Path, day: str) -> bool:
    """Whether the HDB has a partition for `day`."""
    return any((root / day).exists() for root in _roots(hdb_dir))


def _require_one_segment(plan: ReplayPlan, day: str, seg: list[Any]) -> None:
    """Refuse a segmented HDB in which the replayed day would end up in two segments: TorQ
    writes only where .Q.par puts it, and q maps a day from every segment that has one, so
    its old rows stay and a table missing from either copy fails every query.

    `seg` is _PROBE_Q's: the day's directory by .Q.par, and those there are of it, each with
    its tables that have rows. A day already in both is replayed when the other copy holds no
    row of the tables: that leaves nothing worse than it was.

    @raise UqsError naming the segment and the way out"""
    if not seg:
        return
    par = plan.hdb_dir / "par.txt"
    aim = (plan.hdb_dir / seg[0]).resolve()
    if aim.parent not in {root.resolve() for root in _roots(plan.hdb_dir)[1:]}:
        why = (
            f"{par} holds a blank line, which q counts as a segment, and {day} would be written "
            f"into {aim.parent} for it - remove the line first (a day q then assigns to another "
            "segment is refused, naming where it belongs)"
        )
        raise UqsError(_shown(why))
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
        raise UqsError(_shown(why))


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
    found = _probe(paths, plan, named)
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
            "repair a copy of the directory and give it as --tplogdir"
        )
    if empty := [t for t in named if t not in held]:
        raise UqsUsageError(
            f"{here} holds no row of {_listed(empty)}, so replaying it would only empty it - "
            f"nothing was replayed (with rows: {_listed(held)})"
        )
    if not held:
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
    )
    _require_one_segment(settled, day, found["seg"])
    claims = _claims(paths, settled)
    left = coverage_loss.elsewhere(paths, settled, writer_of) if settled.day_in_hdb else []
    confirmed = set(replace_backfilled)
    if stray := confirmed - set(settled.tables):
        raise UqsUsageError(
            f"--replace-backfilled {_listed(stray)}: not a table this replay writes "
            f"({_listed(settled.tables)})"
        )
    unread = any(not t for t, _ in left)  # it may claim rows of any of them
    told_of = set(settled.tables) if unread else {t for t, _ in left}
    if unconfirmed := ({c["table"] for c in claims} | told_of) - confirmed:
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
    if odd := [t for t in plan.tables if not TABLE_NAME.fullmatch(t)]:
        raise UqsError(f"no table can be called {_listed(odd)} - {plan.undone}")
    names = "".join(f"`{t}" for t in plan.tables)
    return runs.query(
        paths, f"{expr}[(),{names};(),{' '.join(plan.days)}]",
        directory=ledger, attach=False, loads=(),
        lines=load_plan_q.selected_tree(()), what=f"the coverage ledger {ledger / 'etl_coverage'}",
    )  # fmt: skip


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
        for c in _ledger_q(paths, plan, ledger, ".qetl.retention.claims_on")
    ]
