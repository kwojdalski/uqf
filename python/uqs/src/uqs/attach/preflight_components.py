"""The checks that read one component's configuration: the tickerplant, each
consumer and the storage the attachment pinned. Split from preflight.py, which
orchestrates them; the schema-file checks are preflight_persistence.py."""

from __future__ import annotations

from pathlib import Path

from uqs.attach import config
from uqs.attach.config import Attachment
from uqs.attach.facts import Facts
from uqs.attach.findings import Finding
from uqs.attach.schema import TableSpec, differences
from uqs.attach.topology import Observation, Proc, probe_dir, sorts_at_end_of_day

SUPPORTED_LOGGING = ("tabperiod", "tabular")


def tickerplant(
    att: Attachment, tp: Proc, specs: tuple[TableSpec, ...], facts: Facts
) -> list[Finding]:
    out, p = [], tp.probe or {}
    if p.get("chained"):
        out.append(
            Finding("blocker", "CHAINED_TP", tp.procname, "this is a chained tickerplant", "")
        )
    if p.get("multilog") not in SUPPORTED_LOGGING:
        out.append(
            Finding(
                "blocker",
                "LOGGING_MODE",
                tp.procname,
                f"{tp.procname} logs in mode {p.get('multilog')!r}, which shares log files between "
                "tables, so one table's log cannot be attributed or taken back",
                f"supported: {', '.join(SUPPORTED_LOGGING)}; changing the mode needs a restart "
                "of a shared process, which this workflow never does",
            )
        )
    if not p.get("createlogs"):
        out.append(
            Finding(
                "blocker",
                "LOGS_DISABLED",
                tp.procname,
                f"{tp.procname} does not write tickerplant logs, so the table would not be "
                "replayable",
            )
        )
    for spec in specs:
        out += _table_on_tickerplant(tp, spec, facts)
    return out + external_tables(tp, att.external)


def external_tables(tp: Proc, names: tuple[str, ...]) -> list[Finding]:
    """A blocker for each table the job publishes but does not define (#3343) that
    `tp` does not already publish. Such a table is not the attachment's to create,
    so without it on the stack the tickerplant drops every row the job sends for it."""
    published = (tp.probe or {}).get("published", [])
    return [
        Finding(
            "blocker",
            "EXTERNAL_TABLE_MISSING",
            tp.procname,
            f"the job publishes {name}, which its source does not define and {tp.procname} "
            "does not publish, so the tickerplant would drop every row of it",
            f"define {name} in the bundle's tables.q so the attachment registers it, or "
            "attach to a stack whose tickerplant already publishes it",
            {"table": name},
        )
        for name in names
        if name not in published
    ]


def name_taken(proc: Proc, spec: TableSpec) -> list[Finding]:
    """A blocker when `spec.name` is already bound on `proc` to something that is
    not a table (#1450): a root global (`upd`, a view, a namespace), a q keyword.
    A table of that name is not this check's business - the schema comparison and
    ownership rules judge it - and neither is the attachment's own table, which is
    one. The probe reads the process's root names; registering would overwrite them."""
    p = proc.probe or {}
    if spec.name in p.get("tables", []) or spec.name not in p.get("names", []):
        return []
    return [
        Finding(
            "blocker",
            "NAME_RESERVED",
            proc.procname,
            f"{spec.name} is already defined on {proc.procname} as something other than a "
            "table; registering it would overwrite that for every table",
            "rename the table in the bundle",
            {"table": spec.name},
        )
    ]


def _table_on_tickerplant(tp: Proc, spec: TableSpec, facts: Facts) -> list[Finding]:
    p = tp.probe or {}
    if taken := name_taken(tp, spec):
        return taken
    seen = p.get("schemas", {}).get(spec.name, [])
    if not seen:
        return [
            Finding("info", "WILL_CREATE", tp.procname, f"{spec.name}: absent - will be registered")
        ]
    if diff := differences(spec, seen):
        return [
            Finding(
                "blocker",
                "SCHEMA_INCOMPATIBLE",
                tp.procname,
                f"{spec.name} exists on {tp.procname} with a different shape: {'; '.join(diff)}",
                "an attachment never alters an existing table (no automatic column conversion)",
            )
        ]
    if spec.name not in p.get("published", []):
        return [
            Finding(
                "blocker",
                "NOT_PUBLISHED",
                tp.procname,
                f"{spec.name} is defined on {tp.procname} but is not one of its pub/sub tables",
                "it was not created by a schema file; fix by hand",
            )
        ]
    ledger = p.get("owned", {}).get(spec.name)
    if ledger and facts.token and ledger.get("token") == facts.token:
        return [
            Finding(
                "info",
                "ALREADY_APPLIED",
                tp.procname,
                f"{spec.name}: registered by this attachment already - nothing to do",
            )
        ]
    if ledger:
        return [
            Finding(
                "info",
                "SHARED_TABLE",
                tp.procname,
                f"{spec.name}: created by attachment {ledger.get('attachment')} - this attachment "
                "will depend on it and never remove it",
            )
        ]
    return [
        Finding(
            "info",
            "WILL_ADOPT",
            tp.procname,
            f"{spec.name}: already registered with the same shape (pre-existing) - adopted, "
            "never removed by this attachment",
        )
    ]


def consumer(att: Attachment, c: Proc, specs: tuple[TableSpec, ...]) -> list[Finding]:
    out, p = [], c.probe or {}
    everything = (
        [p.get("subscribeto"), p.get("subscribesyms")]
        if c.proctype == "rdb"
        else [p.get("subtabs"), p.get("subsyms")]
    )
    unfiltered = all(v in ([], [""]) for v in everything)
    if p.get("subfiltered") or not unfiltered:
        out.append(
            Finding(
                "blocker",
                "CONSUMER_FILTERED",
                c.procname,
                f"{c.procname} subscribes with a filter or to a fixed table list, so it would not "
                "take the new table after a restart",
                "its subscription file is stack configuration this workflow does not edit",
            )
        )
    for spec in specs:
        if taken := name_taken(c, spec):
            out += taken
            continue
        if spec.name in p.get("ignorelist", []):
            out.append(
                Finding(
                    "blocker",
                    "CONSUMER_IGNORES",
                    c.procname,
                    f"{c.procname} ignores {spec.name} - it would never be persisted",
                    "its ignorelist is stack configuration",
                )
            )
        seen = p.get("schemas", {}).get(spec.name, [])
        if seen and (diff := differences(spec, seen)):
            out.append(
                Finding(
                    "blocker",
                    "SCHEMA_INCOMPATIBLE",
                    c.procname,
                    f"{spec.name} exists on {c.procname} with a different shape: {'; '.join(diff)}",
                )
            )
        if sorts_at_end_of_day(c) and not spec.sort:
            # a declared rule is sorting.assess's: it reads the file and every sort process;
            # a saving rdb sorts at end of day as a wdb does (#3373)
            out += _sorting(c, spec, p.get("sortrows", []))
    if c.proctype == "wdb" and p.get("mode") not in ("save", "saveandsort"):
        out.append(
            Finding("blocker", "WDB_MODE", c.procname, f"{c.procname} is in mode {p.get('mode')!r}")
        )
    return out


def _sorting(c: Proc, spec: TableSpec, rows: list[dict]) -> list[Finding]:
    """sort.csv (read from the wdb or saving rdb, never written) must be able to sort `spec`:
    its own rows if it has any, else the `default` rows."""
    own = [r for r in rows if r["tabname"] == spec.name]
    use = own or [r for r in rows if r["tabname"] == "default"]
    have = {n for n, _ in spec.columns}
    missing = sorted({r["col"] for r in use if r["col"] not in have})
    if not use:
        return [
            Finding(
                "blocker",
                "SORT_CONFIG",
                c.procname,
                f"{c.procname}'s sort.csv has no row for {spec.name} and no default row",
                "",
                {"table": spec.name, "rows": "none"},
            )
        ]
    if missing:
        return [
            Finding(
                "blocker",
                "SORT_CONFIG",
                c.procname,
                f"{c.procname} sorts {spec.name} by {'own' if own else 'default'} sort.csv rows "
                f"naming {', '.join(missing)}, which the table lacks - end of day would fail",
                "declare the table's sort rule beside it (`sorting[`table;`sym`time!`p`]`, "
                "which attaching writes to sort.csv), or add a row to sort.csv by hand",
                {
                    "table": spec.name,
                    "rows": "own" if own else "default",
                    "missing": ",".join(missing),
                },
            )
        ]
    return []


def storage(att: Attachment, obs: Observation) -> list[Finding]:
    """A pinned location the stack no longer reports. The wdb directories are
    judged against every wdb that decides the HDB (Observation.hdb_wdbs), the
    unmanaged ones among them: pinning reads them, so a pin taken from a wdb the
    attachment does not manage must be held to it too (#2767)."""
    tp, pinned, out = obs.tickerplant, att.storage, []
    observed: dict[str, dict[str, str]] = {"wdb_savedir": {}, "hdb_dir": {}}
    if tp:
        observed["tplogdir"] = {tp.procname: probe_dir(tp.probe or {}, "tplogdir")}
        observed["schema_file"] = {tp.procname: probe_dir(tp.probe or {}, "schemafile")}
    for w in obs.hdb_wdbs():
        probe = w.probe or {}
        observed["wdb_savedir"][w.procname] = probe_dir(probe, "savedir")
        observed["hdb_dir"][w.procname] = probe_dir(probe, "hdbdir")
    for key, want in pinned.__dict__.items():
        against = {
            who: have
            for who, have in observed.get(key, {}).items()
            if want and have and Path(want) != Path(have)
        }
        if against:
            said = ", ".join(f"{who} reports {have}" for who, have in sorted(against.items()))
            out.append(
                Finding(
                    "blocker",
                    "STORAGE_MISMATCH",
                    key,
                    f"{key} was recorded as {want} but {said}",
                    "the attachment never follows a moved location by itself; if the stack "
                    f"moved, re-pin what it reports now with {config.repin(att.name)} (refused "
                    "while a backfill owns the attachment or its publisher runs)",
                    {"pinned": want, **against},
                )
            )
    return out
