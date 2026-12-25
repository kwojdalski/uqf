"""How `uqs data compress --offline` prints: the preview and report, each
column as it ends, and the result (cli/data/compress_offline.py)."""

from __future__ import annotations

import shlex
from typing import Any

from uqs.cli.common.shared import console
from uqs.cli.data.compress_plan import _size as size  # noqa: PLC2701 - the one byte format


def say(text: str) -> None:
    """A line, printed as written: paths and q's messages hold brackets."""
    console.print(text, markup=False, highlight=False)


def mv(f: dict[str, Any]) -> str:
    """The recovery `mv BACKUP LIVE`, each path quoted: it is pasted into a shell,
    and a path may hold a space (#3396 CLIA3-11). With no backup there is nothing to move,
    and a pasted `mv` would fail or replace the live file with nothing (V10)."""
    if not f["backup_present"]:
        return f"(no backup of {shlex.quote(str(f['live']))}: nothing moved)"
    return f"mv {shlex.quote(str(f['backup']))} {shlex.quote(str(f['live']))}"


def show_plan(doc: dict[str, Any]) -> None:
    """The preview or report as a person reads it."""
    p = lambda text: console.print(text, markup=False, highlight=False)  # noqa: E731
    c, t = doc["codec"], doc["totals"]
    p(
        f"HDB        {doc['hdb']}  (offline: this command's own q; the newest partition, "
        f"{doc['newest_partition']}, is never touched)"
    )
    each = "the policy's"
    p(
        f"codec      {c['algo'] or each}, block size "
        + (each if c["blocksize"] is None else f"2^{c['blocksize']}")
        + f", level {each if c['level'] is None else c['level']}"
        + ("" if None not in c.values() else " (per table and column)")
    )
    for s in doc["partitions"]:
        held = f", {s['held']} held by the policy" if s.get("held") else ""
        held += (
            f", {s['changed']} replaced by a writer meanwhile (run again)"
            if s.get("changed")
            else ""
        )
        note = (
            "the table is not in this partition"
            if s["absent"]
            else f"{s['to_compress']} column(s) to compress, {s['already_compressed']} already "
            f"at the target{held}, {size(s['bytes_to_compress'])} to read"
        )
        p(f"  {s['partition']}  {s['table']}: {note}")
    p(
        f"total      {t['partitions']} partition table(s), {t['columns_to_compress']} column(s) "
        f"to compress, {size(t['bytes_to_compress'])}"
    )
    for u in doc["interrupted"]:
        p(
            f"RECOVERY REQUIRED  {u['table']} {u['partition']} {u['column']}: an install was "
            f"interrupted. Journal entry: {u['journal']}. For each file, if its backup is present, "
            "put it back (mv BACKUP LIVE), then delete the journal entry and rerun:"
        )
        for f in u["files"]:
            p(f"    {mv(f)}")
    for e in doc["incomplete"]:
        if e["state"] != "installing":
            p(
                f"incomplete {e['table']} {e['partition']} {e['column']}: {e['state']}"
                + (f" - {e['error']}" if e.get("error") else "")
                + " (a rerun redoes it)"
            )
    for w in doc["writes"]:
        p(f"would write {w['what']:<8} {w['path']} - {w['note']}")


def line(r: dict[str, Any]) -> str:
    moved = ""
    if r["state"] == "converted":
        moved = f": {size(r['bytes_before'])} -> {size(r['bytes_after'])}"
    return f"  {r['state']:<18} {r['table']} {r['partition']} {r['column']}{moved}" + (
        f" - {r['error']}" if r.get("error") else ""
    )


def progress(row: dict[str, Any]) -> None:
    """One column as it ends; a column already at the target is not news."""
    if row["state"] != "skipped":
        console.print(line(row), markup=False, highlight=False)


def print_result(out: dict[str, Any]) -> None:
    t = out["totals"]
    for u in out["interrupted"]:
        console.print(
            f"RECOVERY REQUIRED {u['table']} {u['partition']} {u['column']}: {u['journal']}",
            markup=False,
        )
        for f in u["files"]:
            console.print(f"    {mv(f)}", markup=False, highlight=False)
    by = ", ".join(f"{n} {s}" for s, n in sorted(t["columns"].items())) or "no columns"
    before, after = size(t["bytes_before"]), size(t["bytes_after"])
    console.print(f"{out['state']}: {by}; {before} -> {after}", markup=False)
    if out["reason"]:
        console.print(f"because {out['reason']}", markup=False)
    console.print(f"recorded   {out['audit']}", markup=False)
