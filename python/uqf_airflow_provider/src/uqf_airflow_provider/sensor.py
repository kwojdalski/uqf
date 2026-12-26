"""The Airflow-facing adapter: a sensor that pokes one q worker instance's
status file and reports it in Airflow's own vocabulary.

Airflow is optional here: this module has no
`import airflow` at module scope anywhere, so it is importable — and this
whole package testable — with Airflow not installed at all. The real
Airflow class is only assembled inside `build_sensor_class()`, which a DAG
author calls from an environment that actually has Airflow; calling it
without Airflow installed raises the plain `ModuleNotFoundError` Python
already gives, which is the correct failure (a DAG genuinely cannot run
without Airflow) rather than one this package should paper over.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Any

from uqf_airflow_provider import liveness
from uqf_airflow_provider.q_facts import FIXTURE_TAG, REVISION_TAG, RUN_MODES
from uqf_airflow_provider.status_reader import (
    MalformedStatusFile,
    WorkerStatus,
    read_status_file,
    status_file_path,
)
from uqf_airflow_provider.status_reader import utc_instant as _utc
from uqf_airflow_provider.translate import PokeOutcome, failure_reason, past_deadline, translate


def _untagged(version: str) -> str:
    """A status file's `source_version` without the tags the runtime appends:
    `v1@r2~fixture` -> `v1`, the release the DAG named (#1315). Only a
    trailing `@r<digits>`, as `.qetl.job.bounded.runtime.run_version` appends
    it: `v1.2@rc+3` is a release of its own, kept whole (#3194). The same rule
    as `uqs.stack.runs.untagged`."""
    bare = version.removesuffix(FIXTURE_TAG)
    return re.sub(rf"{re.escape(REVISION_TAG)}\d+$", "", bare)


@dataclass(frozen=True)
class ExpectedRun:
    """The run a sensor waits for - what the DAG asked q to do.

    REQUIRED, because one status file per instance is rewritten by every run:
    without it the first poke, landing before the new process has written
    `starting`, read the PREVIOUS run's `completed` and succeeded - or its
    `failed`, and failed an Airflow retry before q had started. A file whose
    source_version or range differs belongs to another run, and is PENDING.

    `source_version` is the release the DAG launched the worker with (`v1`);
    the file records it tagged - `v1~fixture` for a run on the fixture,
    `v1@r2` under the worker's declared revision - and matches untagged.

    `not_before` covers the case the spec cannot: a re-run of the SAME range -
    an Airflow clear, a retry, a backfill reset - where the last run's file
    matches. A file last written before it is the old run's. It is REQUIRED
    too (#3317): a DAG cannot know at authoring time that a run will never be
    cleared, and without it a re-run succeeded on the previous run's
    `completed` before the new worker wrote anything. Pass when the launch
    happened - in a DAG, the start of the task that launched the worker, e.g.
    `{{ dag_run.get_task_instance('<launch task>').start_date }}`. Never the
    sensor's own `{{ ti.start_date }}`: the sensor starts after the launch, so
    a worker that finished first would be pending until Airflow's timeout.

    `mode` is the mode the DAG launched it in, `run` unless it asked for a
    rehearsal (`dry_run`). A file recording another mode is another run's: a
    rehearsal that `completed` published nothing, and must not succeed the
    task that waits for the run (#3194). A file that records no mode - its
    writer could not resolve one - is judged on the rest, as before. `dry-run`,
    as `uqs job backfill --mode` spells it, is `dry_run`; any other mode q does
    not have is refused, never waited on forever.
    """

    source_version: str
    range_from: datetime
    range_to: datetime
    not_before: datetime
    mode: str = "run"

    def __post_init__(self) -> None:
        mode = self.mode.strip().replace("-", "_")
        if mode not in RUN_MODES:
            raise ValueError(
                f"mode {self.mode!r} is not a run mode - one of {', '.join(RUN_MODES)}"
            )
        object.__setattr__(self, "mode", mode)


def is_expected_run(status: WorkerStatus, expect: ExpectedRun) -> bool:
    """Was this file written by the run `expect` describes?"""
    if _untagged(status.source_version) != expect.source_version:
        return False
    if status.mode and status.mode != expect.mode:
        return False
    if _utc(status.range_from) != _utc(expect.range_from):
        return False
    if _utc(status.range_to) != _utc(expect.range_to):
        return False
    return _utc(status.updated_at) >= _utc(expect.not_before)


def superseded(status: WorkerStatus, expect: ExpectedRun) -> bool:
    """Is this another run's file, written since `expect`'s launch? A later run of the
    instance rewrote the one status file before this run's outcome was read, or the
    sensor names a run the launch did not start: either way this run's file will never
    come back, and waiting would last until Airflow's timeout (hunt1220 airflow #1)."""
    return not is_expected_run(status, expect) and _utc(status.updated_at) >= _utc(
        expect.not_before
    )


def superseded_reason(status: WorkerStatus, expect: ExpectedRun) -> str:
    """The FAILURE message for a `superseded` file: what it names against what was expected."""
    return (
        f"{status.worker}/{status.instance_id}'s status file now describes another run - "
        f"{status.source_version} [{status.range_from}, {status.range_to}) mode "
        f"{status.mode or '?'}, state={status.state}, written {status.updated_at} - not "
        f"{expect.source_version} [{expect.range_from.isoformat()}, "
        f"{expect.range_to.isoformat()}) mode {expect.mode}, launched at "
        f"{expect.not_before.isoformat()}: a later run rewrote it before this run's outcome "
        "was read, or the sensor does not name the run the launch started. This run's "
        f"outcome is in the run ledger: `uqs job runs list` (worker {status.worker})"
    )


def process_gone(status: WorkerStatus) -> bool:
    """Is the process that wrote this non-terminal file provably dead?

    Only provable on the host that ran it: another host's pid says nothing
    here, so that is not gone - the sensor keeps waiting, as before. The rule
    is `liveness.process_gone`, a copy of uqs.liveness held equal to it; the
    file's `updated_at` lets it tell a recycled pid from the writer (#2652),
    and its `pid_space` another container sharing this hostname (#2986, #3194).
    """
    return not status.terminal and liveness.process_gone(
        status.host, status.pid, status.updated_at, status.pid_space, status.proc_start
    )


def poke_worker_status(
    status_dir: Path, worker: str, instance_id: str, expect: ExpectedRun
) -> PokeOutcome:
    """The framework-agnostic half of a poke: read the file, check it is the
    expected run's, translate the state. Used directly by tests (no Airflow
    needed); the sensor class `build_sensor_class()` assembles calls `poke`,
    which also hands back the file the outcome was decided on.
    """
    return poke(status_dir, worker, instance_id, expect)[0]


def poke(
    status_dir: Path, worker: str, instance_id: str, expect: ExpectedRun
) -> tuple[PokeOutcome, WorkerStatus | None]:
    """`poke_worker_status`'s outcome, and the status file as it was read to
    decide it (None when there was none). A FAILURE's reason is that file's:
    reading it again could find the next run's rewrite - another state, another
    error, or a file that is no longer a failure at all (OPSSCR-8).

    A file that does not exist yet is `PENDING`, not an error: q may not
    have written its first `starting` status yet, which is a normal part
    of a worker's startup, not a malformed file. Nor is another run's file
    written before the launch; one written since is FAILURE (`superseded`).
    A `starting`/`running` file whose process is gone is FAILURE: no outcome
    will ever be written, and waiting would last until Airflow's timeout. The
    file is read again before that: the worker may have written its outcome
    and exited between the read and the check, and that outcome is the run's.
    """
    path = status_file_path(status_dir, instance_id)
    if not path.is_file():
        return PokeOutcome.PENDING, None
    status = read_status_file(path)
    if status.worker != worker:
        # Guards against a filename collision across two differently-named
        # workers sharing an instance id — a data problem worth raising
        # loudly rather than silently pretending it is a different worker's
        # PENDING file.
        raise MalformedStatusFile(
            f"{path}: expected worker={worker!r}, file says worker={status.worker!r}"
        )
    if superseded(status, expect):
        return PokeOutcome.FAILURE, status
    if not is_expected_run(status, expect):
        return PokeOutcome.PENDING, status
    if process_gone(status):
        again = read_status_file(path)
        if again.terminal and is_expected_run(again, expect):
            return translate(again), again
        return PokeOutcome.FAILURE, status
    if past_deadline(status):
        # still `running after its max_duration: stuck in a window, where q never looks (#3601)
        return PokeOutcome.FAILURE, status
    return translate(status), status


def launched_at(not_before: str | datetime | None) -> datetime:
    """The sensor's `not_before` as an instant, refusing one that is missing.

    A template that rendered to nothing (a misspelled task id, say) would
    otherwise drop the one check that tells a re-run from the run before it
    (#3317), so it is refused by name rather than read as "any time".
    """
    # "None" is what Airflow's text rendering gives a null: a launching task that has
    # not started has no start_date (E15)
    if (
        not_before is None
        or (isinstance(not_before, str) and not not_before.strip())
        or (isinstance(not_before, str) and not_before.strip() == "None")
    ):
        raise ValueError(
            "not_before is required: pass when the task that launched the worker started, "
            "e.g. {{ dag_run.get_task_instance('<launch task>').start_date }} - without it "
            "a re-run of the same range would succeed on the previous run's status file"
        )
    try:
        return _utc(not_before)
    except ValueError as exc:
        raise ValueError(
            f"not_before {not_before!r} is not a time ({exc}): pass when the task that "
            "launched the worker started, e.g. "
            "{{ dag_run.get_task_instance('<launch task>').start_date }}"
        ) from None


def build_sensor_class() -> type[Any]:
    """Build and return `QWorkerStatusSensor`, importing Airflow only now.

    Deferred so that importing `uqf_airflow_provider.sensor` — including
    everything above this function — never requires Airflow to be
    installed. Call this from DAG code, which already runs inside an
    Airflow environment by definition.
    """
    # `ty: ignore` here is the intended consequence of Airflow being
    # optional, not a workaround: the package deliberately does not depend on
    # apache-airflow, so these modules genuinely cannot resolve
    # in this environment and a type checker is right to say so. Narrow and
    # per-line rather than a rule-wide relaxation - the same treatment as
    # logger/core.py's deliberate read of loguru's private _core.
    #
    # If this ever becomes resolvable it means someone added Airflow as a
    # hard dependency, and these two lines failing to need the suppression is
    # the signal to go and undo that.
    from airflow.exceptions import AirflowFailException  # ty: ignore[unresolved-import]
    from airflow.sensors.base import BaseSensorOperator  # ty: ignore[unresolved-import]

    class QWorkerStatusSensor(BaseSensorOperator):
        """Waits for one q worker instance to reach a terminal state.

        Reads `.qetl.status.write_status`'s output directly (the chosen
        mechanism — see the package README) and never queries q or
        Airflow's own metadata database for the worker's state: the file
        is the single source of truth this sensor trusts.
        """

        #: Rendered by Airflow before poke, so a DAG passes the range as
        #: "{{ data_interval_start }}" rather than computing it.
        template_fields = ("source_version", "range_from", "range_to", "not_before", "mode")

        def __init__(
            self,
            *,
            status_dir: str | Path,
            worker: str,
            instance_id: str,
            source_version: str,
            range_from: str | datetime,
            range_to: str | datetime,
            not_before: str | datetime,
            mode: str = "run",
            **kwargs: Any,
        ) -> None:
            super().__init__(**kwargs)
            self.status_dir = Path(status_dir)
            self.worker = worker
            self.instance_id = instance_id
            self.source_version = source_version
            self.range_from = range_from
            self.range_to = range_to
            self.not_before = not_before
            self.mode = mode

        def poke(self, context: Any) -> bool:
            expect = ExpectedRun(
                source_version=self.source_version,
                range_from=_utc(self.range_from),
                range_to=_utc(self.range_to),
                not_before=launched_at(self.not_before),
                mode=self.mode,
            )
            outcome, status = poke(self.status_dir, self.worker, self.instance_id, expect)
            if outcome is PokeOutcome.FAILURE and status is not None:
                # the file the outcome was decided on, never a second read (OPSSCR-8)
                raise AirflowFailException(
                    superseded_reason(status, expect)
                    if superseded(status, expect)
                    else failure_reason(status)
                )
            return outcome is PokeOutcome.SUCCESS

    return QWorkerStatusSensor
