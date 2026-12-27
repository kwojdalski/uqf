"""`uqs data replay` holds the HDB root exclusively for the run (#3106 item 2)."""

from __future__ import annotations

import contextlib
import dataclasses
import os
import signal
import subprocess
from pathlib import Path

import pytest

from uqs import paths as stack_paths
from uqs.paths import UqsError
from uqs.stack import alive, hdb_migrate, hdb_settle, left_over, replay, replay_hold, runtime

HDB = Path("/data/hdb")

#: The real wait, which the `steps` fixture stands in for.
WAIT_UNTIL_GONE = replay_hold.wait_until_gone


def _plan() -> replay.ReplayPlan:
    return replay.ReplayPlan(
        log_dir=Path("/data/tplogs"),
        hdb_dir=HDB,
        schema_file=Path("/data/schema.q"),
        base_port=6050,
        tables=("quote",),
        plant=None,
        day="2026.09.24",
        day_in_hdb=False,
    )


@pytest.fixture(autouse=True)
def _nothing_staged(monkeypatch):
    """/data/hdb is no database: what a killed write left in it is test_replay_tables' case."""
    monkeypatch.setattr(hdb_settle, "settle_staging", lambda *a: None)


@pytest.fixture
def steps(monkeypatch):
    """Every lock action, torq.sh start and wait, in order."""
    seen: list[tuple] = []
    monkeypatch.setattr(replay_hold, "q_interpreter", lambda env=None: Path("q"))
    monkeypatch.setattr(replay_hold, "with_interpreter", lambda paths: {})

    def lock(paths, q, env, action, hdb=None, **kw):
        seen.append((action, hdb, kw.get("op")))
        return "lock"

    monkeypatch.setattr(hdb_migrate, "_write_lock", lock)
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(alive, "instances", lambda paths, base_port=None: {"tpreplay1": [4242]})
    monkeypatch.setattr(
        replay_hold,
        "wait_until_gone",
        lambda paths, name, port, interrupts: seen.append(("wait", name, port)),
    )
    monkeypatch.setattr(replay_hold, "confirm_finished", lambda paths, name, mark, hdb=None: None)

    def started(paths, args, **kw):
        seen.append(("start", args[1], None))
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setattr(runtime, "run_torq_sh", started)
    return seen


def test_a_replay_that_lost_rows_fails_the_command_once_the_readers_have_reloaded(
    steps, monkeypatch, tmp_path
):
    paths = dataclasses.replace(stack_paths.default_paths(), torqdata=tmp_path)
    paths.log_dir.mkdir()

    def started(paths, args, **kw):
        lost = "errors were hit when replaying the following tables: quote = 30\n"
        paths.torq_log("tpreplay1", "err").write_text(lost)
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setattr(runtime, "run_torq_sh", started)
    monkeypatch.setattr(replay, "own_readers", lambda *a: steps.append(("reload",)) or [])
    with pytest.raises(UqsError, match="quote = 30"):
        replay.start(paths, _plan())
    assert [s[0] for s in steps][-2:] == ["reload", "release"]


def test_a_day_half_replayed_stays_named_until_a_whole_replay_has_ended(
    steps, monkeypatch, tmp_path
):
    """Killed half-way, a replay of a day only the log had left a partition: nothing named the
    day again, and a backfill was let into it."""
    paths = dataclasses.replace(stack_paths.default_paths(), torqdata=tmp_path)
    paths.log_dir.mkdir()
    (paths.hdb_dir / "2026.09.23").mkdir(parents=True)
    for day in ("2026.09.24", "2026.09.25"):
        (tmp_path / "tplogs" / f"stp1_{day}").mkdir(parents=True)
        (tmp_path / "tplogs" / f"stp1_{day}" / "stp1_quote_1").write_bytes(bytes(50))
    (tmp_path / "wdbhdb" / "2026.09.25").mkdir(parents=True)
    monkeypatch.setattr(replay, "own_readers", lambda *a: [])
    monkeypatch.setattr(left_over, "_unread", lambda *a: [])
    plan = dataclasses.replace(_plan(), hdb_dir=paths.hdb_dir, named=False)

    def named():
        return [d.day for d in left_over.days(paths, {"stp1", "wdb1"})]

    def died(paths, args, **kw):
        (paths.hdb_dir / "2026.09.24").mkdir()
        raise UqsError("killed")

    whole = runtime.run_torq_sh
    monkeypatch.setattr(runtime, "run_torq_sh", died)
    with pytest.raises(UqsError, match="killed"):
        replay.start(paths, plan)
    assert named() == ["2026.09.24"]
    monkeypatch.setattr(runtime, "run_torq_sh", whole)
    replay.start(paths, dataclasses.replace(plan, day_in_hdb=True))
    assert named() == []


def test_the_root_is_held_from_before_the_start_until_the_replay_is_gone(steps):
    replay.start(stack_paths.default_paths(), _plan())
    assert steps == [
        ("acquire", HDB, "uqs data replay"),
        ("start", "tpreplay1", None),
        ("handover", HDB, None),
        ("wait", "tpreplay1", 6050),
        ("handover", HDB, None),
        ("release", HDB, None),
    ]


def test_a_root_another_writer_holds_refuses_the_replay_before_it_starts(steps, monkeypatch):
    def held(paths, q, env, action, hdb=None, **kw):
        if action == "acquire":
            raise UqsError("HDB write lock already held; stop writers first: held by pid 7")
        steps.append((action,))

    monkeypatch.setattr(hdb_migrate, "_write_lock", held)
    with pytest.raises(
        UqsError, match=r"not replaying into /data/hdb: HDB write lock already held"
    ):
        replay.start(stack_paths.default_paths(), _plan())
    assert steps == []


def test_the_hold_is_given_up_when_the_start_throws(steps, monkeypatch):
    def boom(paths, args, **kw):
        raise UqsError("launcher refused")

    monkeypatch.setattr(runtime, "run_torq_sh", boom)
    with pytest.raises(UqsError, match="launcher refused"):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "release"]


def test_a_start_that_failed_is_not_waited_for(steps, monkeypatch):
    monkeypatch.setattr(
        runtime, "run_torq_sh", lambda paths, args, **kw: subprocess.CompletedProcess(args, 3)
    )
    done = replay.start(stack_paths.default_paths(), _plan())
    assert done.returncode == 3
    assert [s[0] for s in steps] == ["acquire", "release"]


def test_a_ctrl_c_does_not_give_up_the_hold_while_the_replay_still_writes(monkeypatch, log_text):
    """#3172: an interrupt while tpreplay1 still runs keeps waiting for it, so
    the root is not released under a writer; the interrupt is raised once the
    replay has gone, and only then is the hold given up."""
    seen: list[str] = []
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(replay_hold, "q_interpreter", lambda env=None: Path("q"))
    monkeypatch.setattr(replay_hold, "with_interpreter", lambda paths: {})

    def lock(paths, q, env, action, hdb=None, **kw):
        seen.append(action)

    monkeypatch.setattr(hdb_migrate, "_write_lock", lock)
    monkeypatch.setattr(
        runtime, "run_torq_sh", lambda paths, args, **kw: subprocess.CompletedProcess(args, 0)
    )
    running = iter([[4242], [4242], [4242], []])  # the first look is the hand-over's

    def instances(paths, base_port):
        pids = next(running)
        seen.append(f"running {bool(pids)}")
        return {"tpreplay1": pids}

    def ctrl_c(_seconds):
        signal.raise_signal(signal.SIGINT)

    monkeypatch.setattr(alive, "instances", instances)
    monkeypatch.setattr(replay_hold.time, "sleep", ctrl_c)
    monkeypatch.setattr(replay_hold, "confirm_finished", lambda paths, name, mark, hdb=None: None)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert seen == [
        "acquire", "running True", "handover",
        "running True", "running True", "running False", "handover", "release",
    ]  # fmt: skip
    assert "tpreplay1 is still writing the HDB" in log_text()


def test_a_replay_already_running_refuses_rather_than_reporting_success(steps, monkeypatch):
    """STACKB-15: torq.sh's start of a running tpreplay1 echoes "already running"
    and exits 0, so the day asked for was reported replayed and never was."""
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: {"tpreplay1"})
    with pytest.raises(UqsError, match="tpreplay1 is already running under base port 6050"):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "release"]


def test_a_ctrl_c_while_processes_are_listed_keeps_the_hold(steps, monkeypatch, log_text):
    """STACKB-4: an interrupt that lands in the `ps` listing, not the sleep,
    escaped and released the root under a tpreplay1 still writing. A terminal's
    ends that `ps` too, and its failure is no word on tpreplay1."""
    looks = iter(["up", "interrupted", "up", "gone"])

    def instances(paths, base_port):
        look = next(looks)
        steps.append((look,))
        if look == "interrupted":
            signal.raise_signal(signal.SIGINT)
            raise UqsError("ps failed (-2)")
        return {"tpreplay1": [4242] if look == "up" else []}

    monkeypatch.setattr(alive, "instances", instances)
    monkeypatch.setattr(replay_hold, "wait_until_gone", WAIT_UNTIL_GONE)
    monkeypatch.setattr(replay_hold, "POLL_S", 0)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == [
        "acquire", "start", "up", "handover", "interrupted", "up", "gone", "handover", "release",
    ]  # fmt: skip
    assert "tpreplay1 is still writing the HDB" in log_text()


@pytest.fixture
def as_main():
    """The handlers a real `uqs` runs with: cli/entry.py makes SIGTERM a KeyboardInterrupt."""
    before = {s: signal.getsignal(s) for s in (signal.SIGTERM, signal.SIGHUP)}
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    yield
    after = {s: signal.getsignal(s) for s in before}
    signal.signal(signal.SIGTERM, before[signal.SIGTERM])
    assert after == {**before, signal.SIGTERM: signal.default_int_handler}, "given back"


@pytest.mark.parametrize("sig", [signal.SIGTERM, signal.SIGHUP])
def test_a_sigterm_or_a_closed_terminal_during_the_wait_keeps_the_hold(
    steps, monkeypatch, as_main, sig
):
    """Only SIGINT was held, and `uqs` raises KeyboardInterrupt for SIGTERM too: it released
    the root under a tpreplay1 still writing."""
    looks = iter([[4242], [4242], [4242], []])  # the first is the hand-over's
    monkeypatch.setattr(alive, "instances", lambda *a: {"tpreplay1": next(looks)})
    monkeypatch.setattr(replay_hold, "wait_until_gone", WAIT_UNTIL_GONE)

    def nap(_seconds):
        assert signal.getsignal(sig) is not signal.SIG_DFL, "it would kill this uqs"
        steps.append(("nap",))
        signal.raise_signal(sig)

    monkeypatch.setattr(replay_hold.time, "sleep", nap)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == [
        "acquire",
        "start",
        "handover",
        "nap",
        "nap",
        "handover",
        "release",
    ]


def test_a_nohup_sighup_stays_ignored():
    before = signal.signal(signal.SIGHUP, signal.SIG_IGN)
    try:
        with replay_hold.interrupts_held() as interrupts:
            signal.raise_signal(signal.SIGHUP)
        assert interrupts.pressed == 0
    finally:
        signal.signal(signal.SIGHUP, before)


def test_an_empty_listing_a_ctrl_c_cut_short_is_not_the_replays_end(steps, monkeypatch):
    """With a process.csv host other than localhost the listing asks `hostname`; the Ctrl-C
    that ends it drops the row, and the empty answer released the root."""
    looks = iter(["up", "cut short", "up", "gone"])

    def instances(paths, base_port):
        look = next(looks)
        steps.append((look,))
        if look == "cut short":
            signal.raise_signal(signal.SIGINT)
        return {"tpreplay1": [4242]} if look == "up" else {}

    monkeypatch.setattr(alive, "instances", instances)
    monkeypatch.setattr(replay_hold, "wait_until_gone", WAIT_UNTIL_GONE)
    monkeypatch.setattr(replay_hold, "POLL_S", 0)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == [
        "acquire", "start", "up", "handover", "cut short", "up", "gone", "handover", "release",
    ]  # fmt: skip


@pytest.mark.parametrize("where", ["launch returns", "listing", "handover"])
def test_a_ctrl_c_between_the_launch_and_the_wait_keeps_the_hold(steps, monkeypatch, where):
    """Hunt 1225: only the launch and the wait took the interrupt, so one landing while
    the hold was handed over released the root under a tpreplay1 still writing."""

    landed: list[str] = []

    def at(place, then):
        def step(*a, **kw):
            answer = then(*a, **kw)
            if place == where and not landed:  # once: a cut-short listing is asked again
                landed.append(place)
                signal.raise_signal(signal.SIGINT)
            return answer

        return step

    monkeypatch.setattr(runtime, "run_torq_sh", at("launch returns", runtime.run_torq_sh))
    monkeypatch.setattr(alive, "instances", at("listing", alive.instances))
    lock = hdb_migrate._write_lock

    def write_lock(paths, q, env, action, hdb=None, **kw):
        if action == where:
            signal.raise_signal(signal.SIGINT)
        return lock(paths, q, env, action, hdb, **kw)

    monkeypatch.setattr(hdb_migrate, "_write_lock", write_lock)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "start", "handover", "wait", "handover", "release"]
    assert signal.getsignal(signal.SIGINT) is signal.default_int_handler


def test_a_hand_over_that_fails_keeps_the_hold_until_the_replay_is_gone(steps, monkeypatch):
    lock = hdb_migrate._write_lock

    def write_lock(paths, q, env, action, hdb=None, **kw):
        lock(paths, q, env, action, hdb, **kw)
        if action == "handover":
            raise UqsError("HDB write lock handover failed")

    monkeypatch.setattr(hdb_migrate, "_write_lock", write_lock)
    with pytest.raises(UqsError, match="handover failed"):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "start", "handover", "wait", "release"]


def test_a_ctrl_c_whose_replay_never_started_gives_the_hold_up(steps, monkeypatch):
    """torq.sh died of the same Ctrl-C before it launched anything."""

    def interrupted(paths, args, **kw):
        signal.raise_signal(signal.SIGINT)
        return subprocess.CompletedProcess(args, -signal.SIGINT)

    monkeypatch.setattr(runtime, "run_torq_sh", interrupted)
    monkeypatch.setattr(alive, "instances", lambda paths, base_port=None: {})
    monkeypatch.setattr(replay_hold, "wait_until_gone", WAIT_UNTIL_GONE)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "release"]


def test_a_ctrl_c_during_the_launch_waits_for_the_replay_before_releasing(steps, monkeypatch):
    """STACKB-4: torq.sh may have launched tpreplay1 by the time the interrupt
    lands, so the hold is kept until it has gone, then the interrupt raised."""

    def interrupted(paths, args, **kw):
        steps.append(("start", args[1], None))
        signal.raise_signal(signal.SIGINT)
        return subprocess.CompletedProcess(args, -signal.SIGINT)

    monkeypatch.setattr(runtime, "run_torq_sh", interrupted)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "start", "handover", "wait", "handover", "release"]


def _replay_logs(tmp_path):
    """A data directory whose tpreplay1 out_ log alias the test repoints, as TorQ does."""
    paths = dataclasses.replace(stack_paths.default_paths(), torqdata=tmp_path / "data")
    paths.log_dir.mkdir(parents=True)
    return paths, paths.torq_log("tpreplay1", "out")


def _log_run(alias: Path, name: str, text: str) -> None:
    dated = alias.with_name(name)
    dated.write_text(text)
    alias.unlink(missing_ok=True)
    alias.symlink_to(dated.name)


def test_a_replay_that_died_while_loading_is_refused_not_reported_done(monkeypatch, tmp_path):
    """STACKB3-9 (#3346): success was torq.sh's fork status, so a tpreplay1 that
    died at startup reported `ok: true`. Its log must say the replay completed."""
    paths, alias = _replay_logs(tmp_path)
    _log_run(alias, "out_tpreplay1_1.log", "INFO replay complete\n")  # an earlier run's
    monkeypatch.setattr(
        replay_hold, "held", lambda paths, hdb: contextlib.nullcontext([os.getpid()])
    )
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(alive, "instances", lambda paths, base_port=None: {})

    def died(paths, args, **kw):
        _log_run(alias, "out_tpreplay1_2.log", "INFO loading schema file\nERROR schema: type\n")
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setattr(runtime, "run_torq_sh", died)
    with pytest.raises(
        UqsError,
        match=r"tpreplay1 exited without finishing.*ERROR schema: type.*`uqs data check --apply "
        r"--hdb /data/hdb`, and run the replay again",
    ):
        replay.start(paths, _plan())

    def finished(paths, args, **kw):
        _log_run(alias, "out_tpreplay1_3.log", "INFO replaying\nINFO replay complete\n")
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setattr(runtime, "run_torq_sh", finished)
    assert replay.start(paths, _plan()).returncode == 0


def test_the_stacks_hdb_readers_are_reloaded_under_the_hold_after_the_replay(steps, monkeypatch):
    """#3508: tpreplay1 rewrites partitions under a running hdb1, which kept its old
    map (`count i` 159, `select` 203 for one day). They are reloaded before the
    hold is released, once the replay has gone."""
    monkeypatch.setattr(replay, "running_hdb_dir", lambda base_port: HDB)
    monkeypatch.setattr(
        replay.hdb_alter,
        "reload_own_readers",
        lambda paths, base_port: (
            steps.append(("reload", base_port, None))
            or [replay.hdb_alter.reader_row("hdb1", "reloaded", "reloaded")]
        ),
    )
    replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == [
        "acquire",
        "start",
        "handover",
        "wait",
        "handover",
        "reload",
        "release",
    ]
    assert ("reload", 6050, None) in steps


def test_a_reader_serving_another_directory_is_left_alone(steps, monkeypatch):
    monkeypatch.setattr(replay, "running_hdb_dir", lambda base_port: Path("/elsewhere/hdb"))
    monkeypatch.setattr(replay.hdb_alter, "reload_own_readers", _no_reload)
    replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "start", "handover", "wait", "handover", "release"]


def _no_reload(*a, **k):
    raise AssertionError("a reader of another database was reloaded")


def test_a_reader_that_would_not_reload_is_reported(steps, monkeypatch, log_text):
    monkeypatch.setattr(replay, "running_hdb_dir", lambda base_port: HDB)
    monkeypatch.setattr(
        replay.hdb_alter,
        "reload_own_readers",
        lambda paths, base_port: [replay.hdb_alter.reader_row("hdb1", "failed", "'os")],
    )
    assert replay.start(stack_paths.default_paths(), _plan()).returncode == 0
    assert "hdb1 was not reloaded ('os)" in log_text()
    assert "`uqs restart hdb1`" in log_text()


def test_the_hold_is_handed_to_the_replay_that_writes_and_released_as_its(steps, monkeypatch):
    """#3106: tpreplay1 outlives a killed uqs, so the hold is recorded as its pid once it runs -
    a hold left in the dead uqs's name would be broken under a replay still writing."""
    calls: list[tuple] = []

    def lock(paths, q, env, action, hdb=None, **kw):
        calls.append((action, kw.get("holder"), kw.get("new_holder")))
        return "lock"

    monkeypatch.setattr(hdb_migrate, "_write_lock", lock)
    replay.start(stack_paths.default_paths(), _plan())
    me = os.getpid()
    assert calls == [
        ("acquire", None, None),
        ("handover", me, 4242),
        ("handover", 4242, me),
        ("release", me, None),
    ]


def test_a_replay_that_has_already_gone_has_nothing_to_hand_the_hold_to(steps, monkeypatch):
    calls: list[tuple] = []
    monkeypatch.setattr(alive, "instances", lambda paths, base_port=None: {})
    monkeypatch.setattr(
        hdb_migrate, "_write_lock", lambda p, q, e, action, hdb=None, **kw: calls.append(action)
    )
    replay.start(stack_paths.default_paths(), _plan())
    assert calls == ["acquire", "release"]


def test_a_ctrl_c_ends_a_launch_that_waits_for_the_stack(steps, monkeypatch):
    """run_torq_sh waits as long as it takes for another command on the stack: the
    interrupt must end that wait, not be kept until the replay it cancels has run."""

    def waiting(paths, args, **kw):
        signal.raise_signal(signal.SIGINT)
        raise AssertionError("the launch went on after the Ctrl-C")

    monkeypatch.setattr(runtime, "run_torq_sh", waiting)
    monkeypatch.setattr(alive, "instances", lambda paths, base_port=None: {})
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "wait", "release"]


@pytest.fixture(params=["kdbx", "peachq"])
def real_q(request, monkeypatch):
    """The real lock.q, run under each q this repo supports."""
    binary = Path(request.getfixturevalue(request.param))
    monkeypatch.setenv("QCMD", str(binary))
    if request.param == "kdbx":
        monkeypatch.setenv("QHOME", str(Path.home() / ".kx"))
    return binary


def test_the_hold_is_back_with_uqs_while_the_finish_check_and_the_reload_run(
    real_q, tmp_path, monkeypatch
):
    """A hold recorded to tpreplay1's pid dies with it: from its exit until the release any writer
    breaks it as stale and writes while the readers reload (the real lock.q, a real process)."""
    paths = stack_paths.default_paths()
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    proc = subprocess.Popen(["sleep", "1.5"], start_new_session=True)  # stands in for tpreplay1
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(
        alive,
        "instances",
        lambda paths, base_port=None: {"tpreplay1": [proc.pid]} if proc.poll() is None else {},
    )
    monkeypatch.setattr(replay_hold, "confirm_finished", lambda *a, **k: None)
    env = replay_hold.with_interpreter(paths)
    q = replay_hold.q_interpreter(env)
    assert q is not None
    outcome: list[str] = []

    def reload() -> list[dict]:
        # another writer, at the moment the readers reload: it must find the root held
        try:
            hdb_migrate._write_lock(paths, q, env, "acquire", hdb, wait_s=0, op="a writer")
        except UqsError as exc:
            outcome.append(str(exc))
        else:
            outcome.append("WROTE while the readers reload")
            hdb_migrate._write_lock(paths, q, env, "release", hdb)
        return []

    try:
        replay_hold.run(
            paths,
            hdb,
            "tpreplay1",
            19000,
            lambda: subprocess.CompletedProcess([], 0, "", ""),
            reload,
        )
    finally:
        proc.kill()
        proc.wait()
    assert len(outcome) == 1 and "held" in outcome[0].lower(), outcome
