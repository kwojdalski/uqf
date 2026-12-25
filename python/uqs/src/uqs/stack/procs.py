"""process.csv composition and per-process config overrides.

The precedence, decided as the question bank and asserted by
test_core.test_the_process_csv_layers_compose_in_a_stated_order:

    vendored process.csv  ->  PIPELINES  (appended)
    then process_overrides.csv applied LAST, per procname, field by field

with one field-level overlay on the vendored rows themselves
(VENDORED_STARTWITHALL_OVERLAY, below) sitting at the first step, since it
stands in for editing a file this tree may not edit.

So an override wins over every other source, and the vendored file is never
edited - every run regenerates the merged copy from scratch."""

from __future__ import annotations

import csv
import os
from collections.abc import Iterable
from contextlib import nullcontext

from uqs import remedy
from uqs.logger import get_logger
from uqs.model.pipelines import _pipeline_rows
from uqs.model.runtime_members import pipeline_procnames
from uqs.paths import UqsPaths, UqsUnknownProcess, no_such
from uqs.stack import housekeeping, schema_load
from uqs.stack import overrides as override_files
from uqs.stack.carriable import refuse_unfit_setting, refuse_unsafe_override
from uqs.stack.compression import with_cmp
from uqs.stack.env import build_env
from uqs.stack.hdb_migrate import LOCK_MODULES
from uqs.stack.monitor_budget import (
    MONITOR_QUIET_EXTRAS,
    monitor_connection_extras,
    monitor_dropped,
)
from uqs.stack.placeholders import resolve_process_config
from uqs.stack.schemafile import repointed_schemafile
from uqs.stack.site_fields import declared, refuse_undeclared_columns, refuse_unknown_field

log = get_logger()

# Vendored rows this tree deliberately starts with the stack, against the
# upstream default:
#
#   monitor1 - TorQ ships it startwithall=0, so out of the box nothing runs
#   `.hb.checkheartbeat` and `.hb.hb` is a table nobody fills. Every process
#   still PUBLISHES its heartbeat; the collector is the missing half, so
#   `uqs status`'s Heartbeat column reported "not collected" on a healthy stack.
#
#   feed1 - the starter pack's random demo feed, turned OFF. It publishes
#   `trade` and `quote`, and this tree has its own producer for `quote`
#   (fxfeed1) built from the FX curve rather than from `rand`. Keeping both
#   meant two feeds interleaving rows into one table, and it cost one of the
#   sixteen inbound connections the licence allows a q process - which is the
#   budget that decides whether fxpositions1 and executions1 can reach the
#   plant at all (#285, LICENCE_CONNECTION_LIMIT). Start it by hand for a
#   vendored TorQ demo.
#
# This is an overlay, not an edit: the vendored file is never touched,
# and because process_overrides.csv is still applied afterwards, an operator
# who does want the upstream behaviour can put it back with
# `uqs config set monitor1 startwithall=0`.
VENDORED_STARTWITHALL_OVERLAY = {"monitor1": "1", "feed1": "0"}

#: Extra q a vendored process loads, as (before, after) its vendored `load`
#: column: each path is pathed through an env var torq.sh's envsubst expands.
#:
#: gateway1 - the desk catalog, after. `.qcat` is the desk catalog's authored half - what
#: each table is for, and which are deliberately not browsable. It has to answer on the
#: process the BFF already talks to, and that is the gateway: `Gateway.call` runs a program
#: on the gateway process itself, while `route` reaches the data tiers. The columns and
#: types come from the tiers via `meta`; only the prose lives here.
#:
#: Not the generated database.q: only stp1 is given `-schemafile`. Each entry appends to the
#: vendored `load` column (a space-separated list TorQ loads in order), never replaces it.
#:
#: gateway1 also loads the coverage ledger's reader and arithmetic (status.q, backfill_state.q,
#: intervals.q, materialisation.q): no RDB or HDB holds that file, so /coverage reads and gaps it
#: here (#1081); metrics_progress.q, `uqs job progress` (#3603); append_log.q, worker_runs' facts.
#:
#: hdb1 and dqe1 - the metatables (docs/guides/metatables.md). DQE sends
#: `.dqe.uqf_metatable` to hdb1 by value and it runs there, so `.qf.util` must be
#: loaded on hdb1, after its database; dqe1 loads the adapter and `.qf.util`
#: after its own script, and uqs_dqe_config.q BEFORE it, because dqe.q reads
#: `.dqe.configcsv` once as it loads (stack/dqe.py). hdb2 is not a DQE target.
#:
#: hdb1 also loads the mapped readers, after the query road they log through (#2288); wdb1, sort1,
#: sortworker1/2 load uqs_row_ids.q after the plant and its pointer writer (#3000); tpreplay1 BEFORE
#: tickerlogreplay.q, which replays, sorts and exits as it loads, and with uqs_replay_clean.q: its
#: delete of a table the day lacks is no error. wdb1, sort1 then the HDB fence.
#:
#: reporter1, housekeeping1 - uqs_reporter_config.q / housekeeping.LOAD_BEFORE (#2150) BEFORE
#: reporter.q / housekeeping.q, each reading `.rp.inputcsv` / `.hk.inputcsv` once as it loads,
#: after every settings layer (stack/reporter.py #1209, stack/housekeeping.py #2155).
_ROW_IDS_ETL = "plant_registry.q plant_tables.q core/mapped_books.q core/mapped_pointers.q"
ROW_IDS_LOAD = (*(f"${{UQF_ROOT}}/src/etl/{f}" for f in _ROW_IDS_ETL.split()),)
ROW_IDS_LOAD += ("${UQF_SCRIPTS}/processes/uqs_row_ids.q",)
# the log first: lock_wait reports a wait through it, and says nothing where it is not loaded
FENCE_LOAD = ("${UQF_ROOT}/src/etl/core/log.q", *(f"${{UQF_ROOT}}/{m}" for m in LOCK_MODULES))
FENCE_LOAD += ("${UQF_SCRIPTS}/processes/uqs_hdb_fence.q",)
_ROAD = ("log", "qsql_text", "query_log")  # the query road the mapped readers log through
VENDORED_LOAD_OVERLAY: dict[str, tuple[tuple[str, ...], tuple[str, ...]]] = {
    "gateway1": (
        (),
        (
            "${UQF_ROOT}/src/etl/core/status.q",
            "${UQF_ROOT}/src/etl/core/backfill_state.q",
            "${UQF_ROOT}/src/etl/core/append_log.q",
            "${UQF_ROOT}/src/etl/core/intervals.q",
            "${UQF_ROOT}/src/etl/core/materialisation.q",
            "${UQF_ROOT}/src/etl/core/metrics_progress.q",
            "${UQF_SCRIPTS}/processes/uqs_catalog.q",
        ),
    ),
    "hdb1": (
        (),
        (
            "${UQF_ROOT}/src/metadata/metatables.q",
            *(f"${{UQF_ROOT}}/src/etl/core/{f}.q" for f in _ROAD),
            "${UQF_ROOT}/src/etl/core/mapped_books.q",
            "${UQF_ROOT}/src/etl/core/mapped_depth.q",
            "${UQF_ROOT}/src/etl/core/mapped_windows.q",
        ),
    ),
    "dqe1": (
        ("${UQF_SCRIPTS}/processes/uqs_dqe_config.q",),
        ("${UQF_ROOT}/src/metadata/metatables.q", "${UQF_SCRIPTS}/processes/torq_metatables.q"),
    ),
    "reporter1": (("${UQF_SCRIPTS}/processes/uqs_reporter_config.q",), ()),
    "stp1": (("${UQF_SCRIPTS}/processes/uqs_fresh_log.q",), ()),
    "monitor1": (("${UQF_SCRIPTS}/processes/uqs_monitor_config.q",), ()),
    **{p: ((), ROW_IDS_LOAD + FENCE_LOAD) for p in ("wdb1", "sort1")},
    **{p: ((), ROW_IDS_LOAD) for p in ("sortworker1", "sortworker2")},
    "tpreplay1": (("${UQF_SCRIPTS}/processes/uqs_replay_clean.q", *ROW_IDS_LOAD), ()),
    "housekeeping1": with_cmp((housekeeping.LOAD_BEFORE, ())),
}


#: The data-access API (TorQ's .dataaccess.getdata) on the gateway and the
#: tiers it routes to. TorQ turns it on for a process given `-dataaccess` and
#: a table-properties file; without it getdata does not exist on the
#: backends, so the gateway's routed calls fail. Every rdb and hdb, not just
#: rdb1 and hdb1, because the gateway may route to any server of a type.
#:
#: The file is the tree's own, under KDBSERVCONFIG, listing the tables the
#: gateway exposes - the query policy for each is querypolicy.csv beside it
#: (scripts/torqcode/gateway/querypolicy.q). Each runtime is started with a
#: copy holding only its own tables (stack/gateway_access.py).
DATAACCESS_PROCTYPES = frozenset({"gateway", "rdb", "hdb"})
DATAACCESS_EXTRAS = "-dataaccess ${TORQDATA}/tableproperties.csv"

#: Access lists (the `U` column, q's `-U`) written by bootstrap
#: (stack/gateway_access.py): the vendored logins plus a role's own users.
#: gateway1 adds scripts/torqconfig/permissions/gateway_users.csv - an
#: ordinary user logs in there, where .pm holds them to getdata, and nowhere
#: else, so going round the gateway is refused at login. sctp1, the chained
#: tickerplant, adds subscriber_users.csv - an outside real-time subscriber
#: (#984) subscribes there as itself, never on stp1 or a data tier.
ACCESS_LIST_OVERLAY = {
    "gateway1": "${TORQDATA}/gateway_accesslist.txt",
    "sctp1": "${TORQDATA}/subscriber_accesslist.txt",
}


def _composed_rows(paths: UqsPaths) -> list[dict[str, str]]:
    """The vendored process.csv rows, plus one row per PIPELINES entry
    appended (with stp1's -schemafile extras repointed and
    VENDORED_STARTWITHALL_OVERLAY applied) - the FILE is never mutated,
    always read fresh from the vendored file. The nine uqf rows used to be
    nine literal dicts here; they are generated by _pipeline_rows() now, so
    a new pipeline is a Pipeline() entry rather than an edit to this
    function.
    """
    vendored_procs = paths.torqapphome / "appconfig" / "process.csv"
    with vendored_procs.open(newline="", encoding="utf-8-sig") as f:
        reader = csv.DictReader(f)
        refuse_undeclared_columns(vendored_procs, reader.fieldnames or ())
        rows = list(reader)
    # Without overlays the vendored rows run as shipped - feed1 on, monitor1
    # off, stp1 on the vendored database.q - and without pipelines nothing is
    # appended: the torq runtime has neither.
    declared = paths.runtime_declaration
    if declared.overlays:
        for row in rows:
            if row["procname"] in VENDORED_STARTWITHALL_OVERLAY:
                row["startwithall"] = VENDORED_STARTWITHALL_OVERLAY[row["procname"]]
            # the live schema change's files (stack/schema_load.py) only with its switch on
            live_before, live_after = schema_load.active().get(row["procname"], ((), ()))
            if row["procname"] in VENDORED_LOAD_OVERLAY or live_before or live_after:
                before, after = VENDORED_LOAD_OVERLAY.get(row["procname"], ((), ()))
                row["load"] = " ".join(
                    x for x in (*before, *live_before, row["load"], *after, *live_after) if x
                )
            if row["proctype"] in DATAACCESS_PROCTYPES:
                row["extras"] = " ".join(x for x in (row["extras"], DATAACCESS_EXTRAS) if x)
            if row["procname"] in ACCESS_LIST_OVERLAY:
                row["U"] = ACCESS_LIST_OVERLAY[row["procname"]]
        for row in rows:
            # stp1 loads its schema via -schemafile in `extras`; point it at the
            # generated copy (vendored database.q + uqf's own `fx_orderbook` table -
            # see _generated_schema_content()) instead of the vendored file
            # itself, same never-edit-the-vendored-tree approach as process.csv.
            if row["procname"] == "stp1":
                row["extras"] = repointed_schemafile(row["extras"], vendored_procs)
    if declared.pipelines:
        members = pipeline_procnames(declared)
        rows.extend(r for r in _pipeline_rows() if members is None or r["procname"] in members)
    return rows


def _defaulted(paths: UqsPaths, default_qcmd: str | None) -> list[dict[str, str]]:
    """The composed rows, each default interpreter - a missing or empty qcmd,
    or TorQ's own `q` spelled out - set to *default_qcmd* when one is given.
    Before the overrides, so an operator's, even to bare `q`, still wins."""
    rows = _composed_rows(paths)
    if default_qcmd is None:
        return rows
    return [
        {**r, "qcmd": default_qcmd if (r.get("qcmd") or "q") == "q" else r["qcmd"]} for r in rows
    ]


def effective_process_rows(
    paths: UqsPaths, default_qcmd: str | None = None, selected: Iterable[str] | None = None
) -> list[dict[str, str]]:
    """process.csv as torq.sh starts from it - THE one place it is composed.

    The vendored rows with their overlays, the pipelines appended, then the
    operator's process_overrides.csv applied field by field, and only THEN
    monitor1's connection budget, decided against that effective fleet - or
    against `selected`, the set a start brings up (stack/deployment.py, #1318).

    It used to be decided before the overrides, inside the composition, and
    five call sites re-merged the overrides themselves (#624): so `uqs config
    set X startwithall 1` never reached the plan that decides which heartbeat
    subscriptions monitor1 drops under the licence cap. An override of
    monitor1's own `extras` still wins outright, as it always did.

    A declared site column (stack/site_fields.py) is on every row, empty
    unless the site's process.csv or an override sets it, so a site launcher
    always finds it (#1191). Each override is checked (overrides.checked).
    """
    overrides = override_files.checked(paths, _read_overrides(paths))
    site = dict.fromkeys(declared(), "")
    composed = _defaulted(paths, default_qcmd)
    rows = [{**site, **row, **overrides.get(row["procname"], {})} for row in composed]
    if not paths.runtime_declaration.overlays:
        # monitor1 subscribes to the vendored list, as the starter pack ships
        # it: the budget below exists for this tree's extra subscriptions.
        return rows
    # By proctype, and the override by the row's own name: a monitor1 renamed
    # through an override keeps its budget (#3390).
    for base, row in zip(composed, rows, strict=True):
        if row.get("proctype") == "monitor" and "extras" not in overrides.get(base["procname"], {}):
            extras = monitor_connection_extras(paths, rows, selected)
            row["extras"] = " ".join(x for x in (row["extras"], extras, MONITOR_QUIET_EXTRAS) if x)
    return rows


def monitor_dropped_proctypes(paths: UqsPaths, selected: Iterable[str] | None = None) -> list[str]:
    """The proctypes monitor1 gives up under the budget, for the fleet `selected` brings up -
    [] where effective_process_rows applies none: nothing dropped, monitor1 not in that fleet,
    the monitor's (by proctype) own `extras` overridden, or no overlays (#1318, #3390)."""
    overrides, composed = _read_overrides(paths), _composed_rows(paths)
    rows = [{**row, **overrides.get(row["procname"], {})} for row in composed]
    if not paths.runtime_declaration.overlays or any(
        r.get("proctype") == "monitor" and "extras" in overrides.get(b["procname"], {})
        for b, r in zip(composed, rows, strict=True)
    ):
        return []
    return monitor_dropped(paths, rows, selected)


def _read_overrides(paths: UqsPaths) -> dict[str, dict[str, str]]:
    """Effective bundle rows followed by this host's process overrides."""
    return override_files.effective(paths)


def _write_overrides(paths: UqsPaths, overrides: dict[str, dict[str, str]]) -> None:
    override_files.write_file(paths.overrides_path, overrides)


def list_process_names(paths: UqsPaths) -> list[str]:
    return [row["procname"] for row in effective_process_rows(paths)]


def unknown_processes(names: list[str] | str, then: str = "") -> UqsUnknownProcess:
    """The one refusal for a process name this runtime does not declare (#1885):
    the names asked for and where the real ones are - it was phrased four ways,
    two dumping all 65 names as a Python list. `then` says what was not done."""
    then = f". {then}" if then else ""
    return UqsUnknownProcess(
        no_such("process", names, f"{remedy.command('process list')} names them", "in this runtime")
        + then
    )


def assert_known_procnames(paths: UqsPaths, procs: str) -> None:
    """Refuse a lifecycle selector naming a process that does not exist: torq.sh
    answers an unknown name with `unavailable processname` and **exits 0**, so a
    script could not tell the typo from a start. `all` passes through untouched
    - torq.sh's own selector - which is why this is not a resolver
    (`resolve_procnames` in stack/logs.py is the one that expands it).
    """
    if procs.strip() == "all":
        return
    known = list_process_names(paths)
    unknown = [name for name in procs.split() if name not in known]
    if unknown:
        raise unknown_processes(unknown, "Nothing was started or stopped.")


def list_process_choices(paths: UqsPaths) -> list[dict[str, str]]:
    """Every process a lifecycle selector may name: procname, proctype and
    startwithall from the effective rows (process_overrides.csv applied) - what
    CAN be started and which are started by "all", with no port resolved.
    """
    out: list[dict[str, str]] = []
    for merged in effective_process_rows(paths):
        out.append(
            {
                "procname": merged["procname"],
                "proctype": merged["proctype"],
                "startwithall": merged.get("startwithall", ""),
            }
        )
    return out


def get_process_config(
    paths: UqsPaths,
    procname: str,
    base_port: int | None = None,
    resolve: bool = True,
) -> dict[str, str]:
    """The effective process.csv row for *procname* - vendored/fxfeed1 values
    with any set_process_config() overrides applied on top. With
    resolve=True (the default), also evaluates ${VAR}-style and
    {VAR}(+N)-style placeholders (KDBBASEPORT, KDBHDB, UQF_SCRIPTS, ...)
    against build_env(paths, base_port) - the same values torq.sh itself
    would substitute at process-start time.
    """
    rows = {row["procname"]: row for row in effective_process_rows(paths)}
    if procname not in rows:
        raise unknown_processes(procname)
    row = dict(rows[procname])
    if resolve:
        row = resolve_process_config(row, build_env(paths, base_port=base_port))
    return row


def set_process_config(
    paths: UqsPaths, procname: str, field: str, value: str, dry_run: bool = False
) -> None:
    """Persist one process.csv field override: set_process_configs of one pair."""
    set_process_configs(paths, procname, [(field, value)], dry_run)


def set_process_configs(
    paths: UqsPaths, procname: str, settings: list[tuple[str, str]], dry_run: bool = False
) -> None:
    """Persist process.csv field overrides for *procname*, applied by every later bootstrap()
    until changed again, keyed by its row's own procname (override_files.row_key). All are
    checked - each against the state with every one applied, so host=X port=P is judged as
    a whole, in every runtime that applies it - before any is written. `dry_run`: none is."""
    # the rows being replaced are not checked: a refused row must not block its own repair
    with override_files.repairing((procname, field) for field, _ in settings):
        _set_process_configs(paths, procname, settings, dry_run)


def _set_process_configs(
    paths: UqsPaths, procname: str, settings: list[tuple[str, str]], dry_run: bool
) -> None:
    # The process first: a name not there is answered as such (404, #2224).
    if procname not in list_process_names(paths):
        raise unknown_processes(procname)
    for field, value in settings:
        refuse_unknown_field(field, "unknown process.csv field", usage=True)
        refuse_unfit_setting(procname, field, value)
        refuse_unsafe_override(procname, field, value)
    # Checked inside the lock (#3244): two sets of one port both passed before either wrote.
    with nullcontext() if dry_run else override_files.locked(paths.overrides_path.parent):
        final, new = dict(settings), dict(settings).get("procname", procname)
        key = override_files.row_key(_read_overrides(paths), procname)
        for each in override_files.applying(paths, procname, list_process_names):
            rows, env = effective_process_rows(each), {**os.environ, **build_env(each)}
            after = [{**r, **final} if r["procname"] == procname else r for r in rows]
            other = "" if each is paths else each.runtime
            for field, value in settings:  # a rename is judged against the names before it
                override_files.refuse_pipeline_rename(key, field, value)  # its row's own name
                state, name = (rows, procname) if field == "procname" else (after, new)
                override_files.refuse_clash(state, env, name, field, value, other)
        if dry_run:
            return
        overrides = override_files.read_file(paths.overrides_path)
        overrides.setdefault(key, {}).update(final)
        _write_overrides(paths, overrides)
    log.info("set {}: {}", procname, final)
