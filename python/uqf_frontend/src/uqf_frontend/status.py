"""Reading the backfill status files q writes.

Backfill and Airflow task status is the one frontend requirement with no
gateway path: q writes it to disk and the Airflow operators read it there.
The chosen mechanism is to read those files directly rather than to call
Airflow's REST API, which keeps q authoritative for the facts the authority split says it
owns and adds no Airflow dependency to a frontend that should work without
one.

**The scope boundary this module refuses to cross.** Authority is split:
q owns process startup, source reads, query failures, checkpoints, run and
window counts, and coverage events; Airflow owns task ordering, scheduling,
retries, timeouts, concurrency and alerting. These files carry only the
first set, and this reader surfaces only what they carry. It never infers an
Airflow fact — a retry count, a queue position — from them, because that is
exactly the cross-layer inference the split forbids. A caller wanting those must
ask Airflow.

The format is defined by ``.qetl.status.write_status`` in
``src/etl/core/status.q``. Its states, fields and file name come from q
itself, generated into ``uqs.generated.q_facts`` (#1362, #1795).
"""

from __future__ import annotations

import json
import time
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from uqf_frontend import instants
from uqf_frontend.config import Settings
from uqf_frontend.errors import ValidationFailed

# Leaves of uqs, both importing nothing else from it: this module is on a
# read path, which must not load the orchestrator (see pyproject.toml).
from uqs.generated.q_facts import (
    STATUS_FIELDS,
    STATUS_FILE_PREFIX,
    STATUS_FILE_SUFFIX,
    STATUS_STATES,
    STATUS_TERMINAL_STATES,
)
from uqs.liveness import process_gone

#: Filename shape q writes (`.qetl.status.file_path`). The instance id is part
#: of it so two instances of one worker do not overwrite each other — which
#: also means a reader cannot identify a worker by filename alone, and must
#: read the body.
FILENAME_PREFIX = STATUS_FILE_PREFIX
FILENAME_SUFFIX = STATUS_FILE_SUFFIX

#: The lifecycle states ``.qetl.status.status_states`` defines. `idle` and
#: `completed` are both successful terminal outcomes and must not be
#: conflated: "ran, found no work" is not "ran, did work", and neither is a
#: failure. An orchestrator that cannot tell them apart retries a successful
#: no-op forever.
STATES = STATUS_STATES

#: Terminal states — a run in one of these will not change again.
TERMINAL_STATES = STATUS_TERMINAL_STATES

#: Every field the writer emits - `.qetl.status.fields`, from q itself.
FIELDS = STATUS_FIELDS

#: Fields a file written before q recorded them lacks, read as "none" (#3317).
OPTIONAL_FIELDS = ("clipped_to", "deadline", "pid_space", "mode")


@dataclass(frozen=True)
class WorkerStatus:
    """One worker instance's last reported status."""

    worker: str
    instance_id: str
    state: str
    source_version: str
    range_from: str
    range_to: str
    cursor: str | None
    rows_published: int
    #: Rows the source returned: 0 across a finished run is an empty run.
    rows_fetched: int
    windows_completed: int
    #: Reactions to this run's publications that have not succeeded: a dataset
    #: derived from it is stale, and the run reads `failed` (q's `partial`).
    reactions_owed: int
    error: str | None
    updated_at: str
    #: The q process that wrote it, and its host - see `abandoned`.
    pid: int
    host: str
    #: The .qetl.run execution; None before one opened, and on a rehearsal.
    run_id: str | None
    #: The writer's pid space - boot id and pid namespace, "" with no /proc: a
    #: container sharing this hostname numbers its pids apart (#2986, #3194).
    pid_space: str = ""
    #: The run's mode, `run` or `dry_run`; "" when the writer had none to give.
    mode: str = ""
    #: Where the run's plan cut the range short because the source is not
    #: complete after it; None when it did not (#3317). See `uncovered`.
    clipped_to: str | None = None
    #: When the run's max_duration passes; None for a run with no limit (#3601). A
    #: file still `running after it is stuck inside a window: see `past_deadline`.
    deadline: str | None = None
    #: Not terminal, and its process is provably gone: it will never record
    #: an outcome. Set by `read_dir`, which can check; see `_process_gone`.
    abandoned: bool = False
    #: Set when the file was readable but its contents were not what the
    #: writer's contract promises. Surfaced rather than raised, so one
    #: damaged file cannot blank the view for every healthy worker — the
    #: same rule the usage fan-out and fleet health both follow.
    warnings: list[str] = field(default_factory=list)

    @property
    def terminal(self) -> bool:
        return self.state in TERMINAL_STATES

    @property
    def dry_run(self) -> bool:
        """A rehearsal (#3194): it read its source and wrote nothing, so its
        `completed` is not coverage and is never counted or charted as one
        (FRONTPY-9)."""
        return self.mode == "dry_run"

    @property
    def uncovered(self) -> bool:
        """An `idle`/`completed` run whose plan stopped short of range_to: the
        source was not complete yet, so [clipped_to, range_to) holds no data
        (#3317). The Airflow sensor fails it and `uqs job backfill --wait` exits
        1 on it; this view counts it apart from the successes."""
        return (
            self.state in ("idle", "completed")
            and self.clipped_to is not None
            and instants.nanoseconds(self.clipped_to) < instants.nanoseconds(self.range_to)
        )

    @property
    def past_deadline(self) -> bool:
        """Not terminal and past the `deadline` q wrote (#3601): q looks at its
        max_duration between windows, so a run hung inside one never ends itself.
        `uqs job backfill --wait` and the Airflow sensor report it too."""
        return (
            not self.terminal
            and self.deadline is not None
            and instants.nanoseconds(self.deadline) < time.time_ns()
        )

    @property
    def ok(self) -> bool:
        """True unless the worker failed or left its range uncovered. `idle`
        counts as ok: it means the worker ran and correctly found nothing to do.
        """
        return self.state != "failed" and not self.uncovered


def status_directory(settings: Settings) -> Path | None:
    """The directory this view reads, by the rule the workers write by.

    `uqs.stack.runs.status_dir` is that rule (`$UQF_STATUS_DIR`, else
    `$TORQDATA/status`, as `.qetl.status.status_dir` in q), applied to the
    stack UQF_FRONTEND_STACK_ROOT names: no second setting that can send a
    worker started by POST /control/backfill to one directory and the
    `/ops/backfill` view to another (#1367, #1536). The directory is the one
    setenv.sh records - every bootstrap writes the one it started the workers
    with - and the rule itself only before the first bootstrap (#2038). With
    no stack root, None:
    the view reports itself unconfigured. Imported lazily, as control.py
    does, so a deployment without a stack root never loads uqs.stack.
    """
    if settings.stack_root is None:
        return None
    from uqf_frontend import control, stack
    from uqs.stack import runs

    paths = control._paths(settings)
    # As the stack's last bootstrap recorded it: the directory the workers
    # were started with, not whatever this process's environment says (#2038).
    recorded = stack.generated_setting(paths.generated_setenv, "UQF_STATUS_DIR")
    return Path(recorded) if recorded else runs.status_dir(paths)


def read_dir(directory: Path | None) -> tuple[list[WorkerStatus], list[dict[str, str]]]:
    """Read every status file in *directory*.

    Returns the statuses and a list of unreadable files with the reason.
    A malformed file is reported, never raised on, for the same reason
    `fleet.py` reports an unreachable process: one bad file must not hide
    nine good ones.

    Raises only when the directory itself is unusable, since that is a
    configuration fault the caller can act on rather than a data problem.
    """
    if directory is None:
        raise ValidationFailed(
            "backfill status needs UQF_FRONTEND_STACK_ROOT set to the stack whose workers "
            "write the status files (.qetl.status.status_dir in src/etl/core/status.q: "
            "$UQF_STATUS_DIR, else $TORQDATA/status)"
        )
    if not directory.is_dir():
        raise ValidationFailed(f"status directory does not exist: {directory}")

    statuses: list[WorkerStatus] = []
    unreadable: list[dict[str, str]] = []

    for path in sorted(directory.glob(f"{FILENAME_PREFIX}*{FILENAME_SUFFIX}")):
        try:
            parsed = _parse(path.read_text())
        except Exception as exc:
            # Deliberately broad: a truncated, empty or non-JSON file is a
            # data problem to report against that file, not an outage.
            unreadable.append({"file": path.name, "error": f"{type(exc).__name__}: {exc}"})
            continue
        statuses.append(replace(parsed, abandoned=_process_gone(parsed)))

    statuses.sort(key=lambda s: s.updated_at, reverse=True)
    return statuses, unreadable


def _parse(text: str) -> WorkerStatus:
    raw: Any = json.loads(text)
    if not isinstance(raw, dict):
        raise ValueError(f"expected a JSON object, got {type(raw).__name__}")

    missing = [f for f in FIELDS if f not in raw and f not in OPTIONAL_FIELDS]
    if missing:
        raise ValueError(f"missing field(s): {', '.join(missing)}")

    warnings: list[str] = []
    state = str(raw["state"])
    if state not in STATES:
        # Refused, so read_dir reports the file as unreadable beside the
        # others: the API and the browser type a state as one of STATES, and
        # a row carrying another failed the whole response (#2583). The
        # likeliest cause is a writer newer than this reader, so say so.
        raise ValueError(
            f"unrecognised state {state!r}; known states are {', '.join(sorted(STATES))} "
            "- likely a status writer newer than this reader"
        )

    if state == "failed" and not str(raw.get("error") or "").strip():
        warnings.append("state is 'failed' but no error was recorded")

    # q writes "" for absent strings and 0Np for an absent timestamp, which
    # .j.j renders as "". Normalise both to None so a caller does not have to
    # know q's null conventions.
    return WorkerStatus(
        worker=str(raw["worker"]),
        instance_id=str(raw["instance_id"]),
        state=state,
        source_version=str(raw["source_version"]),
        range_from=_instant(raw["range_from"]),
        range_to=_instant(raw["range_to"]),
        cursor=_instant_or_none(raw["cursor"]),
        rows_published=int(raw["rows_published"]),
        rows_fetched=int(raw["rows_fetched"]),
        windows_completed=int(raw["windows_completed"]),
        reactions_owed=int(raw["reactions_owed"]),
        error=_or_none(raw["error"]),
        updated_at=_instant(raw["updated_at"]),
        pid=int(raw["pid"]),
        host=str(raw["host"]),
        run_id=_or_none(raw["run_id"]),
        pid_space=str(raw.get("pid_space") or ""),
        mode=str(raw.get("mode") or ""),
        # absent from a file written before q recorded it: no clip (#3317)
        clipped_to=_instant_or_none(raw.get("clipped_to")),
        deadline=_instant_or_none(raw.get("deadline")),
        warnings=warnings,
    )


def _process_gone(status: WorkerStatus) -> bool:
    """A `starting`/`running` file whose process is provably dead.

    The heartbeat dies with its process, so without this a killed run read
    as running forever. Whether the process is gone is uqs.liveness's rule,
    the one `uqs job backfill --wait` and the Airflow sensor apply too (#1362):
    `updated_at` lets it see a recycled pid for what it is (#2652), and
    `pid_space` another container sharing this hostname (#2986, #3194).
    """
    return not status.terminal and process_gone(
        status.host, status.pid, status.updated_at, status.pid_space
    )


def _instant(value: Any) -> str:
    """A time the writer recorded, as the API sends every instant: UTC with
    its `Z` (#2104). `.j.j` gives a q timestamp no zone, and one shown without
    it could not be pasted back into the Backfill form, which requires one."""
    return instants.from_q(str(value))  # a ValueError, so the file reads as unreadable


def _instant_or_none(value: Any) -> str | None:
    """`_instant`, or None for q's null timestamp - which `.j.j` writes as ""."""
    text = _or_none(value)
    return None if text is None else _instant(text)


def _or_none(value: Any) -> str | None:
    if value is None:
        return None
    text = str(value).strip()
    return text or None


def summarise(statuses: list[WorkerStatus]) -> dict[str, int]:
    """Counts a backfill view leads with.

    `failed` is separate from `not terminal` on purpose: a worker still
    running is not a problem, and counting it as one would make the headline
    number meaningless during a normal backfill.

    Every worker is in exactly one of running, abandoned, completed, idle,
    uncovered, dry_run, failed and stopped, so they sum to `workers`;
    `uncovered` is an `idle`/`completed` run whose plan stopped short of its
    range because the source was not complete yet (#3317); `with_warnings`
    counts across them. A `stopped` run was counted nowhere (FRONT3-1), and
    a dry run that finished was counted `completed` or `idle` beside real
    work (FRONTPY-9): it is `dry_run` now. A dry run that failed or was
    stopped is still `failed` or `stopped` - that outcome is as real.
    """

    def finished(s: WorkerStatus, state: str) -> bool:
        return s.state == state and not s.dry_run and not s.uncovered

    return {
        "workers": len(statuses),
        "running": sum(1 for s in statuses if not s.terminal and not s.abandoned),
        "abandoned": sum(1 for s in statuses if s.abandoned),
        "completed": sum(1 for s in statuses if finished(s, "completed")),
        "idle": sum(1 for s in statuses if finished(s, "idle")),
        "uncovered": sum(1 for s in statuses if s.uncovered and not s.dry_run),
        "dry_run": sum(1 for s in statuses if s.dry_run and s.state in ("completed", "idle")),
        "failed": sum(1 for s in statuses if s.state == "failed"),
        "stopped": sum(1 for s in statuses if s.state == "stopped"),
        "with_warnings": sum(1 for s in statuses if s.warnings),
    }
