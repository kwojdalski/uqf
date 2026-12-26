"""The authority boundary, exercised directly: this mapping may only ever look at
`state` and `error` — the q-owned facts — and must never surface an
Airflow-owned concept (retry count, queue position, timeout, concurrency).
"""

from __future__ import annotations

import dataclasses
from datetime import UTC, datetime

import pytest

from uqf_airflow_provider.q_facts import STATUS_FIELDS, STATUS_STATES
from uqf_airflow_provider.status_reader import WorkerStatus
from uqf_airflow_provider.translate import PokeOutcome, failure_reason, past_deadline, translate

AIRFLOW_OWNED_FIELDS = {"retries", "try_number", "timeout", "concurrency", "queue"}


def make_status(state: str, error: str | None = None) -> WorkerStatus:
    return WorkerStatus(
        worker="markout_backfill",
        instance_id="crypto_markout1",
        state=state,
        error=error,
        updated_at="2026-09-15T18:41:14.475818000",
        source_version="v1",
        range_from="2026-09-13T00:00:00.000000000",
        range_to="2026-09-14T00:00:00.000000000",
        pid=4242,
        host="qhost",
        run_id=None,
    )


def test_starting_and_running_are_pending():
    assert translate(make_status("starting")) is PokeOutcome.PENDING
    assert translate(make_status("running")) is PokeOutcome.PENDING


def test_idle_and_completed_are_both_success():
    """ "ran, found no work" (idle) is as successful as "ran, did
    work" (completed) — neither may read as pending or failed.
    """
    assert translate(make_status("idle")) is PokeOutcome.SUCCESS
    assert translate(make_status("completed")) is PokeOutcome.SUCCESS


def test_failed_is_failure():
    assert translate(make_status("failed", error="boom")) is PokeOutcome.FAILURE


def test_failure_reason_carries_only_q_owned_fields():
    """The whole message, not a blacklist of five words: anything beyond what q
    wrote - an attempt count, a retry delay, a pool - is a difference (#3194)."""
    status = make_status("failed", error="source read failed: connection refused")
    reason = failure_reason(status)
    assert reason == (
        "markout_backfill/crypto_markout1 reported state=failed: "
        "source read failed: connection refused"
    )
    for field in AIRFLOW_OWNED_FIELDS:
        assert field not in reason


#: Each WorkerStatus field but `state`, and a second value for it.
_OTHER_VALUES = {
    "worker": "other_backfill",
    "instance_id": "other1",
    "error": "something",
    "updated_at": "2000-01-01T00:00:00.000000000",
    "source_version": "v9",
    "range_from": "2000-01-01T00:00:00.000000000",
    "range_to": "2000-01-02T00:00:00.000000000",
    "pid": 1,
    "host": "elsewhere",
    "run_id": "0f1e2d3c-0000-0000-0000-000000000001",
    "pid_space": "boot-b/pid:[2]",
    "proc_start": "boot-b/7",
    "mode": "dry_run",
}


@pytest.mark.parametrize("state", STATUS_STATES)
def test_the_outcome_is_the_state_alone(state):
    """`translate` looks at `state` only - and, for a success, at whether its
    plan was clipped short of the range (`clipped_to`, tested below, #3317):
    changing any other field of the file changes nothing. A mapping that
    consulted the host or pid would be inventing a fact the state does not
    carry (#3194)."""
    base = make_status(state, error="boom")
    others = {f.name for f in dataclasses.fields(WorkerStatus)} - {
        "state",
        "clipped_to",
        "deadline",
    }  # the deadline is the sensor's, `past_deadline`
    assert others == set(_OTHER_VALUES), "a new WorkerStatus field needs a second value here"
    for name, value in _OTHER_VALUES.items():
        changed = dataclasses.replace(base, **{name: value})
        assert translate(changed) is translate(base), f"{state}: {name} changed the outcome"


@pytest.mark.parametrize("state", STATUS_STATES)
def test_a_clip_short_of_range_to_fails_a_success_and_changes_nothing_else(state):
    """A success whose plan stopped before range_to left the tail uncovered
    (#3317); a clip at range_to covers it, and any other state is its own."""
    base = make_status(state, error="boom")
    short = dataclasses.replace(base, clipped_to="2026-09-13T12:00:00.000000000")
    at_end = dataclasses.replace(base, clipped_to=base.range_to)
    assert translate(at_end) is translate(base)
    if state in ("idle", "completed"):
        assert translate(short) is PokeOutcome.FAILURE
        assert "is not covered" in failure_reason(short)
    else:
        assert translate(short) is translate(base)


def test_failure_reason_without_an_error_string_still_says_something():
    status = make_status("failed", error=None)
    reason = failure_reason(status)
    assert "no error string was recorded" in reason


def test_worker_status_dataclass_exposes_no_airflow_owned_field():
    """Asserted at the type level, not just the reason string: the dataclass
    itself must not grow a retries/timeout/queue attribute over time, which
    would let some future caller read an Airflow fact off a q file.
    """
    field_names = set(WorkerStatus.__dataclass_fields__)
    assert field_names.isdisjoint(AIRFLOW_OWNED_FIELDS)
    # and positively: every field is a key q writes (`.qetl.status.fields`)
    assert field_names <= set(STATUS_FIELDS), field_names - set(STATUS_FIELDS)


def test_past_deadline_is_a_run_that_has_not_ended_after_its_deadline():
    """`translate` leaves the deadline to the sensor, which reports a run still going after it
    (#3601); a finished run, one with no deadline, or one before it, is never late."""
    now = datetime(2026, 9, 15, 12, 0, tzinfo=UTC)
    late = "2026-09-15T11:00:00.000000000"
    soon = "2026-09-15T13:00:00.000000000"
    running = make_status("running")
    assert past_deadline(dataclasses.replace(running, deadline=late), now)
    assert not past_deadline(dataclasses.replace(running, deadline=soon), now)
    assert not past_deadline(dataclasses.replace(running, deadline=""), now)
    assert not past_deadline(dataclasses.replace(make_status("completed"), deadline=late), now)
