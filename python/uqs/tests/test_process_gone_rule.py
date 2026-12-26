"""One rule: is the q process a file names provably dead? (#726, #1362)

`uqs job backfill --wait` and the frontend's status reader all call uqs.liveness. The Airflow
sensor cannot - uqf_airflow_provider does not depend on uqs - so it carries a
copy, uqf_airflow_provider.liveness. These tests hold that copy to the
original twice over: its functions must be the same syntax tree, and every
case goes to every reader, which must all answer the same.

They had already drifted once. q records `.z.h`, which is lower-case, and the
two status readers compared hosts without case while the lock check did not:
on a host whose name has capitals, a dead run's lock read as another host's,
live forever, and its checkpoint could never be cleared.

Here, in uqs's tests, because uqs is the one package the workspace installs
beside both others.
"""

from __future__ import annotations

import ast
import os
import socket
import subprocess
import sys
import time
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from uqf_airflow_provider import liveness as provider_liveness
from uqf_airflow_provider.sensor import process_gone as sensor_gone
from uqf_frontend.status import _process_gone as frontend_gone
from uqs import liveness

HOST = socket.gethostname()


def _dead_pid() -> int:
    """A pid that just exited: as dead as a pid can be proven to be."""
    proc = subprocess.Popen(["true"])
    proc.wait()
    return proc.pid


#: A time the writer recorded while alive: a q `.j.j` timestamp, no zone.
NOW = "2999-01-01T00:00:00.000000000"
LONG_AGO = "2000-01-01T00:00:00.000000000"

#: This machine's pid space in these cases, and another container's that shares
#: its hostname (#2986): set on both liveness modules, so the cases read the
#: same on Linux and on macOS, which has no /proc.
HERE_SPACE = "boot-a/pid:[1]"
OTHER_SPACE = "boot-b/pid:[2]"

CASES = {
    "dead pid, this host as recorded": (lambda: _dead_pid(), HOST, NOW, "", True),
    "dead pid, host lower-cased as q's .z.h is": (lambda: _dead_pid(), HOST.lower(), NOW, "", True),
    "dead pid, host upper-cased": (lambda: _dead_pid(), HOST.upper(), NOW, "", True),
    "live pid, this host": (os.getpid, HOST.lower(), NOW, "", False),
    "dead pid, another host": (lambda: _dead_pid(), "elsewhere.example", NOW, "", False),
    # pid 1 again after a container restart: alive, but not the writer (#2652). These
    # records carry no proc_start, so this is the rule where there is no /proc.
    "live pid started after the file was written": (os.getpid, HOST.lower(), LONG_AGO, "", True),
    "live pid recycled, another host": (os.getpid, "elsewhere.example", LONG_AGO, "", False),
    # kill() reads these as process groups, so signal 0 "finds" them (#2983)
    "pid 0, this host": (lambda: 0, HOST.lower(), NOW, "", True),
    "pid -1, this host": (lambda: -1, HOST.lower(), NOW, "", True),
    "dead pid, this host, this pid space": (
        lambda: _dead_pid(),
        HOST.lower(),
        NOW,
        HERE_SPACE,
        True,
    ),
    # another container sharing the hostname: its pid numbers its own space, so
    # a number dead here proves nothing - the sensor read it as gone (#3194)
    "dead pid, this hostname, another pid space": (
        lambda: _dead_pid(),
        HOST.lower(),
        NOW,
        OTHER_SPACE,
        False,
    ),
}


@pytest.mark.parametrize("case", list(CASES))
def test_every_reader_answers_alike(case, monkeypatch):
    make_pid, host, updated_at, pid_space, gone = CASES[case]
    for module in (liveness, provider_liveness):
        monkeypatch.setattr(module, "local_pid_space", lambda: HERE_SPACE)
        monkeypatch.setattr(module, "BOOT_ID", "/nonexistent")
    pid = make_pid()
    # Each reader reads only these six; each package's own status type has more.
    status: Any = SimpleNamespace(
        terminal=False, pid=pid, host=host, updated_at=updated_at, pid_space=pid_space,
        proc_start="",
    )  # fmt: skip
    answers = {
        "uqs.liveness": liveness.process_gone(host, pid, updated_at, pid_space),
        "airflow provider's copy": provider_liveness.process_gone(host, pid, updated_at, pid_space),
        "airflow sensor": sensor_gone(status),
        "frontend status": frontend_gone(status),
    }
    assert answers == dict.fromkeys(answers, gone), f"{case}: {answers}"


def test_every_reader_tells_the_writer_by_its_recorded_start(monkeypatch):
    """A live pid is the writer by the start it recorded, whatever the times say."""
    here = os.getpid()
    for mark, gone in ((liveness.process_mark(here), False), ("another-boot/1", True)):
        for written in (NOW, LONG_AGO):
            status: Any = SimpleNamespace(
                terminal=False, pid=here, host=HOST, updated_at=written,
                pid_space=liveness.local_pid_space(), proc_start=mark,
            )  # fmt: skip
            assert (sensor_gone(status), frontend_gone(status)) == (gone, gone), (mark, written)


def _functions(path: str) -> dict[str, str]:
    """Each top-level function in `path`, as its syntax tree without its
    docstring - what it does, not how it is described - and each module-level
    constant (`BOOT_ID`, `PID_NAMESPACE`), which the functions read: a copy
    reading another /proc path is as drifted as one with another body (#3205)."""
    out = {}
    for node in ast.parse(Path(path).read_text()).body:
        if isinstance(node, (ast.Assign, ast.AnnAssign)):
            targets = node.targets if isinstance(node, ast.Assign) else [node.target]
            for target in targets:
                out[f"constant {ast.unparse(target)}"] = ast.dump(node.value) if node.value else ""
        if isinstance(node, ast.FunctionDef):
            body = node.body
            if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant):
                body = body[1:]
            out[node.name] = ast.dump(ast.Module(body=body, type_ignores=[]))
            returns = ast.dump(node.returns) if node.returns else ""
            out[node.name + " signature"] = ast.dump(node.args) + returns
    return out


def test_the_providers_copy_is_uqs_liveness():
    """A change to uqs.liveness that is not copied fails here, not in Airflow."""
    original = liveness.__file__
    copy = provider_liveness.__file__
    assert original and copy
    assert _functions(copy) == _functions(original), (
        f"{copy} has drifted from {original} - copy uqs.liveness's functions over"
    )


def test_a_copy_whose_constant_drifted_is_caught(tmp_path):
    """The drift check reads constants too: a copy reading another /proc file
    for the boot id numbers every pid space differently, with identical
    function bodies (#3205)."""
    original = Path(liveness.__file__).read_text()
    drifted = original.replace(
        'BOOT_ID = "/proc/sys/kernel/random/boot_id"', 'BOOT_ID = "/proc/sys/kernel/random/uuid"'
    )
    assert drifted != original, "uqs.liveness no longer spells BOOT_ID the way this test reads it"
    copy = tmp_path / "liveness.py"
    copy.write_text(drifted)
    assert _functions(str(copy)) != _functions(liveness.__file__)


def test_importing_liveness_loads_no_other_uqs_module():
    """uqf_frontend's status read path imports it, as it does timefmt (#1326)."""
    probe = (
        "import sys, uqs.liveness; "
        "print(sorted(m for m in sys.modules if m.startswith('uqs.') and m != 'uqs.liveness'))"
    )
    out = subprocess.run(
        [sys.executable, "-c", probe], capture_output=True, text=True, check=True
    ).stdout.strip()
    assert out == "[]"


# ------------------------------------------------------- the pid space (#2986)


@pytest.mark.parametrize(
    ("recorded", "here", "same"),
    [
        ("boot-a/pid:[1]", "boot-a/pid:[1]", True),
        ("boot-b/pid:[2]", "boot-a/pid:[1]", False),  # a container sharing the hostname
        (None, "boot-a/pid:[1]", True),  # written by a version that recorded none
        ("", "boot-a/pid:[1]", True),  # written where there is no /proc
        ("boot-b/pid:[2]", "", True),  # read where there is no /proc: host alone
    ],
)
def test_a_recorded_pid_space_must_match_this_machine_s(monkeypatch, recorded, here, same):
    monkeypatch.setattr(liveness, "local_pid_space", lambda: here)
    assert liveness.on_this_host(HOST, recorded) is same
    assert liveness.process_gone(HOST, _dead_pid(), NOW, recorded) is same
    assert liveness.on_this_host("elsewhere.example", recorded) is False


@pytest.mark.parametrize(
    ("written", "pid1_began", "gone"),
    [
        (LONG_AGO, "2026-01-01T00:00:00+00:00", True),  # before a reboot or restart
        (NOW, "2026-01-01T00:00:00+00:00", False),  # another machine, live
        (LONG_AGO, None, False),  # pid 1's start unreadable
        (None, "2026-01-01T00:00:00+00:00", False),  # the record's time unreadable
    ],
)
def test_another_pid_space_is_judged_by_when_this_one_began(monkeypatch, written, pid1_began, gone):
    """A record from this machine before a reboot, or this container before its
    restart, still clears itself (#2497); another live machine sharing the
    hostname is protected (#2986)."""
    from datetime import datetime

    began = datetime.fromisoformat(pid1_began) if pid1_began else None
    monkeypatch.setattr(liveness, "local_pid_space", lambda: "boot-a/pid:[1]")
    monkeypatch.setattr(liveness, "process_started", lambda pid: began if pid == 1 else None)
    assert liveness.process_gone(HOST, os.getpid(), written, "boot-b/pid:[2]") is gone


def test_the_pid_space_is_read_from_proc_or_is_empty():
    space = liveness.local_pid_space()
    if Path(liveness.BOOT_ID).exists():
        assert space.count("/pid:[") == 1, space
    else:
        assert space == "", "no /proc (macOS): the host alone names the machine"


# ------------------------------------------------------------- zombies (#3151)


def test_a_zombie_is_dead_to_every_liveness_check():
    """A crashed worker its parent has not reaped is a zombie: exited, yet
    signal 0 and `ps -p` still find it. q's lock rule called it alive, so its
    stale lock was never broken, while `uqs stop` called it gone - three checks,
    two answers (#3151). The zombie here is a `sleep 0` whose parent execs into
    a `sleep` that never reaps it, so it is no child of this process."""
    from uqs.interpreter import q_interpreter
    from uqs.process_stop import pid_running

    parent = subprocess.Popen(
        ["sh", "-c", "sleep 0 & echo $!; exec sleep 30"], stdout=subprocess.PIPE, text=True
    )
    try:
        assert parent.stdout is not None
        zombie = int(parent.stdout.readline())
        for _ in range(200):  # until the child has exited and only waits to be reaped
            if liveness.process_state(zombie).startswith("Z"):
                break
            time.sleep(0.05)
        if not liveness.process_state(zombie).startswith("Z"):
            # a loaded CI runner has failed to show the zombie within 2.5s; the
            # rule under test needs one, so this is no evidence either way
            pytest.skip("the probe made no zombie within 10s on this runner")
        answers = {
            "uqs.liveness.pid_alive": liveness.pid_alive(zombie),
            "airflow provider's pid_alive": provider_liveness.pid_alive(zombie),
            "uqs.process_stop.pid_running": pid_running(zombie),
        }
        q = q_interpreter(os.environ)
        if q is not None:
            root = Path(__file__).resolve().parents[3]
            out = subprocess.run(
                [str(q), "-q"],
                input="\\l src/init.q\n\\l src/etl/core/backfill_state.q\n"
                f"-1 string .qetl.job.bounded.state.pid_alive {zombie};\nexit 0\n",
                capture_output=True,
                text=True,
                cwd=root,
                timeout=60,
                check=False,
            ).stdout
            assert out.strip() in ("0", "1"), f"q answered {out!r}"
            answers["q's pid_alive"] = out.strip() == "1"
        assert answers == dict.fromkeys(answers, False), answers
    finally:
        parent.kill()
        parent.wait()
