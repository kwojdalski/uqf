"""Fills no markout window reads: `uqs job stranded` (#3471).

A markout source reads its executions where `date` is within its declared
`date_skew` days of the window's own dates, and the window is on `source_time`.
A fill the plant received later than that - a Friday fill redelivered on Monday
- sits in a partition no window of its day reads: never scored, never counted
(docs/architecture/markout-contract.md, Date skew). Widening `date_skew` would
make every window pay for the rare row, so the contract is to report them on
demand and refill them with a run that reads further back: `uqs job backfill
--date-skew`.

q owns the domain: `.qetl.stranded` (src/etl/core/stranded_fills.q) says which
sources declare a `date_skew`, which table each reads, and counts the rows
(reading only `source_time` of each asked partition). This module chooses the
workers to ask, loads their declarations into a short-lived q, and turns what
q returns into the refill commands. Coverage is per source release, so a refill
names a release of its own (`<default>.skew<N>`): the windows were covered at
the declared one, and a run under it would plan nothing.
"""

from __future__ import annotations

import re
from datetime import date, timedelta
from itertools import groupby

from uqs import remedy
from uqs.model import load_plan_q
from uqs.model.declarations import read_declarations
from uqs.paths import SOURCE_DIR, UqsError, UqsPaths
from uqs.stack import backfill as stack_backfill
from uqs.stack import runs

_NAME = re.compile(r"[A-Za-z][A-Za-z0-9_]*")
_WHAT = "the stranded-fill check"


def _q_string(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _q_date(day: date) -> str:
    return day.strftime("%Y.%m.%d")


def candidates(paths: UqsPaths) -> dict[str, str]:
    """worker -> its source, for each bounded worker whose source's q file declares a
    `reference_read` - the sources a date_skew belongs to. A first cut by the file's text;
    q answers for the rest (`.qetl.stranded.report` refuses a worker whose source has none)."""
    sources = {
        f.stem
        for f in (paths.repo_root / SOURCE_DIR).glob("*.q")
        if "reference_read:" in f.read_text()
    }
    return {
        d.name: d.source
        for d in read_declarations(paths.repo_root)
        if d.worker and d.source in sources
    }


def workers_for(paths: UqsPaths, worker: str | None) -> list[str]:
    """The workers to check: `worker`, or every candidate. A worker that cannot have a
    stranded fill is refused by name, with the ones that can."""
    known = candidates(paths)
    if worker is None:
        return sorted(known)
    if not _NAME.fullmatch(worker) or worker not in known:
        raise UqsError(
            f"{worker!r} is not a markout backfill worker with a date_skew - "
            f"the ones that can have stranded fills: {', '.join(sorted(known)) or 'none'}"
        )
    return [worker]


def _day(value: str) -> date:
    return date.fromisoformat(str(value)[:10].replace(".", "-"))


def find(paths: UqsPaths, workers: list[str], first: date, last: date) -> list[dict]:
    """The stranded rows of each worker's source over the arrival partitions
    [first, last] of this stack's HDB: worker, source, skew, arrival, source_date, lag, n,
    min_time and max_time, as q's `.qetl.stranded.report` answers."""
    if first > last:
        raise UqsError(f"the range is empty: {first} is after {last}")
    hdb = paths.hdb_dir
    if not hdb.is_dir():
        raise UqsError(f"no HDB at {hdb} - there are no partitions to read")
    names = "".join(f"`{w}" for w in workers)
    expr = (
        f"{{.qetl.stranded.report[hsym `${_q_string(str(hdb))};(),{names};"
        f"{_q_date(first)};{_q_date(last)}]}}[]"
    )
    rows = runs.query(
        paths,
        expr,
        attach=False,
        loads=(),
        lines=load_plan_q.selected_tree(workers),
        what=_WHAT,
    )
    return [
        {**r, "arrival": _day(r["arrival"]), "source_date": _day(r["source_date"])} for r in rows
    ]


def version_for(worker: str, skew: int) -> str | None:
    """The source release a refill at `skew` records coverage under: the worker's
    declared default with `.skew<N>` - None when it declares none, which the operator names."""
    try:
        base = stack_backfill.resolve_version(worker, None)
    except UqsError:
        return None
    return f"{base}.skew{skew}"


def refills(rows: list[dict]) -> list[dict]:
    """The backfill that refills each run of consecutive source dates of each worker: from the
    first day to the day after the last, reading as far back as the longest delay in the run."""
    out: list[dict] = []
    by_worker = sorted(rows, key=lambda r: (r["worker"], r["source_date"]))
    for worker, group in groupby(by_worker, key=lambda r: r["worker"]):
        days: dict[date, int] = {}
        for r in group:
            days[r["source_date"]] = max(days.get(r["source_date"], 0), int(r["lag"]))
        run: list[date] = []
        for day in [*sorted(days), None]:
            if run and (day is None or day != run[-1] + timedelta(days=1)):
                skew = max(days[d] for d in run)
                start, end = run[0], run[-1] + timedelta(days=1)
                version = version_for(worker, skew)
                flag = f" --source-version {version}" if version else ""
                out.append({
                    "worker": worker,
                    "range_from": start.isoformat(),
                    "range_to": end.isoformat(),
                    "date_skew": skew,
                    "source_version": version,
                    "command": remedy.command(
                        f"job backfill {worker} --from {start} --to {end}"
                        f" --date-skew {skew}{flag}"
                    ).strip("`"),
                })  # fmt: skip
                run = []
            if day is not None:
                run.append(day)
    return out
