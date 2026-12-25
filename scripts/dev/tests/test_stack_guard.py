"""scripts/dev/stack_guard.py: a run that leaves a TorQ process behind fails (#3044).

The processes are stand-ins - a sleeping Python whose argv carries a scratch
tree's lib/torq/torq.q, as a TorQ process's carries the checkout's - so no q
is started. The end-to-end case runs the guard as the root conftest does, in a
pytest of its own over that scratch tree.
"""

from __future__ import annotations

import importlib.util
import os
import re
import subprocess
import sys
import time
from pathlib import Path

import pytest

GUARD = Path(__file__).resolve().parents[1] / "stack_guard.py"
_SPEC = importlib.util.spec_from_file_location("stack_guard", GUARD)
assert _SPEC and _SPEC.loader
guard = importlib.util.module_from_spec(_SPEC)
sys.modules.setdefault("stack_guard", guard)
_SPEC.loader.exec_module(guard)

SLEEPER = "import time; time.sleep(120)"


def _fake_torq(root: Path, token: str | None = None) -> subprocess.Popen:
    """A process whose command line names `root`'s torq.q, as TorQ's do. With a
    token it carries the run's marker, as a process a test started does."""
    script = root / "lib" / "torq" / "torq.q"
    env = {k: v for k, v in os.environ.items() if k != guard.MARKER}
    if token:
        env[guard.MARKER] = token
    return subprocess.Popen(
        [sys.executable, "-c", SLEEPER, str(script), "-stackid", "6999", "-procname", "rdb1"],
        start_new_session=True, env=env,
    )  # fmt: skip


@pytest.fixture
def spawned():
    """Every stand-in a test starts, stopped whatever the test's outcome."""
    procs: list[subprocess.Popen] = []
    yield lambda root, token=None: procs.append(_fake_torq(root, token)) or procs[-1]
    for proc in procs:
        proc.kill()
        proc.wait(timeout=10)


def _listed(root: Path, pid: int, timeout: float = 10.0) -> bool:
    """Whether `running` lists `pid` - polled, as ps may lag a fresh exec."""
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        if pid in guard.running(root):
            return True
        time.sleep(0.05)
    return False


def test_running_finds_this_checkouts_torq_and_no_other(tmp_path, spawned):
    here, other, longer = tmp_path / "uqf", tmp_path / "uqf2", tmp_path / "uqf" / "wt" / "x"
    mine = spawned(here)
    theirs = spawned(other)
    nested = spawned(longer)  # a worktree inside the checkout runs its own torq.q
    assert _listed(here, mine.pid)
    assert _listed(other, theirs.pid) and _listed(longer, nested.pid)
    assert set(guard.running(here)) == {mine.pid}


def test_running_finds_a_checkout_whose_path_holds_a_space(tmp_path, spawned):
    """hunt1220 devtools #4: the path was matched as one space-free word of ps's line."""
    here = tmp_path / "sp ace" / "uqf"
    mine = spawned(here)
    spawned(tmp_path / "sp")  # a path that is only the start of this one's is not it
    assert _listed(here, mine.pid)
    assert set(guard.running(here)) == {mine.pid}


def test_leftovers_leave_out_what_ran_before_the_run(tmp_path, spawned):
    before_run = spawned(tmp_path)
    assert _listed(tmp_path, before_run.pid)
    before = guard.running(tmp_path)
    during = spawned(tmp_path, "run1")
    assert _listed(tmp_path, during.pid)
    assert set(guard.leftovers(tmp_path, before, "run1")) == {during.pid}


def test_leftovers_leave_out_a_stack_another_session_starts_mid_run(tmp_path, spawned):
    before = guard.running(tmp_path)
    theirs = spawned(tmp_path)  # started during the run, but not by a test of it
    other_run = spawned(tmp_path, "run2")
    mine = spawned(tmp_path, "run1")
    for proc in (theirs, other_run, mine):
        assert _listed(tmp_path, proc.pid)
    assert set(guard.leftovers(tmp_path, before, "run1")) == {mine.pid}


def test_stop_ends_a_leftover(tmp_path, spawned):
    proc = spawned(tmp_path)
    assert _listed(tmp_path, proc.pid)
    [stopped] = guard.stop([proc.pid])
    assert stopped.gone
    assert proc.wait(timeout=10) is not None
    assert proc.pid not in guard.running(tmp_path)


CONFTEST = f"""\
import importlib.util
from pathlib import Path

_spec = importlib.util.spec_from_file_location("stack_guard", {str(GUARD)!r})
_guard = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_guard)


def pytest_configure(config):
    config.pluginmanager.register(_guard.StackGuard(Path(__file__).parent), "torq-stack-guard")
"""

TESTS = f"""\
import subprocess, sys
from pathlib import Path

TORQ_Q = str(Path(__file__).parent / "lib" / "torq" / "torq.q")

def test_starts_a_stack_and_forgets_it():
    subprocess.Popen([sys.executable, "-c", {SLEEPER!r}, TORQ_Q, "-stackid", "6999"],
                     start_new_session=True)

def test_passes():
    pass
"""


def _run(root: Path) -> subprocess.CompletedProcess[str]:
    (root / "conftest.py").write_text(CONFTEST)
    (root / "test_leaks.py").write_text(TESTS)
    env = {k: v for k, v in os.environ.items() if not k.startswith("PYTEST_")}
    return subprocess.run(
        [sys.executable, "-m", "pytest", "test_leaks.py", "-p", "no:cacheprovider",
         "-p", "no:xdist", "-o", "addopts="],
        cwd=root, capture_output=True, text=True, env=env, timeout=120, check=False,
    )  # fmt: skip


def test_a_run_that_leaves_a_stack_fails_naming_it_and_stops_it(tmp_path, spawned):
    developers = spawned(tmp_path)  # running before the run: theirs, left alone
    other = spawned(tmp_path / "other-checkout")
    assert _listed(tmp_path, developers.pid)
    try:
        done = _run(tmp_path)
        out = done.stdout + done.stderr
        assert done.returncode == 1, out
        assert "2 passed" in out
        assert "TorQ processes left running" in out and "(#3044)" in out
        named = [int(p) for p in re.findall(r"pid (\d+) \(", out)]
        assert len(named) == 1, out
        assert developers.pid not in named and other.pid not in named
        assert named[0] not in guard.running(tmp_path), "the leftover was stopped"
        assert developers.poll() is None and other.poll() is None, "others' left running"
    finally:
        guard.stop([p for p in guard.running(tmp_path) if p != developers.pid])


def test_a_stack_started_mid_run_by_someone_else_is_left_alone(tmp_path):
    (tmp_path / "conftest.py").write_text(CONFTEST)
    env = {k: v for k, v in os.environ.items() if not k.startswith("PYTEST_")}
    mid = tmp_path / "mid.py"
    mid.write_text(  # a developer's stack, started from outside the run while it runs
        "import subprocess, sys, pathlib\n"
        "root = pathlib.Path(sys.argv[1])\n"
        "subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(120)',\n"
        "    str(root / 'lib' / 'torq' / 'torq.q'), '-stackid', '6998'], start_new_session=True)\n"
    )
    (tmp_path / "test_leaks.py").write_text(
        "import subprocess, sys, os\n"
        "def test_passes():\n"
        f"    env = {{k: v for k, v in os.environ.items() if k != {guard.MARKER!r}}}\n"
        f"    cmd = [sys.executable, {str(mid)!r}, {str(tmp_path)!r}]\n"
        "    subprocess.run(cmd, env=env, check=True)\n"
    )
    try:
        done = subprocess.run(
            [sys.executable, "-m", "pytest", "test_leaks.py", "-p", "no:cacheprovider",
             "-p", "no:xdist", "-o", "addopts="],
            cwd=tmp_path, capture_output=True, text=True, env=env, timeout=120, check=False,
        )  # fmt: skip
        assert done.returncode == 0, done.stdout + done.stderr
        assert "TorQ processes left running" not in done.stdout
        assert guard.running(tmp_path), "the developer's stack was left running"
    finally:
        guard.stop(list(guard.running(tmp_path)))


def test_a_run_that_leaves_nothing_passes(tmp_path):
    (tmp_path / "conftest.py").write_text(CONFTEST)
    (tmp_path / "test_leaks.py").write_text("def test_passes():\n    pass\n")
    env = {k: v for k, v in os.environ.items() if not k.startswith("PYTEST_")}
    done = subprocess.run(
        [sys.executable, "-m", "pytest", "test_leaks.py", "-p", "no:cacheprovider",
         "-p", "no:xdist", "-o", "addopts="],
        cwd=tmp_path, capture_output=True, text=True, env=env, timeout=120, check=False,
    )  # fmt: skip
    assert done.returncode == 0, done.stdout + done.stderr
    assert "TorQ processes left running" not in done.stdout


def test_a_process_whose_command_line_is_not_utf8_is_listed_over(tmp_path):
    """Any process on the machine may hold such bytes; the listing failed every test's teardown."""
    other = subprocess.Popen([b"/bin/sh", b"-c", b"sleep 30; : \xff\xfe"])
    try:
        assert guard.running(tmp_path) == {}
        assert isinstance(guard.environment(other.pid), str)
    finally:
        other.kill()
        other.wait()
