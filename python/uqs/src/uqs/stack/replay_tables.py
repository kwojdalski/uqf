"""Which tables a `uqs data replay` empties: the ones its log holds, and no other.

TorQ's `tablelist` defaults to `all`, and under it `cleanhdb` (tickerlogreplay.q) removes
the day's WHOLE partition: every table a backfill or another writer put there too, which
nothing in the log brings back. So a day the HDB already holds is always replayed with a
`tablelist`, the tables that have rows in the log's messages. A table stpmeta lists is not
enough: a plant opens a log for every table it knows, a backfilled one included.

TorQ deletes first and reads the logs second, so whatever it would die on after the delete
is refused here, before it starts: a name the log or the schema does not have (its
partition was gone, and then the run stopped on the name), a torn or missing log file
(`-11!` throws at the tear, before any row is saved), a gzipped log off Linux.

A table that has log rows AND rows a backfill published loses the backfill's: they are not
in the log. etl_coverage says which those are, so such a table is refused until it is
named (`--replace-backfilled`), and its claims over the day are withdrawn before the
replay starts, so that `uqs job backfill` plans them again.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from collections.abc import Callable, Iterable
from dataclasses import replace
from pathlib import Path
from typing import Any

from uqs.interpreter import q_interpreter
from uqs.logger import get_logger
from uqs.model import load_plan_q
from uqs.model.declarations import read_declarations
from uqs.paths import UqsError, UqsPaths, UqsUsageError
from uqs.stack import attach_state, rerun, runs
from uqs.stack.attach_config_check import CONFIG_FILE
from uqs.stack.backfill_status import STATE_SUBDIR
from uqs.stack.env import with_interpreter
from uqs.stack.replay_plan import ReplayPlan

log = get_logger()

#: (state directory, ledger run) -> what the run recorded of its writer, or None.
WriterOf = Callable[[Path, dict[str, Any]], dict[str, Any] | None]

#: Reads a day's logs as tickerlogreplay.q would: the files stpmeta names, by the last part
#: of each name (a copied directory replays too), dated by the name. One file is read no
#: further than the first row of its last table, after -11!'s own check of the whole file.
#: Words: log directory, scratch directory, schema file, the tables asked for or "-".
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
  .probe.left:$[count .probe.want; tbls inter .probe.want; tbls];
  e:@[-11!;f;{x}];
  $[(not 10h=type e) or e~"uqs_all_seen"; ""; "cannot be replayed: ",e]};
.probe.said:.probe.read'[key .probe.files;value .probe.files];
.probe.names:string key .probe.files;
.probe.days:distinct {"D"$-6_-14#x} each .probe.names;
-1 "OK ",.j.j `days`listed`held`schema`bad!(string .probe.days; string .probe.listed;
  string distinct .probe.held; string .probe.schema;
  {x," ",y}'[.probe.names;.probe.said] where 0<count each .probe.said);
exit 0
"""


#: Tables TorQ itself defines in every process, tpreplay1 included, so no schema file has to.
_TORQ_TABLES = frozenset({"heartbeat", "logmsg"})


def _probe(paths: UqsPaths, plan: ReplayPlan, named: tuple[str, ...]) -> dict[str, list[str]]:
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
        words = [str(plan.log_dir), tmp, str(plan.schema_file), ",".join(named) or "-"]
        done = subprocess.run(  # noqa: S603 - argv, never a shell
            [str(q), str(script), "-q", *words],
            cwd=paths.repo_root, env=env, stdin=subprocess.DEVNULL,
            capture_output=True, text=True, errors="replace",
        )  # fmt: skip
    said = [ln for ln in done.stdout.split("\n") if ln.startswith(("OK ", "ERR "))]
    if not said or said[-1].startswith("ERR "):
        why = said[-1][4:] if said else (done.stdout + done.stderr).strip()[:300]
        raise UqsError(f"cannot tell which tables the log holds, so nothing is replayed: {why}")
    return json.loads(said[-1][3:])


def _holds_day(hdb_dir: Path, day: str) -> bool:
    """Whether the HDB has a partition for `day`, in its root or a par.txt segment."""
    par = hdb_dir / "par.txt"
    lines = par.read_text().split("\n") if par.is_file() else []
    segments = [hdb_dir / ln.strip() for ln in lines if ln.strip()]
    return any((root / day).exists() for root in [hdb_dir, *segments])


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
    if len(found["days"]) != 1 or not found["days"][0]:
        raise UqsError(f"{here} holds files of more than one day, or of none its names tell")
    day = found["days"][0]
    settled = replace(
        plan,
        tables=named or tuple(sorted(held)),
        named=bool(named),
        day=day,
        day_in_hdb=_holds_day(plan.hdb_dir, day),
    )
    claims = _claims(paths, settled)
    confirmed = set(replace_backfilled)
    if stray := confirmed - set(settled.tables):
        raise UqsUsageError(
            f"--replace-backfilled {_listed(stray)}: not a table this replay writes "
            f"({_listed(settled.tables)})"
        )
    if unconfirmed := {c["table"] for c in claims} - confirmed:
        flags = " ".join(f"--replace-backfilled {t}" for t in sorted(unconfirmed))
        raise UqsError(
            f"{_listed(unconfirmed)} holds rows for {day} that a backfill published "
            f"(etl_coverage claims them), and a replay deletes the table's day: rows that are "
            f"not in the log are lost until they are backfilled again. {flags} accepts that, "
            "withdraws the claims and says how to refill them; --table replays the others"
        )
    return replace(settled, claims=tuple(claims), refills=refills(paths, claims, writer_of))


def _attachment(ledger: Path) -> str | None:
    """The attachment an attached destination's state directory belongs to; None for a
    runtime's own status directory."""
    return ledger.name.rpartition("-")[0] if ledger.parent.name == STATE_SUBDIR else None


def _pins(state: Path, here: Path) -> bool | None:
    """Whether the attachment of `state` pins the HDB `here` on this machine - where the attached
    data commands look for it (attach/hdb_where.ssh_destination); None when its configuration
    is gone or names no HDB."""
    from uqs.stack.replay_hdb import _local  # noqa: PLC0415,PLC2701 - replay_hdb imports replay

    try:
        folder = attach_state.directory(str(_attachment(state)))
        config = json.loads((folder / CONFIG_FILE).read_text())
        pinned = config["storage"]["hdb_dir"]
        stack = config["stack"]
        at = str(stack.get("ssh") or stack["host"]).rpartition("@")[2]
    except UqsError, OSError, ValueError, KeyError, TypeError, AttributeError:
        return None
    if not pinned:
        return None
    return _local(at) and Path(pinned).resolve() == here


def _ledgers(paths: UqsPaths, hdb_dir: Path) -> tuple[list[Path], list[Path]]:
    """The status directories whose etl_coverage describes `hdb_dir` - this runtime's for its own
    HDB, else the one beside the database, where a runtime keeps it, and that of each attachment
    pinning it - and the attached ones that cannot be told to be another HDB's."""
    own = list(dict.fromkeys([runs.status_dir(paths), runs.recorded_status_dir(paths)]))
    here = hdb_dir.resolve()
    ours = own if here == paths.hdb_dir.resolve() else [hdb_dir.parent / "status"]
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


def _ledger_q(paths: UqsPaths, plan: ReplayPlan, ledger: Path, expr: str) -> list[dict]:
    """`expr` over `ledger`, given (tables; day). The names reach q as symbols: replay_flags
    holds them to TorQ's own safe characters.

    @raise UqsError naming the ledger's file when it cannot be read"""
    names = "".join(f"`{t}" for t in plan.tables)
    plan.flags()  # refuses a character that would not be a symbol below
    return runs.query(
        paths, f"{expr}[(),{names};{plan.day}]", directory=ledger, attach=False, loads=(),
        lines=load_plan_q.selected_tree(()), what=f"the coverage ledger {ledger / 'etl_coverage'}",
    )  # fmt: skip


def _claims(paths: UqsPaths, plan: ReplayPlan) -> list[dict[str, Any]]:
    """The coverage claims over the rows this replay deletes; none on a day the HDB lacks."""
    if not plan.day_in_hdb:
        return []
    ours, unknown = _ledgers(paths, plan.hdb_dir)
    for ledger in unknown:
        try:
            says = _ledger_q(paths, plan, ledger, ".qetl.retention.claims_on") and "claims rows"
        except UqsError as exc:  # no one may ever repair it, and it may be of another HDB
            says = f"cannot be read ({str(exc).splitlines()[:2][-1]}) and may claim rows"
        if says:
            log.warning(
                "{} {} of these tables for {}, and the attachment it belongs to is gone, so "
                "whether they are in {} cannot be told: any that are will be deleted",
                ledger / "etl_coverage", says, plan.day, plan.hdb_dir,
            )  # fmt: skip
    return [
        {"table": c.pop("dataset"), **c, "ledger": str(ledger)}
        for ledger in ours
        for c in _ledger_q(paths, plan, ledger, ".qetl.retention.claims_on")
    ]


def _refill(paths: UqsPaths, claim: dict[str, Any], writer_of: WriterOf) -> str | None:
    """The backfill that puts a withdrawn claim's rows back: its own run's, repeated (coverage
    skips the windows it still has), else the one worker that fills the table. An attached
    stack's names the attachment, and the writer it went through, or it would fill this
    runtime's own HDB."""
    ledger = Path(claim["ledger"])
    attach = _attachment(ledger)
    ran, facts = (
        runs.show(paths, claim["run_id"], directory=ledger) if _attributed(claim) else ([], [])
    )
    writer = writer_of(ledger, ran[0]) if ran and attach else None
    if ran and (command := rerun.rerun_command(ran[0], attach, writer, facts)):
        return command
    workers = [d.name for d in read_declarations(paths.repo_root) if d.dataset == claim["table"]]
    if len(workers) != 1:
        return None
    return rerun.rerun_command({**claim, "worker": workers[0]}, attach)


def _slice(claim: dict[str, Any]) -> str:
    """The partition of its dataset a claim is for, if the dataset has any."""
    return f" partition {claim['partition']}" if claim["partition"] else ""


def _attributed(claim: dict[str, Any]) -> bool:
    """Whether a claim names the run that made it: what a cut leaves of one has q's null guid."""
    return bool(str(claim["run_id"] or "").strip("0-"))


def refills(
    paths: UqsPaths,
    claims: Iterable[dict[str, Any]],
    writer_of: WriterOf = lambda ledger, run: None,
) -> tuple[str, ...]:
    """What puts back the backfilled rows behind `claims`, a command each where one is known.
    A run is asked for once, however many windows it claimed."""
    by_run: dict[object, dict[str, Any]] = {}
    for i, c in enumerate(claims):
        by_run.setdefault((c["table"], c["run_id"] if _attributed(c) else i), c)
    said = [
        _refill(paths, c, writer_of)
        or f"backfill {c['table']}{_slice(c)} for [{c['range_from']}, {c['range_to']}) "
        f"at source version {runs.untagged(str(c['source_version']))}"
        for c in by_run.values()
    ]
    return tuple(dict.fromkeys(said))


def withdraw(paths: UqsPaths, plan: ReplayPlan) -> None:
    """Withdraw the claims `plan` was confirmed over, before tpreplay1 deletes their rows: a
    run stopped in between leaves rows nothing claims, never a claim over nothing. Called
    with the root held, so what the plan read is read again first, and a difference refuses."""
    assert plan.day is not None
    if _holds_day(plan.hdb_dir, plan.day) != plan.day_in_hdb:
        raise UqsError(f"{plan.hdb_dir} gained or lost its {plan.day} partition since the plan")
    if _claims(paths, plan) != list(plan.claims):
        raise UqsError(
            "a backfill recorded coverage of these tables since the plan was made - "
            "nothing was replayed; run this again"
        )
    for ledger in dict.fromkeys(c["ledger"] for c in plan.claims):
        _ledger_q(
            paths, plan, Path(ledger),
            "{[ds;d] ([] n:.qetl.retention.withdraw_on[;d] each ds)}",
        )  # fmt: skip
