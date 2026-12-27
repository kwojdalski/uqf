"""What a tickerplant's log of a day holds, asked of q before `uqs data replay` empties a table
(stack/replay_tables.py)."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack.env import with_interpreter
from uqs.stack.replay_plan import ReplayPlan
from uqs.stack.replay_schema import LOG_SCHEMA_Q

#: Reads a day's logs as tickerlogreplay.q would: the files stpmeta names, by the last part
#: of each name (a copied directory replays too), dated by the name. One file is read no
#: further than the first row of its last table, after -11!'s own check of the whole file.
#: Words: log directory, scratch directory, schema file, the tables asked for or "-", HDB root,
#: and the q that compares columns.
#: Of a segmented HDB (par.txt) it says where the replay would write the day, by q's own
#: .Q.par (KDB-X's names a relative segment against the working directory, so it stands in
#: the root), and which segments hold the day already, with the tables that have rows there.
PROBE_Q = r"""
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


def shown(text: str) -> str:
    """`text` as it can be printed: a byte of a path that is not UTF-8, kept until here so the
    path is still the one on disk, shown as the replacement character."""
    return text.encode("utf-8", "surrogateescape").decode("utf-8", "replace")


def probe(paths: UqsPaths, plan: ReplayPlan, named: tuple[str, ...]) -> dict[str, list[Any]]:
    """What the log of `plan` holds, as PROBE_Q answers it."""
    if (plan.log_dir / "stpmeta.gz").exists() and not sys.platform.startswith("linux"):
        raise UqsError(
            f"{plan.log_dir} is gzipped, and TorQ replays a gzipped log on Linux only - "
            f"run `gunzip {plan.log_dir}/*.gz` first"
        )
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("no q interpreter to read what the log holds - set QCMD")
    with tempfile.TemporaryDirectory() as tmp:
        script = Path(tmp) / "probe.q"
        script.write_text(PROBE_Q)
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
            f"cannot tell which tables the log holds, so nothing is replayed: {shown(why)}"
        )
    return json.loads(said[-1][3:])
