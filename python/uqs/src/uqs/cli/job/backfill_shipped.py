"""`uqs job backfill --writer [USER@]HOST:/PATH`: the command side of a shipped backfill (#3548)."""

from __future__ import annotations

import typer

from uqs.attach import backfill_ship
from uqs.cli.common.shared import _die, _paths
from uqs.cli.job import backfill_ssh
from uqs.paths import UqsError


def shipped(attachment, worker, version, bound_from, bound_to, *, as_json, **how) -> None:
    """`uqs job backfill --writer [USER@]HOST:/PATH`: extract into a spool, ship it, import it
    there, and exit with the outcome (uqs.attach.backfill_ship)."""
    from uqs.cli.job.backfill_attached import _report

    paths = _paths()
    try:
        report, code = backfill_ship.ship(
            paths, attachment, worker, version, bound_from, bound_to,
            guard=lambda: backfill_ssh.refuse_ship(paths.repo_root, how["writer"]), **how,
        )  # fmt: skip
    except UqsError as exc:
        _die(exc)
    got = report.get("import", {})
    text = f"{worker} -> {how['writer']}: " + (
        f"{len(got.get('committed', []))} batch(es) committed, "
        f"{len(got.get('refused', []))} refused, "
        f"{len(got.get('unreloaded', []))} not yet queryable"
        if report["shipped"]
        else "nothing was shipped"
    )
    if report.get("asked_readers"):
        text += ", but the readers had not shown earlier rows: asked again, " + (
            "and they still do not" if code == 3 else "and they do now"
        )
    if left_out := [
        i for r in (report, *report.get("resumed", [])) for i in r.get("unreported", [])
    ]:
        text += (
            f". The import said nothing of {len(left_out)} batch(es): their spool is kept and "
            "nothing is covered for them - run the command again to import it again"
        )
    imports = [got, *(r.get("import", {}) for r in report.get("resumed", []))]
    if left := sorted({day for one in imports for day in one.get("left_unsorted", [])}):
        text += (
            f". Not sorted: {', '.join(left)}. An import that was cut short wrote there, and what "
            "is there now is not what it is known to have left, so it was not touched. The rows "
            "are there, but an as-of join on them can be wrong; the next uqf backfill that writes "
            "a day sorts it"
        )
    if report.get("pending"):  # a rehearsal delivers none of what an earlier run left
        text += f" ({len(report['pending'])} earlier spool(s) wait for a real run)"
    _report(report, as_json, text)
    raise typer.Exit(code=code)
