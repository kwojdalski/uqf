"""Maps a q worker's lifecycle state onto Airflow's poke vocabulary.

This is the authority boundary as code: the input is exactly what q wrote
(`status_reader.WorkerStatus`) and the output is exactly Airflow's own poke
contract (pending / success / failure) — nothing here invents a retry
count, a queue position, a timeout, or any other fact q's status file does
not carry. A caller wanting those Airflow-owned facts must ask Airflow, not
this module.
"""

from __future__ import annotations

from enum import Enum, auto

from uqf_airflow_provider.q_facts import STATUS_SUCCESS_STATES
from uqf_airflow_provider.status_reader import WorkerStatus, utc_instant


class PokeOutcome(Enum):
    """Airflow's own sensor contract: keep polling, mark the task
    succeeded, or fail it outright (`AirflowFailException`, not a plain
    return, per Airflow's own convention for "will never become true").
    """

    PENDING = auto()
    SUCCESS = auto()
    FAILURE = auto()


#: `idle` (ran, found nothing to do) and `completed` (ran, did work) are
#: both q-side successes: the states the worker's process exits 0 for, as
#: generated from `.qetl.job.bounded.exit_code` (#1362). Neither may be
#: conflated with `failed`, and Airflow has no business telling them apart
#: further than "the task instance succeeded".
_SUCCESS_STATES = STATUS_SUCCESS_STATES


def uncovered_tail(status: WorkerStatus) -> bool:
    """Did a run q reports as a success leave the end of its range uncovered?

    The plan stops at what the source vouches for (`complete_through`), and a
    run against a source that lags ends `idle` (nothing before the cut) or
    `completed` (only the windows before it) - q-side successes, exit 0, that
    say nothing about [clipped_to, range_to). The file's `clipped_to` does
    (#3317). A file without one is judged by its state alone.
    """
    return (
        status.state in _SUCCESS_STATES
        and bool(status.clipped_to)
        and utc_instant(status.clipped_to) < utc_instant(status.range_to)
    )


def translate(status: WorkerStatus) -> PokeOutcome:
    """The whole mapping. `starting`/`running` are not terminal, so the
    sensor must keep polling; `idle`/`completed` succeed - unless the plan was
    clipped short of range_to (`uncovered_tail`), which FAILS: downstream
    tasks would otherwise run on a range that holds no data, or only part of
    it, and the file will never change (the process has exited), so pending
    would only wait out Airflow's timeout and then fail without the reason.
    The task is re-run once the source has caught up. `failed` (any other
    terminal state, `stopped` - an operator stopped the run between two
    windows - included) fails
    the task outright rather than exhausting the sensor's own retry
    budget on an outcome q has already reported as final — Airflow's task
    retry is a distinct concern from q's transport retry (see
    `src/etl/core/worker_runtime.q`'s note resolving that split), and a
    sensor that let a q-reported `failed` keep pending would blur the two.
    """
    if uncovered_tail(status):
        return PokeOutcome.FAILURE
    if status.state in _SUCCESS_STATES:
        return PokeOutcome.SUCCESS
    if status.terminal:
        return PokeOutcome.FAILURE
    return PokeOutcome.PENDING


def failure_reason(status: WorkerStatus) -> str:
    """The message to raise Airflow's task-fail exception with. Carries only
    what q wrote (`error`, `worker`, `instance_id`, `pid`, `host`) — never a
    task-ordering or retry detail, since q's file has none to give.

    A file that is not terminal reaches here only when its process is gone
    (see `sensor.process_gone`): q never got to record an outcome, so the
    message says that, and where its log is, rather than inventing an error.
    """
    who = f"{status.worker}/{status.instance_id}"
    if not status.terminal:
        return (
            f"{who} reported state={status.state}, but its process (pid {status.pid} on "
            f"{status.host}) is gone - it was killed or crashed before recording an "
            f"outcome; see `uqs logs {status.instance_id}`"
        )
    if uncovered_tail(status):
        return (
            f"{who} reported state={status.state}, but its plan stopped at "
            f"{status.clipped_to}, short of range_to {status.range_to}: the source is not "
            "complete after it, so the rest of the range is not covered - re-run the task "
            "once the source has caught up"
        )
    detail = status.error or "no error string was recorded"
    return f"{who} reported state={status.state}: {detail}"
