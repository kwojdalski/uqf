"""The document `uqs job backfill --json` prints once the stack process has started."""

from __future__ import annotations

import subprocess
from datetime import date, datetime
from typing import Any


def started(
    result: subprocess.CompletedProcess[str],
    worker: str,
    procname: str,
    version: str,
    span: tuple[datetime, datetime],
    dates: list[date] | tuple[date, ...],
    *,
    mode: str | None,
    dry_run: bool,
    as_json: bool,
) -> dict[str, Any]:
    """What started: the job, its process and range, and how torq.sh answered. `dates` are the
    days of a run over separate days: the range spans them, but only these were run (#3481)."""
    doc: dict[str, Any] = {
        "job": worker,
        "process": procname,
        "source_version": version,
        "range_from": span[0].isoformat(),
        "range_to": span[1].isoformat(),
        "mode": mode or "run",
        "started": result.returncode == 0,
        "dry_run": dry_run,
        "output": (result.stdout or "").splitlines() if as_json else [],
    }
    if dates:
        doc["dates"] = [d.isoformat() for d in dates]
    return doc
