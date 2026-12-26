"""Reads one worker instance's status file, as `.qetl.status.write_status` writes it.

Deliberately independent of `uqf_frontend.status`, even though the two
parse the same file format: this package is meant to run inside Airflow's
own environment, which need not have `uqf-frontend` (a FastAPI service)
installed, and nothing here may pull in a dependency that
narrows where this package is importable. The states and the file name come
from q itself, generated into this package's `q_facts` by the same generator
that writes uqs's (#1362) - a vendored copy rather than an import, because
this package must not depend on uqs; the q-facts hook regenerates and checks
it, and `tests/test_status_reader.py` holds it to `src/etl/core/status.q`
where no q is installed.

Only the fields a sensor actually needs are exposed here — this is a
narrower reader than uqf_frontend's, on purpose: the authority split says q
owns run/window counts and coverage too, but Airflow's poke contract has no
use for them. What it does need: the state and error; the run specification
(source_version and range), to tell the run it is waiting for from the last
one that wrote the same file, and its mode, to tell a rehearsal (`dry_run`)
from the run a DAG launched (#3194); the writer's pid, host and pid space,
to tell a run that is slow from one whose process is gone; and `clipped_to`,
to tell a run that covered its range from one whose plan stopped short of it
because the source was not complete yet (#3317).
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from uqf_airflow_provider.q_facts import (
    STATUS_FILE_PREFIX,
    STATUS_FILE_SUFFIX,
    STATUS_STATES,
    STATUS_TERMINAL_STATES,
)

#: Filename shape `.qetl.status.write_status` writes - `.qetl.status.file_path`.
FILENAME_PREFIX = STATUS_FILE_PREFIX
FILENAME_SUFFIX = STATUS_FILE_SUFFIX

#: `.qetl.status.status_states`.
STATES = STATUS_STATES

#: The keys this reader requires - deliberately a subset of what q writes,
#: STATUS_FIELDS (`.qetl.status.fields`); the test suite checks it is one.
FIELDS = (
    "worker",
    "instance_id",
    "state",
    "error",
    "updated_at",
    "source_version",
    "range_from",
    "range_to",
    "pid",
    "host",
    "run_id",
)

#: Keys q writes that this reader takes when present and reads as "" when not:
#: a file written before q recorded them (#2986, #3194, #3317, #3601) says nothing about
#: its pid space, mode or clip, which `liveness` and the sensor read as "unknown"
#: - a file with no `clipped_to` is judged by its state alone, as before.
OPTIONAL_FIELDS = ("pid_space", "proc_start", "mode", "clipped_to", "deadline")

#: A run in one of these states will not change again -
#: `.qetl.status.terminal_states`.
TERMINAL_STATES = STATUS_TERMINAL_STATES


class MalformedStatusFile(ValueError):
    """The file was readable but not what `.qetl.status.write_status`'s contract
    promises — missing field, non-JSON body, or an unrecognised state.

    Raised rather than silently coerced, because a sensor that guesses at a
    malformed file risks reporting Airflow-owned success or failure on data
    it could not actually parse — exactly the kind of invented fact the authority split
    forbids.
    """


@dataclass(frozen=True)
class WorkerStatus:
    """One worker instance's last reported status, as q wrote it."""

    worker: str
    instance_id: str
    state: str
    error: str | None
    updated_at: str
    source_version: str
    range_from: str
    range_to: str
    #: The q process that wrote the file, and the host it ran on.
    pid: int
    host: str
    #: The .qetl.run execution, or None before one opened (and on a rehearsal).
    run_id: str | None
    #: The writer's pid space (`.qetl.job.bounded.state.pid_space`), "" where it
    #: has none: two containers sharing a hostname do not share it (#2986).
    pid_space: str = ""
    #: Which process the writer's pid was (`.qetl.job.bounded.state.proc_start`), "" as above.
    proc_start: str = ""
    #: The run's mode (`.qetl.job.bounded.runtime.modes`: `run`, `dry_run`), ""
    #: when the writer could not say - so a rehearsal is not the run (#3194).
    mode: str = ""
    #: Where the run's plan cut the range short because the source is not
    #: complete after it, "" when it did not: an `idle`/`completed` run with it
    #: set left [clipped_to, range_to) uncovered (#3317).
    clipped_to: str = ""
    #: When the run's max_duration passes, "" for a run with no limit: a file still
    #: `running after it is a run stuck inside a window (#3601).
    deadline: str = ""

    @property
    def terminal(self) -> bool:
        return self.state in TERMINAL_STATES


#: A q timestamp or date: 2026.09.13, 2026.09.13D06:00, 2026.09.13D06:00:00.123456789 - the
#: spelling `uqs job backfill --from/--to` takes (uqs.timerange), time and fraction kept whole.
_Q_TIMESTAMP = re.compile(r"(\d{4})\.(\d{2})\.(\d{2})(?:D(\d{2}:\d{2}(?::\d{2}(?:\.\d{1,9})?)?))?")


def utc_instant(value: str | datetime) -> datetime:
    """An ISO-8601 string or datetime as an aware UTC datetime. q writes
    nanoseconds, which datetime cannot hold, so the fraction is cut to six
    digits; a value with no offset is UTC, as q's always is. A q timestamp
    (2026.09.13D06:00), as `uqs job backfill --from` takes, reads the same.
    Raises ValueError on a string that is no instant."""
    if isinstance(value, str):
        given = value
        q = _Q_TIMESTAMP.fullmatch(value.strip())
        if q:
            value = f"{q[1]}-{q[2]}-{q[3]}" + (f"T{q[4]}" if q[4] else "")
        date, _, frac = value.partition(".")
        tail = ""
        for sign in ("+", "-", "Z"):
            if sign in frac:
                cut = frac.index(sign)
                frac, tail = frac[:cut], frac[cut:]
                break
        try:
            value = datetime.fromisoformat(f"{date}.{frac[:6]}{tail}" if frac else date + tail)
        except ValueError:
            raise ValueError(
                f"{given!r} is not an instant - give an ISO-8601 date or time "
                "(2026-09-13T06:00) or a q timestamp (2026.09.13D06:00)"
            ) from None
    return value.replace(tzinfo=UTC) if value.tzinfo is None else value.astimezone(UTC)


def _text_or_none(value: Any) -> str | None:
    """A string field q writes "" for when it has none: a JSON null is none too,
    never the four characters "None"."""
    return None if value is None else (str(value).strip() or None)


def read_status_file(path: Path) -> WorkerStatus:
    """Parse one status file. Raises `MalformedStatusFile` on anything that
    does not match `.qetl.status.write_status`'s contract, rather than guessing.
    """
    try:
        raw: Any = json.loads(path.read_text(errors="replace"))
    except (OSError, ValueError) as exc:  # ValueError: bad JSON
        raise MalformedStatusFile(f"{path}: {type(exc).__name__}: {exc}") from exc

    if not isinstance(raw, dict):
        raise MalformedStatusFile(f"{path}: expected a JSON object, got {type(raw).__name__}")

    missing = [f for f in FIELDS if f not in raw]
    if missing:
        raise MalformedStatusFile(f"{path}: missing field(s): {', '.join(missing)}")

    state = str(raw["state"])
    if state not in STATES:
        raise MalformedStatusFile(
            f"{path}: unrecognised state {state!r}; known states are {', '.join(sorted(STATES))}"
        )

    # `str(None)` is the four-character string "None", so a JSON null here
    # would become an error message reading `state=failed: None` - and would
    # make `failure_reason`'s "no error string was recorded" fallback
    # unreachable, since the field would never be None again after parsing.
    #
    # `.qetl.status.write_status` cannot produce that today: it refuses a `failed`
    # state with an empty error, and writes "" rather than null otherwise.
    # This is about a file that did not come from it - hand-edited, or
    # written by a future producer - where the right reading of "no error" is
    # no error, not the word None.
    error = _text_or_none(raw["error"])

    # A value of the wrong shape is the same contract break as a missing key:
    # refused as MalformedStatusFile, never left to surface later as a bare
    # TypeError or ValueError from the sensor's comparisons (#3194).
    pid = raw["pid"]
    if isinstance(pid, bool) or not isinstance(pid, int):
        raise MalformedStatusFile(f"{path}: pid must be an integer, got {pid!r}")
    for key in ("updated_at", "range_from", "range_to"):
        try:
            utc_instant(str(raw[key]))
        except ValueError as exc:
            raise MalformedStatusFile(
                f"{path}: {key} must be an ISO-8601 instant, got {raw[key]!r}"
            ) from exc
    clipped_to = _text_or_none(raw.get("clipped_to")) or ""
    if clipped_to:
        try:
            utc_instant(clipped_to)
        except ValueError as exc:
            raise MalformedStatusFile(
                f"{path}: clipped_to must be an ISO-8601 instant or empty, got {clipped_to!r}"
            ) from exc
    deadline = _text_or_none(raw.get("deadline")) or ""
    if deadline:
        try:
            utc_instant(deadline)
        except ValueError as exc:
            raise MalformedStatusFile(
                f"{path}: deadline must be an ISO-8601 instant or empty, got {deadline!r}"
            ) from exc
    return WorkerStatus(
        worker=str(raw["worker"]),
        instance_id=str(raw["instance_id"]),
        state=state,
        error=error,
        updated_at=str(raw["updated_at"]),
        source_version=str(raw["source_version"]),
        range_from=str(raw["range_from"]),
        range_to=str(raw["range_to"]),
        pid=pid,
        host=str(raw["host"]),
        run_id=_text_or_none(raw["run_id"]),
        pid_space=_text_or_none(raw.get("pid_space")) or "",
        proc_start=_text_or_none(raw.get("proc_start")) or "",
        mode=_text_or_none(raw.get("mode")) or "",
        clipped_to=clipped_to,
        deadline=deadline,
    )


def status_file_path(directory: Path, instance_id: str) -> Path:
    """The path `.qetl.status.write_status` writes for *instance_id* — the one
    piece of the filename contract a sensor must know to find its file
    among a directory of many workers' instances.
    """
    return directory / f"{FILENAME_PREFIX}{instance_id}{FILENAME_SUFFIX}"
