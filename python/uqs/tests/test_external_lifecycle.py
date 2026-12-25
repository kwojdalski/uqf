"""The lifecycle every external publisher shares (#715): uqs.external.lifecycle."""

from __future__ import annotations

import os
import subprocess
import sys
import threading
import time
from collections.abc import Iterator

import pytest
from stop_children import IGNORES, SLOW

from uqs.external import lifecycle
from uqs.external.lifecycle import DetachedProcess, process_identity
from uqs.paths import UqsError
from uqs.process_stop import pid_running

SLEEP = [sys.executable, "-c", "import time; time.sleep(30)"]


@pytest.fixture
def proc(tmp_path) -> Iterator[DetachedProcess]:
    p = DetachedProcess("the test feed", tmp_path / "feed.pid", tmp_path / "logs" / "feed.log")
    yield p
    p.stop()


def test_start_records_a_live_pid_and_stop_ends_it(proc):
    pid = proc.start(SLEEP, cwd=proc.pid_path.parent)
    assert proc.pid() == pid and proc.running()
    assert proc.log_path.is_file(), "output goes to the log"
    assert proc.stop() == pid
    assert not proc.running() and not proc.pid_path.exists()


def test_a_second_start_while_alive_is_refused(proc):
    proc.start(SLEEP, cwd=proc.pid_path.parent)
    with pytest.raises(UqsError, match="the test feed is already running - stop it first"):
        proc.start(SLEEP, cwd=proc.pid_path.parent)


def test_status_has_running_pid_the_feeds_own_fields_then_log(proc):
    pid = proc.start(SLEEP, cwd=proc.pid_path.parent)
    status = proc.status(publishes="raw_table")
    assert list(status) == ["running", "pid", "publishes", "log"]
    assert status["running"] == "True" and status["pid"] == str(pid)


def test_with_no_pid_file_stop_says_nothing_ran_or_raises(proc):
    assert proc.stop() is None, "Databento and Kafka: nothing to stop"
    with pytest.raises(UqsError, match="the test feed is not running \\(no pid file\\)"):
        proc.stop(missing_ok=False)  # the cryptorust recorders


def test_a_stale_pid_file_reads_as_not_running_and_is_cleared(proc):
    dead = subprocess.Popen([sys.executable, "-c", "pass"])  # noqa: S603
    dead.wait()
    proc.pid_path.write_text(str(dead.pid))
    assert not proc.running()
    assert proc.status()["running"] == "False"
    assert proc.stop() is None
    assert not proc.pid_path.exists()


def test_an_unreadable_pid_file_is_no_pid(proc):
    proc.pid_path.write_text("not a pid")
    assert proc.pid() is None and not proc.running()


@pytest.mark.parametrize("recorded", ["0", "-1"])
def test_a_process_group_pid_file_is_no_pid_and_is_never_signalled(proc, recorded, monkeypatch):
    """#2983: a stop of a pid file holding 0 SIGTERMed uqs's own process group."""

    def refuse(*_a, **_k):
        raise AssertionError("signalled")

    monkeypatch.setattr(lifecycle, "stop_pids", refuse)
    proc.pid_path.write_text(recorded)
    assert proc.pid() is None
    with pytest.raises(UqsError, match="not running"):
        proc.stop(missing_ok=False)


@pytest.fixture
def stranger() -> Iterator[subprocess.Popen]:
    """An unrelated live process - what holds a feed's old pid once the OS reuses it."""
    p = subprocess.Popen(SLEEP)  # noqa: S603
    yield p
    p.kill()
    p.wait()


def test_start_records_the_process_identity_beside_the_pid(proc):
    pid = proc.start(SLEEP, cwd=proc.pid_path.parent)
    recorded_pid, identity = proc.pid_path.read_text().split("\n", 1)
    assert int(recorded_pid) == pid
    assert identity.strip() == process_identity(pid), "start time and argv, from ps"
    assert "time.sleep(30)" in identity


def test_a_reused_pid_is_stale_and_never_signalled(proc, stranger):
    """#1043: the feed died without clearing its pid file and the OS gave the
    pid to an unrelated process. That process is not the feed: start must not
    be refused for it and stop must never SIGTERM it."""
    proc.pid_path.write_text(f"{stranger.pid}\nThu Jan  1 00:00:00 2026 /bin/the-old-feed\n")
    assert not proc.running()
    assert proc.status()["running"] == "False"
    assert proc.stop() is None
    with pytest.raises(UqsError, match=r"stale pid file: pid \d+ is now another process"):
        proc.pid_path.write_text(f"{stranger.pid}\nThu Jan  1 00:00:00 2026 /bin/the-old-feed\n")
        proc.stop(missing_ok=False)
    assert not proc.pid_path.exists(), "the stale file is cleared"
    assert stranger.poll() is None, "the unrelated process was not signalled"


def test_a_pid_file_with_no_identity_is_unverifiable_and_never_signalled(proc, stranger):
    """A bare pid cannot prove it is still ours, so it is not trusted."""
    proc.pid_path.write_text(str(stranger.pid))
    assert not proc.running()
    assert proc.stop() is None
    assert stranger.poll() is None


def _ps_identity_under(pid: int, **env: str) -> str:
    """What the pre-#1055 code recorded: ps's output in whatever locale and
    timezone the caller happened to have."""
    out = subprocess.run(  # noqa: S603
        ["ps", "-o", "lstart=", "-o", "args=", "-p", str(pid)],  # noqa: S607
        capture_output=True,
        text=True,
        check=True,
        env={**os.environ, **env},
    ).stdout
    return " ".join(out.split())


def test_the_identity_does_not_depend_on_the_callers_locale_or_timezone(proc, monkeypatch):
    """#1055: a feed started from an en_GB terminal in Tokyo and stopped from
    cron (LANG unset, another TZ) is the same process - running says so and
    stop signals it."""
    monkeypatch.setenv("LC_ALL", "en_GB.UTF-8")
    monkeypatch.setenv("TZ", "Asia/Tokyo")
    pid = proc.start(SLEEP, cwd=proc.pid_path.parent)
    started_under = process_identity(pid)
    monkeypatch.setenv("LC_ALL", "C")
    monkeypatch.setenv("TZ", "America/New_York")
    assert process_identity(pid) == started_under
    assert proc.running()
    assert proc.stop() == pid
    assert not proc.pid_path.exists()


def test_an_old_format_identity_from_the_same_environment_still_matches(proc, stranger):
    """A pid file written before #1055, read back in the environment that wrote
    it, is still recognised as ours."""
    proc.pid_path.write_text(f"{stranger.pid}\n{_ps_identity_under(stranger.pid)}\n")
    assert proc.running()


def test_a_formatting_only_mismatch_keeps_the_pid_file_and_never_signals(proc, stranger):
    """#1055: an old pid file written under another timezone names the same
    command line, so the live process may well be the feed. It is not
    signalled (it cannot be proved ours) but its pid file is not thrown away
    either, and a second start is refused."""
    legacy = _ps_identity_under(stranger.pid, LC_ALL="C", TZ="Pacific/Kiritimati")
    proc.pid_path.write_text(f"{stranger.pid}\n{legacy}\n")
    for missing_ok in (False, True):  # never "nothing was running" (#3176)
        with pytest.raises(UqsError, match=rf"cannot confirm pid {stranger.pid} is the one"):
            proc.stop(missing_ok=missing_ok)
    assert proc.pid_path.exists(), "the pid file of a possibly-live feed is kept"
    with pytest.raises(UqsError, match="cannot confirm pid"):
        proc.start(SLEEP, cwd=proc.pid_path.parent)
    assert stranger.poll() is None, "never signalled"
    proc.pid_path.unlink()


def _fake_proc_stat(root, pid: int, comm: str, start_ticks: int) -> None:
    """A /proc/<pid>/stat with `comm` in field 2 and `start_ticks` in field 22."""
    (root / str(pid)).mkdir(parents=True)
    rest = ["S"] + ["0"] * 18 + [str(start_ticks), "0", "0"]
    (root / str(pid) / "stat").write_text(f"{pid} ({comm}) {' '.join(rest)}\n")


def test_a_start_time_ps_recomputes_on_each_call_does_not_disown_the_feed(
    proc, stranger, monkeypatch, tmp_path
):
    """#1167: Linux's `ps -o lstart` is boot time - itself derived from the
    wall clock at the moment ps runs - plus the process's ticks since boot, so
    the same process can read a second later on the next call. Recorded with
    one second and checked with the next, stop refused the feed it had just
    started as "another process". The identity uses the kernel's ticks, which
    never move; ps here answers 09:40:27 once and 09:40:28 ever after."""
    args = " ".join(" ".join(SLEEP).split())
    lstart_calls = iter(range(1_000_000))

    def ps(pid, *fields, fixed=True):
        if "lstart" in fields:
            return f"Mon Oct 12 09:40:{27 if next(lstart_calls) == 0 else 28} 2026 {args}"
        return args

    fake_proc = tmp_path / "proc"
    _fake_proc_stat(fake_proc, stranger.pid, "python", 4242)
    monkeypatch.setattr(lifecycle, "_ps", ps)
    monkeypatch.setattr(lifecycle, "_PROC", fake_proc, raising=False)
    proc.pid_path.write_text(f"{stranger.pid}\n{process_identity(stranger.pid)}\n")

    assert proc.running() and proc.running(), "still ours on every later look"
    assert proc.stop(missing_ok=False) == stranger.pid
    # stop() waits for the exit and reaps it (#2629), so its Popen sees no status.
    with pytest.raises(ProcessLookupError):
        os.kill(stranger.pid, 0)


def test_a_feed_whose_argv_was_read_mid_exec_is_still_recognised_as_itself(proc, monkeypatch):
    """#1398: Popen returns once exec has closed the child's close-on-exec
    fds, but Linux sets the new image's argv (/proc/<pid>/cmdline) only later
    in that same exec. Read in between, ps prints the bare command name,
    "[python3]", and every later read the real argv - so the feed start had
    just spawned read as "now another process": running said False and stop
    refused it. The kernel's start ticks are fixed at fork; they decide."""
    args = " ".join(" ".join(SLEEP).split())
    reads = iter(range(1_000_000))

    def ps(pid, *fields, fixed=True):
        argv = "[python3]" if next(reads) == 0 else args
        return f"Mon Oct 12 09:40:27 2026 {argv}" if "lstart" in fields else argv

    monkeypatch.setattr(lifecycle, "_ps", ps)
    monkeypatch.setattr(lifecycle, "_boot_ticks", lambda pid: "boot+4242")
    pid = proc.start(SLEEP, cwd=proc.pid_path.parent)
    assert proc.pid_path.read_text().split("\n")[1] == "boot+4242 [python3]", "recorded mid-exec"

    assert proc.running() and proc.running(), "its own feed, on every later look"
    assert proc.status()["running"] == "True"
    assert proc.stop(missing_ok=False) == pid, "stopped, not refused as a stranger"
    assert not proc.pid_path.exists()


def test_on_linux_a_reused_pid_with_other_start_ticks_is_never_ours(proc, stranger, monkeypatch):
    """The ticks alone decide on Linux, so they must still tell a pid's new
    holder from the feed that had it (#1043)."""
    monkeypatch.setattr(lifecycle, "_boot_ticks", lambda pid: "boot+5000")
    proc.pid_path.write_text(f"{stranger.pid}\nboot+4242 /bin/the-old-feed\n")
    assert not proc.running()
    stale = rf"stale pid file: pid {stranger.pid} is now another process"
    with pytest.raises(UqsError, match=stale):
        proc.stop(missing_ok=False)
    assert stranger.poll() is None, "never signalled"


def test_the_start_time_is_field_22_even_when_the_command_name_holds_a_paren(monkeypatch, tmp_path):
    """A command name is the process's to choose: "(a) b)" must not shift the
    fields after it."""
    _fake_proc_stat(tmp_path, 7, "a) b", 99)
    monkeypatch.setattr(lifecycle, "_PROC", tmp_path)
    assert lifecycle._boot_ticks(7) == "boot+99"
    assert lifecycle._boot_ticks(8) is None, "no such process"


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="/proc is Linux's")
def test_on_linux_the_identity_is_the_kernels_and_never_moves(proc):
    pid = proc.start(SLEEP, cwd=proc.pid_path.parent)
    identity = process_identity(pid)
    assert identity is not None and identity.startswith("boot+")
    assert all(process_identity(pid) == identity for _ in range(50))


def test_a_launcher_that_execs_its_real_program_is_still_ours(proc):
    """#1492: Kafka's kafka-server-start.sh is a shell script that `exec`s the
    JVM, so the pid start() recorded keeps running under another argv. On
    macOS the identity compared that argv as well as the start time, so the
    broker read as "not running" a moment after it started: `broker start`
    gave up on a broker that was coming up, then left it running, refused as
    "now another process". exec keeps the pid and the start time - it is the
    same process, and still ours."""
    launcher = ["/bin/sh", "-c", f"sleep 0.3; exec {' '.join(SLEEP[:2])} '{SLEEP[2]}'"]
    pid = proc.start(launcher, cwd=proc.pid_path.parent)
    recorded = proc.pid_path.read_text().split("\n")[1]
    deadline = time.monotonic() + 10
    while (lifecycle._ps(pid, "args") or "/bin/sh").startswith(("/bin/sh", "(sh)")):
        assert time.monotonic() < deadline, "the launcher never exec'd"
        time.sleep(0.05)
    # macOS's ps shows a process whose argv it cannot read yet as its command
    # name in parentheses: under load (pytest-xdist) start() can read the
    # launcher as "(sh)" rather than "/bin/sh -c ...". Both are the launcher.
    assert recorded.startswith("boot+") or "/bin/sh" in recorded or recorded.endswith("(sh)"), (
        "recorded before the exec"
    )
    assert proc.running(), "the exec'd launcher is the process start() spawned"
    assert proc.stop(missing_ok=False) == pid


def test_on_linux_with_no_ps_the_ticks_alone_are_recorded_and_stop_works(proc, monkeypatch):
    """#2515: with no `ps` (a slim container) the identity was None, the pid
    file recorded none, and stop() called the feed "another process", deleted
    the pid file and never signalled it. The ticks alone are the identity."""
    monkeypatch.setattr(lifecycle, "_ps", lambda pid, *fields, fixed=True: None)
    monkeypatch.setattr(lifecycle, "_boot_ticks", lambda pid: "boot+4242")
    pid = proc.start(SLEEP, cwd=proc.pid_path.parent)
    assert proc.pid_path.read_text() == f"{pid}\nboot+4242\n"
    assert proc.running()
    assert proc.stop(missing_ok=False) == pid
    try:
        _, status = os.waitpid(pid, 0)
    except ChildProcessError:  # already reaped: it exited
        return
    assert os.WIFSIGNALED(status), "signalled, not orphaned"


def test_a_start_that_cannot_identify_its_process_stops_it_and_refuses(proc, monkeypatch):
    """#2515, elsewhere: no /proc and no answer from ps leaves nothing to
    identify the process by, so it is stopped and the start refused rather
    than recorded where stop() can never reach it."""
    monkeypatch.setattr(lifecycle, "_ps", lambda pid, *fields, fixed=True: None)
    monkeypatch.setattr(lifecycle, "_boot_ticks", lambda pid: None)
    with pytest.raises(UqsError, match=r"started pid (\d+) but could not read") as refused:
        proc.start(SLEEP, cwd=proc.pid_path.parent)
    assert not proc.pid_path.exists()
    pid = int(str(refused.value).split("started pid ")[1].split()[0])
    with pytest.raises(ProcessLookupError):
        os.kill(pid, 0)


def test_a_child_that_exited_is_not_running_though_nothing_reaped_it(proc, monkeypatch):
    """#2630: uqs-mcp starts a connector as its own child and keeps no Popen,
    so a crashed connector stays a zombie, which answers kill(pid, 0) - status
    said running and a start was refused as "already running". Linux's start
    ticks, which a zombie keeps, are what made it look like the feed."""
    monkeypatch.setattr(lifecycle, "_boot_ticks", lambda pid: "boot+4242")
    proc.start([sys.executable, "-c", "import sys; sys.exit(1)"], cwd=proc.pid_path.parent)
    deadline = time.monotonic() + 10
    while proc.running():
        assert time.monotonic() < deadline, "an exited child still reads as running"
        time.sleep(0.05)
    assert proc.status()["running"] == "False"
    proc.start(SLEEP, cwd=proc.pid_path.parent)  # not refused


def test_a_zombie_someone_else_has_not_reaped_reads_as_dead(proc, stranger, monkeypatch, tmp_path):
    """Not this process's child, so nothing to reap: /proc's state says it is gone."""
    _fake_proc_stat(tmp_path, stranger.pid, "python", 4242)
    stat = tmp_path / str(stranger.pid) / "stat"
    stat.write_text(stat.read_text().replace(") S ", ") Z ", 1))
    monkeypatch.setattr(lifecycle, "_PROC", tmp_path)
    assert not proc._alive(stranger.pid)


def test_a_zombie_with_no_proc_to_read_is_asked_of_ps(proc, stranger, monkeypatch, tmp_path):
    """UQSMISC3-5 (#3346): macOS has no /proc, so a zombie nobody reaped read as
    running; `ps` says its state, as liveness.pid_alive asks it."""
    monkeypatch.setattr(lifecycle, "_PROC", tmp_path)  # no /proc entry at all
    monkeypatch.setattr(lifecycle, "process_state", lambda pid: "Z")
    assert not proc._alive(stranger.pid)
    monkeypatch.setattr(lifecycle, "process_state", lambda pid: "S")
    assert proc._alive(stranger.pid)


def test_the_example_wait_reads_an_unreaped_zombie_as_gone(stranger, monkeypatch):
    """UQSMISC3-5 (#3346): `gone` only signalled, and a zombie answers signal 0."""
    from uqs.external.kafka_example import lifecycle_wait

    monkeypatch.setattr(lifecycle_wait, "process_state", lambda pid: "Z+")
    assert lifecycle_wait.gone(stranger.pid)
    monkeypatch.setattr(lifecycle_wait, "process_state", lambda pid: "S")
    assert not lifecycle_wait.gone(stranger.pid)


def test_a_pid_file_naming_a_process_group_is_never_alive(proc):
    proc.pid_path.write_text("0\n\n")
    assert not proc.running() and not proc._alive(0) and not proc._alive(-1)


def _start_ready(proc: DetachedProcess, script: str) -> int:
    """Start `script` (stop_children's) detached and wait for its "ready" in the log."""
    pid = proc.start([sys.executable, "-c", script], cwd=proc.pid_path.parent)
    deadline = time.monotonic() + 10
    while "ready" not in proc.log_path.read_text():
        assert time.monotonic() < deadline, "the child never said it was ready"
        time.sleep(0.02)
    return pid


def test_a_connector_that_survives_sigterm_is_kept_and_a_duplicate_refused(proc, monkeypatch):
    """#2688: stop unlinked the pid file before the wait, warned after it, and
    returned - so `running` said False and a second start ran beside it."""
    monkeypatch.setattr(lifecycle, "STOP_GRACE_SECONDS", 0.5)
    pid = _start_ready(proc, IGNORES)
    with pytest.raises(UqsError, match=rf"pid {pid} is still running 0.5s after SIGTERM - --kill"):
        proc.stop()
    assert proc.pid() == pid and proc.running(), "not forgotten"
    with pytest.raises(UqsError, match="already running - stop it first"):
        proc.start(SLEEP, cwd=proc.pid_path.parent)
    assert proc.stop(kill=True) == pid
    assert not proc.running() and not proc.pid_path.exists(), "forgotten once it is gone"


def test_a_connector_slow_to_exit_is_waited_for_and_then_forgotten(proc):
    pid = _start_ready(proc, SLOW)
    assert proc.stop() == pid
    assert not proc.pid_path.exists()


def test_two_starts_at_once_spawn_one_process(proc, stranger, monkeypatch):
    """#3176: both passed the running check before either recorded its pid, so
    two consumers ran and the pid file tracked only one. The lock beside the pid
    file serializes them: the second sees the first and is refused."""
    spawned: list[int] = []

    class SlowPopen:  # fork and exec take time; the race is in that window
        def __init__(self, cmd, **kw):
            time.sleep(0.2)
            self.pid = stranger.pid  # a live pid that is safe to signal
            spawned.append(self.pid)

        def poll(self):
            return None

    monkeypatch.setattr(lifecycle.subprocess, "Popen", SlowPopen)
    monkeypatch.setattr(lifecycle, "process_identity", lambda pid: "boot+1 fake")
    monkeypatch.setattr(lifecycle, "_boot_ticks", lambda pid: "boot+1")
    # ps would run through the faked Popen: the stranger is alive, not a zombie
    monkeypatch.setattr(lifecycle, "process_state", lambda pid: "S")
    errors: list[str] = []

    def go():
        try:
            proc.start(["feed"], cwd=proc.pid_path.parent)
        except UqsError as exc:
            errors.append(str(exc))

    threads = [threading.Thread(target=go) for _ in range(2)]
    try:
        [t.start() for t in threads]
        [t.join() for t in threads]
    finally:
        proc.pid_path.unlink(missing_ok=True)  # Popen is still faked at teardown
    assert len(spawned) == 1 and errors == ["the test feed is already running - stop it first"]


def test_an_interrupt_before_the_pid_is_recorded_stops_the_process(proc, monkeypatch):
    """#3253: a Ctrl-C between Popen and the pid file's write left a detached process
    nothing tracked, and the next start ran a second one beside it."""
    spawned: list[subprocess.Popen] = []
    real = subprocess.Popen

    def tracking_popen(*a, **kw):
        spawned.append(real(*a, **kw))
        return spawned[-1]

    def interrupted(pid):
        raise KeyboardInterrupt

    monkeypatch.setattr(lifecycle.subprocess, "Popen", tracking_popen)
    monkeypatch.setattr(lifecycle, "process_identity", interrupted)
    with pytest.raises(KeyboardInterrupt):
        proc.start(SLEEP, cwd=proc.pid_path.parent)
    assert not proc.pid_path.exists()
    assert spawned and spawned[0].poll() is not None, "stopped, not left running"


def test_an_interrupt_over_a_stale_pid_file_still_stops_the_process(proc, monkeypatch):
    """RACES3-2 (#3346): after a crash a pid file names a dead pid, so its being
    there said nothing about this start - and the new child was left running."""
    dead = subprocess.Popen([sys.executable, "-c", "pass"])  # noqa: S603
    dead.wait()
    proc.pid_path.write_text(f"{dead.pid}\n\n")
    spawned: list[subprocess.Popen] = []
    real = subprocess.Popen

    def tracking_popen(*a, **kw):
        spawned.append(real(*a, **kw))
        return spawned[-1]

    def interrupted(pid):
        raise KeyboardInterrupt

    monkeypatch.setattr(lifecycle.subprocess, "Popen", tracking_popen)
    monkeypatch.setattr(lifecycle, "process_identity", interrupted)
    with pytest.raises(KeyboardInterrupt):
        proc.start(SLEEP, cwd=proc.pid_path.parent)
    assert spawned and spawned[0].poll() is not None, "stopped, not left running"


def test_stop_waits_for_a_start_in_progress(proc):
    """#3253: stop took no lock, so one that read a pid file a start then replaced
    deleted the new process's record. It now holds the start's lock."""
    from uqs import state

    held, release = threading.Event(), threading.Event()

    def starting():
        lock = proc.pid_path.with_name(f".{proc.pid_path.name}.lock")
        with state.locked(lock, None, lock=lock, busy="busy"):
            held.set()
            release.wait(5)

    t = threading.Thread(target=starting)
    t.start()
    held.wait(5)
    timer = threading.Timer(0.4, release.set)
    timer.start()
    began = time.monotonic()
    proc.stop()
    waited = time.monotonic() - began
    t.join()
    assert waited >= 0.3, f"stop returned after {waited:.2f}s, while a start held the lock"


#: What `uv run python streamer.py` is: a parent that passes SIGTERM on and waits for a
#: child that ignores it.
LAUNCHER = f"""
import signal, subprocess, sys
child = subprocess.Popen([sys.executable, "-c", {IGNORES!r}])
signal.signal(signal.SIGTERM, lambda *_: child.send_signal(signal.SIGTERM))
print("child", child.pid, flush=True)
child.wait()
"""


def test_a_kill_reaches_the_publisher_under_a_launcher(proc, monkeypatch):
    """Hunt 1225: `connector stop --kill` SIGKILLed `uv run` alone, reported the feed stopped
    and left its python publishing; the next start ran a second one beside it."""
    monkeypatch.setattr(lifecycle, "STOP_GRACE_SECONDS", 0.5)
    pid = _start_ready(proc, LAUNCHER)
    said = proc.log_path.read_text().split()
    child = int(said[said.index("child") + 1])
    assert proc.stop(kill=True) == pid
    deadline = time.monotonic() + 10
    while pid_running(child):
        assert time.monotonic() < deadline, "the publisher outlived its launcher"
        time.sleep(0.02)
