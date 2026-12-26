"""Tests for the Airflow-facing sensor.

WHY THIS FILE EXISTS. `scripts/test.py coverage` reported sensor.py at 0%.
It is the whole integration point - the thing an Airflow DAG actually
instantiates - and nothing executed a line of it.

THE AWKWARD PART, and how it is handled. Airflow is deliberately NOT a
dependency of this package: the module has no
`import airflow` at module scope, so it stays importable without it. That
also means the sensor CLASS cannot be built in this environment by ordinary
means, which is presumably why it went untested.

So `build_sensor_class` is tested two ways:

  * called with Airflow genuinely absent, it must raise the plain
    ModuleNotFoundError its docstring promises - a DAG cannot run without
    Airflow, and papering over that would hide a real misconfiguration.
  * called with a MINIMAL fake airflow in sys.modules, the class it builds
    is exercised for real. The fake supplies only the two names the module
    imports, so what is under test is this repository's code and not a
    simulation of Airflow's.

The `poke` method's FAILURE path - reading the file a second time and
raising Airflow's task-fail exception - is the reason to bother. It is the
only place the q-side error string reaches Airflow, and it had never run.
"""

from __future__ import annotations

import json
import os
import socket
import subprocess
import sys
import types
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import pytest

from uqf_airflow_provider.sensor import (
    FIXTURE_TAG,
    REVISION_TAG,
    ExpectedRun,
    _untagged,
    build_sensor_class,
    launched_at,
    poke,
    poke_worker_status,
    superseded_reason,
)
from uqf_airflow_provider.status_reader import MalformedStatusFile, status_file_path, utc_instant
from uqf_airflow_provider.translate import PokeOutcome, failure_reason

WORKER = "markout_backfill"
INSTANCE = "crypto_markout1"

ETL_CORE_Q = Path(__file__).resolve().parents[3] / "src" / "etl" / "core"


#: The run every test's sensor waits for, and every file's default spec.
EXPECT = ExpectedRun(
    source_version="v1",
    range_from=datetime(2026, 9, 13, tzinfo=UTC),
    range_to=datetime(2026, 9, 14, tzinfo=UTC),
    not_before=datetime(2026, 9, 14, tzinfo=UTC),
)


#: An `updated_at` before EXPECT's launch: a file the previous run left.
BEFORE_LAUNCH = "2026-09-13T18:00:00.000000000"


def _dead_pid() -> int:
    """A pid that existed and has exited - reaped, so nothing holds it."""
    proc = subprocess.Popen([sys.executable, "-c", "pass"])  # noqa: S603
    proc.wait()
    return proc.pid


def written_now() -> str:
    """`updated_at` as q writes it, at this moment: a file this live process
    wrote. One dated before the process started would name a recycled pid,
    which reads as gone (#2652)."""
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%S.%f000")


def write_status(
    directory: Path,
    *,
    state: str,
    worker: str = WORKER,
    error=None,
    pid: int | None = None,
    host: str | None = None,
    **spec: str,
) -> Path:
    """A status file as q writes it; by default written by THIS live process,
    for EXPECT's run."""
    path = status_file_path(directory, INSTANCE)
    payload = {
        "worker": worker,
        "instance_id": INSTANCE,
        "state": state,
        "error": error,
        "updated_at": "2026-09-15T18:41:14.475818000",
        "source_version": "v1",
        "range_from": "2026-09-13T00:00:00.000000000",
        "range_to": "2026-09-14T00:00:00.000000000",
        "pid": os.getpid() if pid is None else pid,
        "host": socket.gethostname().lower() if host is None else host,
        "pid_space": "",
        "proc_start": "",
        "run_id": "",
        "mode": "run",
        "clipped_to": "",
        "deadline": "",
    }
    payload.update(spec)
    path.write_text(json.dumps(payload))
    return path


# ------------------------------------------------------ poke_worker_status


def test_a_missing_file_is_pending_not_an_error(tmp_path):
    """q may not have written its first `starting` status yet. That is a
    normal part of startup, and a sensor that failed the task over it would
    make every DAG flaky at exactly the moment the worker was fine."""
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING


def test_a_running_worker_is_pending(tmp_path):
    write_status(tmp_path, state="running", updated_at=written_now())
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING


@pytest.mark.parametrize("state", ["completed", "idle"])
def test_both_terminal_successes_are_success(tmp_path, state):
    """Reaching the sensor: "ran, found no work" is as successful as
    "ran, did work"."""
    write_status(tmp_path, state=state)
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


def test_a_failed_worker_is_failure(tmp_path):
    write_status(tmp_path, state="failed", error="source unreachable")
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.FAILURE


def test_a_file_naming_a_different_worker_is_refused_loudly(tmp_path):
    """A filename collision between two differently-named workers sharing an
    instance id is a data problem. Treating it as another worker's PENDING
    file would make the sensor wait forever on a file that will never be
    about it."""
    write_status(tmp_path, state="running", worker="someone_else")
    with pytest.raises(MalformedStatusFile, match="expected worker"):
        poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT)


def test_the_sensor_reads_the_path_the_q_side_writes(tmp_path):
    """The filename contract is the entire coupling between q and Airflow.
    Asserted through status_file_path rather than by spelling the name here,
    so this test cannot drift from the writer."""
    path = write_status(tmp_path, state="completed")
    assert path.name.startswith("airflow_status_")
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


# ---------------------------------------------- whose run, and is it alive


@pytest.mark.parametrize(
    "spec",
    [
        {"source_version": "v0"},
        {"range_from": "2026-09-12T00:00:00.000000000"},
        {"range_to": "2026-09-15T00:00:00.000000000"},
    ],
)
@pytest.mark.parametrize("state", ["completed", "failed"])
def test_the_previous_runs_terminal_file_is_pending_not_its_outcome(tmp_path, spec, state):
    """One file per instance, rewritten by every run: a poke landing before
    the new process wrote `starting` read the last run's outcome as this
    one's - success before q began, or a retry failed by the old error."""
    write_status(tmp_path, state=state, error="old", updated_at=BEFORE_LAUNCH, **spec)
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING


@pytest.mark.parametrize("state", ["starting", "running", "completed", "failed"])
def test_another_runs_file_written_since_the_launch_fails_naming_both_runs(tmp_path, state):
    """hunt1220 airflow #1: a later run rewrote the one status file before this run's outcome
    was read, and the sensor waited for a file that would never come back until Airflow's
    timeout, with no reason."""
    write_status(tmp_path, state=state, error="new", range_from="2026-09-14T00:00:00.000000000",
                 range_to="2026-09-15T00:00:00.000000000")  # fmt: skip
    outcome, status = poke(tmp_path, WORKER, INSTANCE, EXPECT)
    assert outcome is PokeOutcome.FAILURE and status is not None
    reason = superseded_reason(status, EXPECT)
    assert "now describes another run - v1 [2026-09-14T00:00:00" in reason
    assert "not v1 [2026-09-13T00:00:00+00:00" in reason and "uqs job runs" in reason


@pytest.mark.parametrize("recorded", ["v1~fixture", "v1@r2", "v1@r2~fixture"])
def test_the_release_the_worker_records_tagged_is_the_one_the_dag_named(tmp_path, recorded):
    """#1315: the DAG launches `v1`; the worker records `v1~fixture` on the
    fixture (#1082) or `v1@r2` under its declared revision (#1097). Compared
    verbatim, no file ever matched and the sensor stayed PENDING until its
    own timeout for a run whose file said `completed`."""
    write_status(tmp_path, state="completed", source_version=recorded)
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


def test_a_tagged_file_for_another_release_is_still_pending(tmp_path):
    write_status(tmp_path, state="completed", source_version="v2~fixture", updated_at=BEFORE_LAUNCH)
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING


def test_untagged_strips_what_the_q_runtime_appends():
    """The tags are q's, generated into this package's q_facts (#1368); the
    order `run_version` appends them in is gated by its own @eg."""
    assert _untagged(f"v1{REVISION_TAG}2{FIXTURE_TAG}") == "v1"
    assert _untagged(f"v1{FIXTURE_TAG}") == "v1"
    assert _untagged("v1") == "v1"


@pytest.mark.parametrize(
    ("recorded", "release"),
    [
        ("v1.2@rc+3", "v1.2@rc+3"),
        ("v1.2@rc+3~fixture", "v1.2@rc+3"),
        ("v1.2@rc+3@r2~fixture", "v1.2@rc+3"),
        ("v1@r2", "v1"),
        ("v1@release", "v1@release"),
    ],
)
def test_a_release_that_holds_the_revision_tag_is_kept_whole(tmp_path, recorded, release):
    """Only a trailing `@r<digits>` is q's revision: `split("@r")` cut
    `v1.2@rc+3` to `v1.2`, no file matched the release the DAG named, and the
    sensor stayed PENDING until Airflow's timeout (#3194)."""
    assert _untagged(recorded) == release
    write_status(tmp_path, state="completed", source_version=recorded)
    expect = ExpectedRun(release, EXPECT.range_from, EXPECT.range_to, EXPECT.not_before)
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, expect) is PokeOutcome.SUCCESS


def test_both_copies_of_the_untagging_rule_agree():
    """uqs.stack.runs.untagged is the operator's side of the same rule."""
    from uqs.stack.runs import untagged

    for version in ("v1", "v1~fixture", "v1@r2~fixture", "v1.2@rc+3", "v1.2@rc+3@r12~fixture"):
        assert _untagged(version) == untagged(version), version


def test_a_retry_of_the_same_range_ignores_a_file_written_before_it(tmp_path):
    """The spec cannot tell a retry from the run it retries; not_before can."""
    write_status(tmp_path, state="failed", error="the first attempt's error")
    retry = ExpectedRun(
        source_version="v1",
        range_from=EXPECT.range_from,
        range_to=EXPECT.range_to,
        not_before=datetime(2026, 9, 15, 19, 0, tzinfo=UTC),
    )
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, retry) is PokeOutcome.PENDING
    write_status(tmp_path, state="completed", updated_at="2026-09-15T19:05:00.000000000")
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, retry) is PokeOutcome.SUCCESS


def test_not_before_is_required_so_a_rerun_never_succeeds_on_the_last_runs_file(tmp_path):
    """An Airflow clear of the same interval found the previous run's
    `completed` file, which matches the spec, and succeeded before the new
    worker wrote anything (#3317): not_before is no longer optional."""
    with pytest.raises(TypeError, match="not_before"):
        ExpectedRun("v1", EXPECT.range_from, EXPECT.range_to)  # ty: ignore[missing-argument]
    write_status(tmp_path, state="completed", updated_at="2026-12-02T01:00:00.000000000")
    rerun = ExpectedRun("v1", EXPECT.range_from, EXPECT.range_to, datetime(2026, 12, 3, tzinfo=UTC))
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, rerun) is PokeOutcome.PENDING


@pytest.mark.parametrize("rendered", [None, "", "  ", "None", " None "])
def test_a_not_before_that_rendered_to_nothing_is_refused_by_name(rendered):
    """A template naming the wrong task renders empty: read as "any time", it
    would drop the one check that tells a re-run from the run before it."""
    with pytest.raises(ValueError, match="not_before is required"):
        launched_at(rendered)


def test_a_not_before_that_is_no_time_names_not_before(tmp_path):
    """E15: the operator saw a date-parsing error naming neither the field nor the
    launching task."""
    with pytest.raises(ValueError, match="not_before 'yesterday' is not a time"):
        launched_at("yesterday")


def test_not_before_reads_however_the_dag_spells_it():
    assert launched_at("2026-09-14T09:00:00+02:00") == datetime(2026, 9, 14, 7, tzinfo=UTC)


@pytest.mark.parametrize(
    ("state", "clipped_to"),
    [("idle", "2026-09-13T00:00:00.000000000"), ("completed", "2026-09-13T12:00:00.000000000")],
)
def test_a_success_whose_plan_was_clipped_short_of_range_to_fails(tmp_path, state, clipped_to):
    """The source was not complete yet, so the plan stopped at clipped_to and
    the run ended `idle` (nothing before it) or `completed` (the windows
    before it). Downstream tasks must not run on [clipped_to, range_to),
    which holds no data, and the exited worker will never rewrite the file -
    so FAILURE, with the reason, not SUCCESS or a PENDING that waits out the
    timeout (#3317)."""
    write_status(tmp_path, state=state, clipped_to=clipped_to)
    outcome, status = poke(tmp_path, WORKER, INSTANCE, EXPECT)
    assert outcome is PokeOutcome.FAILURE and status is not None
    assert status is not None
    reason = failure_reason(status)
    assert f"stopped at {clipped_to}" in reason
    assert "re-run the task" in reason
    assert "max_duration" in reason  # a time-boxed run clips too (#3601)


def test_a_once_run_fails_in_its_own_words(tmp_path):
    """A --once run left windows uncovered: its reason is q's, not "the source is not complete"."""
    why = "once: ran 1 of 3 planned windows, and the 2 it left, the earliest from x, stay uncovered"
    write_status(tmp_path, state="completed", clipped_to="2026-09-12T00:00:00", error=why)
    outcome, status = poke(tmp_path, WORKER, INSTANCE, EXPECT)
    assert outcome is PokeOutcome.FAILURE
    assert status is not None
    assert failure_reason(status).endswith(f"but {why}")


@pytest.mark.parametrize("clipped_to", ["", None])
def test_a_success_that_was_not_clipped_succeeds(tmp_path, clipped_to):
    write_status(tmp_path, state="completed", clipped_to=clipped_to)
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


def test_a_file_written_before_q_recorded_the_clip_is_judged_by_its_state(tmp_path):
    path = write_status(tmp_path, state="completed")
    payload = json.loads(path.read_text())
    del payload["clipped_to"]
    path.write_text(json.dumps(payload))
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


def test_a_clipped_to_that_is_no_instant_is_malformed(tmp_path):
    write_status(tmp_path, state="completed", clipped_to="soon")
    with pytest.raises(MalformedStatusFile, match="clipped_to"):
        poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT)


def test_a_run_still_running_past_its_deadline_fails_naming_it(tmp_path):
    """q checks max_duration between windows, so a run hung inside one is `running
    for good: its process is alive here, the file keeps saying so, and only the
    deadline tells it is late (#3601). Reported, as the process gone is."""
    write_status(
        tmp_path,
        state="running",
        updated_at=written_now(),
        deadline="2020-01-01T00:00:00.000000000",
    )
    outcome, status = poke(tmp_path, WORKER, INSTANCE, EXPECT)
    assert outcome is PokeOutcome.FAILURE and status is not None
    assert status is not None
    assert "past its deadline 2020-01-01T00:00:00.000000000" in failure_reason(status)


def test_a_run_before_its_deadline_or_with_none_keeps_waiting(tmp_path):
    write_status(
        tmp_path,
        state="running",
        updated_at=written_now(),
        deadline="2999-01-01T00:00:00.000000000",
    )
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING
    write_status(tmp_path, state="running", updated_at=written_now(), deadline="")
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING


def test_a_finished_run_is_not_late_whatever_its_deadline(tmp_path):
    write_status(tmp_path, state="completed", deadline="2020-01-01T00:00:00.000000000")
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


def test_a_deadline_that_is_no_instant_is_malformed(tmp_path):
    write_status(tmp_path, state="running", deadline="soon")
    with pytest.raises(MalformedStatusFile, match="deadline"):
        poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT)


def test_a_worker_that_finished_before_the_sensor_started_is_success(tmp_path):
    """not_before is the LAUNCH time: the sensor's own start is later than a
    fast worker's final write, which would then read as pending forever."""
    write_status(tmp_path, state="completed", updated_at="2026-09-14T09:00:02.000000000")
    launched = ExpectedRun(
        source_version="v1",
        range_from=EXPECT.range_from,
        range_to=EXPECT.range_to,
        not_before=datetime(2026, 9, 14, 9, 0, 0, tzinfo=UTC),
    )
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, launched) is PokeOutcome.SUCCESS


def test_the_documented_not_before_is_the_launching_tasks_start_not_the_sensors():
    """`ti` in the sensor's template is the sensor's own task instance (#2602)."""
    readme = (Path(__file__).parents[1] / "README.md").read_text()
    example = readme.split("```python", 1)[1].split("```", 1)[0]
    assert "ti.start_date" not in example
    assert 'not_before="{{ dag_run.get_task_instance(' in example


def test_the_range_matches_however_the_dag_spells_it(tmp_path):
    """q writes nanoseconds and no offset; a DAG passes an offset or Z."""
    write_status(tmp_path, state="completed")
    spelled = ExpectedRun(
        source_version="v1",
        range_from=datetime.fromisoformat("2026-09-13T02:00:00+02:00"),
        range_to=datetime.fromisoformat("2026-09-14T00:00:00Z"),
        not_before=EXPECT.not_before,
    )
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, spelled) is PokeOutcome.SUCCESS


@pytest.mark.parametrize("state", ["starting", "running"])
def test_a_run_whose_process_is_gone_fails_rather_than_waiting_out_the_timeout(tmp_path, state):
    """The heartbeat dies with the process, and nothing else would ever
    write an outcome - so a sensor waited for Airflow's own timeout, which
    then said nothing about why."""
    write_status(tmp_path, state=state, pid=_dead_pid())
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.FAILURE


def test_another_hosts_pid_proves_nothing_so_the_sensor_keeps_waiting(tmp_path):
    write_status(tmp_path, state="running", pid=_dead_pid(), host="some-other-host")
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING


def test_a_dead_pid_in_another_pid_space_proves_nothing(tmp_path, monkeypatch):
    """A container sharing this hostname and the status directory numbers its
    pids apart: its live worker's pid, dead here, is not gone. The file names
    its writer's pid space, and the sensor reads it (#2986, #3194)."""
    from uqf_airflow_provider import liveness

    monkeypatch.setattr(liveness, "local_pid_space", lambda: "boot-a/pid:[1]")
    write_status(
        tmp_path,
        state="running",
        pid=_dead_pid(),
        updated_at=written_now(),
        pid_space="boot-b/pid:[2]",
    )
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING
    write_status(tmp_path, state="running", pid=_dead_pid(), pid_space="boot-a/pid:[1]")
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.FAILURE


@pytest.mark.parametrize("state", ["completed", "idle", "failed"])
def test_a_rehearsals_outcome_is_not_the_runs(tmp_path, state):
    """A `dry_run` that completed published nothing: the task waiting for the
    run must not succeed on it - nor fail on its error (#3194)."""
    write_status(tmp_path, state=state, error="rehearsal", mode="dry_run", updated_at=BEFORE_LAUNCH)
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.PENDING
    rehearsal = ExpectedRun(
        "v1", EXPECT.range_from, EXPECT.range_to, datetime(2026, 9, 13, tzinfo=UTC), mode="dry-run"
    )
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, rehearsal) is not PokeOutcome.PENDING


def test_a_file_that_records_no_mode_is_judged_on_the_rest(tmp_path):
    """A writer with no mode to give (not a bounded run) records "": the sensor
    matches it as before rather than waiting forever."""
    write_status(tmp_path, state="completed", mode="")
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


def test_a_finished_run_is_its_outcome_even_after_its_process_exits(tmp_path):
    """Exiting is what a finished worker does."""
    write_status(tmp_path, state="completed", pid=_dead_pid())
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


# ------------------------------------------------------ build_sensor_class


def test_building_without_airflow_raises_the_plain_import_error():
    """The documented behaviour, and the correct one: a DAG genuinely
    cannot run without Airflow, so the failure should be Python's own
    message rather than something this package invents."""
    assert "airflow" not in sys.modules, "this test is meaningless if Airflow is importable"
    with pytest.raises(ModuleNotFoundError, match="airflow"):
        build_sensor_class()


class _FakeFailException(Exception):
    """Stands in for AirflowFailException - a task failure that must not be
    retried."""


@pytest.fixture
def fake_airflow(monkeypatch):
    """The two names sensor.py imports, and nothing else.

    Deliberately minimal: a richer fake would start testing the simulation
    rather than the sensor. `BaseSensorOperator.__init__` accepting **kwargs
    is all the real base class is relied on for here.
    """
    airflow = types.ModuleType("airflow")
    exceptions = types.ModuleType("airflow.exceptions")
    setattr(exceptions, "AirflowFailException", _FakeFailException)  # noqa: B010
    sensors = types.ModuleType("airflow.sensors")
    base = types.ModuleType("airflow.sensors.base")

    class BaseSensorOperator:
        def __init__(self, **kwargs: Any) -> None:
            self.kwargs = kwargs

    setattr(base, "BaseSensorOperator", BaseSensorOperator)  # noqa: B010
    for name, mod in [
        ("airflow", airflow),
        ("airflow.exceptions", exceptions),
        ("airflow.sensors", sensors),
        ("airflow.sensors.base", base),
    ]:
        monkeypatch.setitem(sys.modules, name, mod)
    return BaseSensorOperator


def test_the_built_class_subclasses_airflows_sensor_base(fake_airflow):
    cls = build_sensor_class()
    assert issubclass(cls, fake_airflow)
    assert cls.__name__ == "QWorkerStatusSensor"


def test_the_sensor_keeps_its_own_arguments_and_passes_the_rest_to_airflow(fake_airflow, tmp_path):
    """`status_dir`, `worker` and `instance_id` are this package's; anything
    else (task_id, poke_interval, ...) belongs to Airflow and must reach the
    base class rather than being swallowed."""
    sensor = build_sensor_class()(
        status_dir=str(tmp_path),
        worker=WORKER,
        instance_id=INSTANCE,
        source_version="v1",
        range_from="2026-09-13T00:00:00Z",
        range_to="2026-09-14T00:00:00Z",
        not_before="2026-09-14T00:00:00Z",
        task_id="wait",
        timeout=30,
    )
    assert sensor.status_dir == tmp_path
    assert sensor.worker == WORKER
    assert sensor.instance_id == INSTANCE
    assert sensor.kwargs == {"task_id": "wait", "timeout": 30}


def test_a_string_status_dir_becomes_a_path(fake_airflow, tmp_path):
    """DAG authors write strings. Leaving it a str would fail later, inside
    status_file_path, with a message about `/` on a str."""
    sensor = build_sensor_class()(
        status_dir=str(tmp_path),
        worker=WORKER,
        instance_id=INSTANCE,
        source_version="v1",
        range_from="2026-09-13T00:00:00Z",
        range_to="2026-09-14T00:00:00Z",
        not_before="2026-09-14T00:00:00Z",
        task_id="wait",
    )
    assert isinstance(sensor.status_dir, Path)


def _sensor(tmp_path, **kw):
    """The range as a DAG's rendered template gives it: a string."""
    kw.setdefault("not_before", "2026-09-14T00:00:00+00:00")
    return build_sensor_class()(
        status_dir=tmp_path,
        worker=WORKER,
        instance_id=INSTANCE,
        source_version="v1",
        range_from="2026-09-13T00:00:00+00:00",
        range_to="2026-09-14T00:00:00+00:00",
        task_id="wait",
        **kw,
    )


def test_poke_is_false_while_the_worker_is_pending(fake_airflow, tmp_path):
    write_status(tmp_path, state="running", updated_at=written_now())
    assert _sensor(tmp_path).poke(context={}) is False


def test_poke_is_true_when_the_worker_finished(fake_airflow, tmp_path):
    write_status(tmp_path, state="completed")
    assert _sensor(tmp_path).poke(context={}) is True


def test_poke_fails_the_task_with_the_error_q_recorded(fake_airflow, tmp_path):
    """The point of the whole integration: the q-side error string is the
    only diagnosis an operator gets in the Airflow UI, so it must survive
    into the exception rather than being replaced by a generic message."""
    write_status(tmp_path, state="failed", error="source unreachable")
    with pytest.raises(_FakeFailException) as exc:
        _sensor(tmp_path).poke(context={})
    assert "source unreachable" in str(exc.value)
    assert WORKER in str(exc.value)


def test_the_failure_reason_is_the_file_that_was_judged_not_a_second_read(
    fake_airflow, tmp_path, monkeypatch
):
    """OPSSCR-8: the reason was read from the file again, after the outcome was
    decided - and a rewrite between the two reads (the next run starting) gave
    the task another run's state and error."""
    from uqf_airflow_provider import sensor as module

    write_status(tmp_path, state="failed", error="source unreachable")
    real = module.read_status_file

    def read_then_rewrite(path):
        status = real(path)
        write_status(tmp_path, state="running", error="the next run's", updated_at=written_now())
        return status

    monkeypatch.setattr(module, "read_status_file", read_then_rewrite)
    with pytest.raises(_FakeFailException) as exc:
        _sensor(tmp_path).poke(context={})
    assert "state=failed: source unreachable" in str(exc.value)


def test_a_failure_with_no_error_string_still_names_the_worker(fake_airflow, tmp_path):
    """q may record `failed` with a null error. An empty exception message
    would leave the operator with nothing at all."""
    write_status(tmp_path, state="failed", error=None)
    with pytest.raises(_FakeFailException) as exc:
        _sensor(tmp_path).poke(context={})
    assert "no error string was recorded" in str(exc.value)


def test_poke_raises_rather_than_waiting_forever_on_a_foreign_file(fake_airflow, tmp_path):
    write_status(tmp_path, state="running", worker="someone_else")
    with pytest.raises(MalformedStatusFile):
        _sensor(tmp_path).poke(context={})


def test_a_dead_process_fails_the_task_saying_so_and_where_its_log_is(fake_airflow, tmp_path):
    write_status(tmp_path, state="running", pid=_dead_pid())
    with pytest.raises(_FakeFailException) as exc:
        _sensor(tmp_path).poke(context={})
    assert "is gone" in str(exc.value)
    assert f"uqs logs {INSTANCE}" in str(exc.value)


def test_a_templated_not_before_is_parsed_and_an_empty_one_refused(fake_airflow, tmp_path):
    """A template that renders to "" is refused by name: read as no bound, a
    re-run of the same range succeeded on the previous run's file (#3317)."""
    write_status(tmp_path, state="completed")
    with pytest.raises(ValueError, match="not_before is required"):
        _sensor(tmp_path, not_before="").poke(context={})
    assert _sensor(tmp_path, not_before="2026-09-16T00:00:00+00:00").poke(context={}) is False
    assert _sensor(tmp_path, not_before="2026-09-15T00:00:00+00:00").poke(context={}) is True


def test_a_clipped_run_fails_the_task_saying_the_range_is_not_covered(fake_airflow, tmp_path):
    write_status(tmp_path, state="idle", clipped_to="2026-09-13T00:00:00.000000000")
    with pytest.raises(_FakeFailException) as exc:
        _sensor(tmp_path).poke(context={})
    assert "the rest of the range is not covered" in str(exc.value)


def test_a_run_that_finished_between_the_read_and_the_pid_check_succeeds(tmp_path, monkeypatch):
    """RACES-7: the poke read `running`, then the worker wrote `completed` and exited
    before its pid was checked. The outcome it wrote is the run's, not FAILURE."""
    from uqf_airflow_provider import sensor

    write_status(tmp_path, state="running")

    def finished_meanwhile(status):
        write_status(tmp_path, state="completed")
        return True

    monkeypatch.setattr(sensor, "process_gone", finished_meanwhile)
    assert poke_worker_status(tmp_path, WORKER, INSTANCE, EXPECT) is PokeOutcome.SUCCESS


@pytest.mark.parametrize("mode", ["rehersal", "", "dry run"])
def test_a_mode_q_does_not_have_is_refused_not_waited_on(mode):
    """hunt1220 airflow #4: a typo matched no file ever written, so every poke was PENDING."""
    with pytest.raises(ValueError, match=f"mode {mode!r} is not a run mode - one of"):
        ExpectedRun("v1", EXPECT.range_from, EXPECT.range_to, EXPECT.not_before, mode=mode)


@pytest.mark.parametrize(
    ("given", "read"),
    [("2026.09.11D00:00", datetime(2026, 9, 11, tzinfo=UTC)),
     ("2026.09.11", datetime(2026, 9, 11, tzinfo=UTC)),
     ("2026.09.11D06:30:01.123456789", datetime(2026, 9, 11, 6, 30, 1, 123456, tzinfo=UTC))],
)  # fmt: skip
def test_a_q_timestamp_bound_reads_as_uqs_job_backfill_reads_it(given, read):
    """hunt1220 airflow #5: the q literal `--from/--to` take was a garbled ValueError."""
    assert utc_instant(given) == read
    with pytest.raises(ValueError, match="'2026.09.11X' is not an instant - give an ISO-8601"):
        utc_instant("2026.09.11X")
