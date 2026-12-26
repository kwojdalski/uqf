"""A q child outlives its launcher under the owner record, or does nothing (backfill_child).

An import's owner record used to go when uqs was interrupted, while its q wrote on: the next
import read a journal without the later batches and appended them a second time.
"""

from __future__ import annotations

import os
import shutil
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any

import pytest
from attach_backfill_support import UQF_ROOT
from test_attach_backfill_ship import (  # noqa: F401
    Remote,
    _batch_ids,
    _ship,
    approved,
    exported,
    read_rows,
    receivers,
    upstream,
    world,
)

from uqs.attach import backfill_owner, backfill_receiver, config, journal_owner
from uqs.attach.backfill import state_dir_of
from uqs.interpreter import PEACHQ, q_impl, q_interpreter
from uqs.paths import UqsError
from uqs.stack import backfill_status

NAME = "a1"
WORKER = "w"
#: Stands in for q: waits for the word on stdin as the scripts do, then says it started.
FAKE_Q = 'read -r line; [ "$line" = go ] || exit 2; echo $$ > "$1"; exec sleep 60'
#: Run through the CLI's own main, whose signal handlers are what a real uqs has.
LAUNCHER = """
import os, sys, time
from pathlib import Path
from uqs.attach import backfill_child, backfill_owner
from uqs.cli import entry
root, phase, fake_q = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
def claim(pid):
    (root / "pid").write_text(str(pid))
    if phase == "before the claim":
        (root / "ready").touch(); time.sleep(60)
    backfill_owner.claim("a1", "w", pid, "dest", root / "attach")
def app(**_):
    with open(root / "out", "wb") as out:
        proc = backfill_child.start(["/bin/sh", "-c", fake_q, "q", str(root / "started")],
                                    cwd=root, env=os.environ, out=out, claim=claim)
        (root / "ready").touch()
        backfill_child.finish(proc, "a1", "w", attach_root=root / "attach", stop=root / "stop")
entry.app, sys.argv = app, ["uqs"]
entry.main()
"""


@pytest.fixture(autouse=True)
def _ctrl_c_is_heard():
    """A run started in the background (a push hook's, say) inherits an ignored SIGINT."""
    was = signal.signal(signal.SIGINT, signal.default_int_handler)
    yield
    signal.signal(signal.SIGINT, was)


def _until(condition, what: str, seconds: float = 30) -> None:
    deadline = time.monotonic() + seconds
    while not condition():
        assert time.monotonic() < deadline, f"never {what}"
        time.sleep(0.02)


def _running(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


@pytest.mark.parametrize("send", [os.kill, os.killpg], ids=["the pid", "the group"])
@pytest.mark.parametrize("sig", [signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGKILL])
@pytest.mark.parametrize("phase", ["before the claim", "while q runs"])
def test_a_signalled_launcher_leaves_q_owned_or_not_started(tmp_path, phase, sig, send):
    """SIGINT and SIGTERM (a kill, a `timeout`, a cancelled MCP call) are waited out, SIGHUP and
    SIGKILL end uqs: either way no q runs without its record."""
    launcher = subprocess.Popen(
        [sys.executable, "-c", LAUNCHER, str(tmp_path), phase, FAKE_Q], start_new_session=True
    )
    waits = sig in (signal.SIGINT, signal.SIGTERM)
    pid = 0

    def owners():
        return [r["pid"] for r in backfill_owner.active(NAME, tmp_path / "attach")]

    try:
        _until((tmp_path / "ready").exists, "ready")
        pid = int((tmp_path / "pid").read_text())
        if phase == "while q runs":
            _until((tmp_path / "started").exists, "started")
        send(launcher.pid, sig)
        if phase == "before the claim":
            launcher.wait(timeout=30)
            _until(lambda: not _running(pid), "gone")
            assert not (tmp_path / "started").exists(), "an unrecorded q did nothing"
            return
        if waits:
            _until((tmp_path / "stop").exists, "answered")
            send(launcher.pid, sig)  # and a second one changes nothing
            with pytest.raises(subprocess.TimeoutExpired):
                launcher.wait(timeout=0.5)
        else:
            launcher.wait(timeout=30)
        assert _running(pid) and owners() == [pid], "q runs on, and the record names it"
        os.kill(pid, signal.SIGKILL)
        launcher.wait(timeout=30)
        _until(lambda: not owners(), "released")
        assert launcher.returncode != 0
    finally:
        for left in (launcher.pid, pid):
            if left and _running(left):
                os.kill(left, signal.SIGKILL)
        launcher.wait()


@pytest.mark.parametrize(
    "script",
    [
        ["attached_receiver.q", "-contract", "c", "-attachment", "a"],
        ["attached_ship_cover.q", "-spool", "s", "-committed", "c"],
    ],
)
def test_q_does_nothing_when_its_launcher_never_recorded_it(script):
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter")
    done = subprocess.run(
        [str(q), f"scripts/jobs/{script[0]}", *script[1:], "-await_claim"], cwd=UQF_ROOT,
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60, check=False,
    )  # fmt: skip
    assert done.returncode == 2, done.stdout + done.stderr
    assert "ended before it recorded this run" in done.stdout


#: Each spooled batch once per version, appended: enough work to interrupt part way.
SPOOL_Q = r"""
\l src/init.q
.qetl.load.only:`symbol$()
\l src/etl/init.q
dir:getenv`SP;
f:.qetl.io.remote.spool.files dir;
m:{-9!get hsym `$dir,"/",string x} each f;
hdel each hsym `$(dir,"/"),/:string f;
again:{[v;m]
    r:m 1;
    r[`opts]:@[r`opts;`on_conflict`source_version;:;(`append;`$"v",string v)];
    r[`batch_id]:.qetl.io.remote.batch_id[r`attachment;r`dataset;r`target;r`opts;r`batch];
    .qetl.io.remote.spool.call[dir;(m 0;r)]};
{[m;v] again[v] each m}[m] each 1+til 15;
-1 "ROWS ",string 15*sum {count (x 1)`batch} each m;
exit 0
"""


def _spooled(world) -> tuple[Path, str, int]:  # noqa: F811
    """A shipped spool made long, the contract that imports it, and the rows it stores."""
    kept: dict[str, str] = {}
    spool = world.tmp / "kept"

    def importer(contract, there):
        shutil.copytree(there, spool)
        kept["contract"] = contract
        refused = [{"batch_id": i, "error": "not yet"} for i in _batch_ids(there)]
        return {"committed": [], "duplicate": [], "unreloaded": [], "refused": refused}

    _ship(world, Remote(world.tmp / "remote", importer))
    script = world.tmp / "spool.q"
    script.write_text(SPOOL_Q)
    made = subprocess.run(
        [str(q_interpreter(os.environ)), str(script)], cwd=UQF_ROOT,
        env={**os.environ, "SP": str(spool)}, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=120, check=False,
    )  # fmt: skip
    rows = int(next(x for x in made.stdout.splitlines() if x.startswith("ROWS "))[5:])
    return spool, kept["contract"], rows


@pytest.mark.skipif(q_impl() == PEACHQ, reason="the world is a kdb+ HDB and upstream")
def test_an_import_from_another_attach_root_does_not_append_beside_the_first(
    world,  # noqa: F811
    approved,  # noqa: F811
    receivers,  # noqa: F811
):
    """The owner record lies under $UQS_ATTACH_DIR and the batch journal under the status
    directory: two shells with one of each imported at once, and each appended every batch."""
    spool, contract, rows = _spooled(world)
    here = config.state_root()
    other = world.tmp / "other_attach"
    shutil.copytree(here, other)
    state = state_dir_of(world.paths, "pb-uat")
    report: list[dict] = []

    def import_from(root):
        return backfill_receiver.import_spool(
            world.paths, "pb-uat", contract, spool, ipc=world.stack, attach_root=root
        )

    first = threading.Thread(target=lambda: report.append(import_from(here)), daemon=True)
    first.start()
    held: list[dict] = []
    _until(lambda: held.extend(backfill_status.journal_owners(world.paths, "pb-uat")) or held,
           "the first import's record")  # fmt: skip
    os.kill(held[0]["pid"], signal.SIGSTOP)
    try:
        with pytest.raises(UqsError, match="another receiver or import is working on"):
            import_from(other)
        with pytest.raises(UqsError, match="then detach. Nothing was changed"):
            journal_owner.refuse_while_any(world.paths, "pb-uat", then="detach")
        would = backfill_receiver.stop_receivers("pb-uat", other, dry_run=True, paths=world.paths)
        assert [r["pid"] for r in would] == [held[0]["pid"]], "and it can be stopped from there"
    finally:
        os.kill(held[0]["pid"], signal.SIGCONT)
    first.join(120)
    assert not report[0]["refused"] and read_rows(world.hdb, "2015.01.07") == rows
    assert not (state / backfill_status.JOURNAL_OWNER).exists(), "its record went with it"
    again = import_from(other)
    assert again["committed"] == again["duplicate"] and read_rows(world.hdb, "2015.01.07") == rows


@pytest.mark.skipif(q_impl() == PEACHQ, reason="the world is a kdb+ HDB and upstream")
@pytest.mark.parametrize("how", ["Ctrl-C twice", "uqs job receiver stop"])
def test_an_interrupted_import_run_again_stores_what_one_import_would(
    world,  # noqa: F811
    approved,  # noqa: F811
    receivers,  # noqa: F811
    how,
):
    spool, contract, rows = _spooled(world)

    def import_it():
        return backfill_receiver.import_spool(
            world.paths, "pb-uat", contract, spool, ipc=world.stack
        )

    journal = state_dir_of(world.paths, "pb-uat") / journal_owner.JOURNAL
    owned: list[int] = []
    main = threading.get_ident()

    def wake(pid):
        try:
            _until(lambda: list(journal.parent.glob("logs/*.stop")), "the request to stop")
        finally:
            os.kill(pid, signal.SIGCONT)

    def interrupt():
        found: list[dict] = []
        _until(lambda: found.extend(backfill_owner.active("pb-uat")) or found, "q in its record")
        q = found[0]
        # q runs in short turns until its first batch is in, then holds still until it has been
        # asked to stop: on a busy machine it would otherwise finish before this thread looks
        while os.kill(q["pid"], signal.SIGSTOP) or not journal.exists():
            os.kill(q["pid"], signal.SIGCONT)
            time.sleep(0.02)
        threading.Thread(target=wake, args=(q["pid"],), daemon=True).start()
        owned.append(len(backfill_owner.active("pb-uat")))
        if how == "uqs job receiver stop":
            owned.append(backfill_receiver.stop_receivers("pb-uat")[0]["outcome"] == "stopped")
            return
        # at once: the second lands while the first is being answered. To the main thread, as a
        # terminal's reaches uqs, which has no other: this thread would not wake its wait for q
        for _ in range(2):
            signal.pthread_kill(main, signal.SIGINT)
        owned.append(len(backfill_owner.active("pb-uat")))

    stopper = threading.Thread(target=interrupt, daemon=True)
    stopper.start()
    with pytest.raises((KeyboardInterrupt, UqsError)) as ended:
        import_it()
    stopper.join()
    assert ended.type is KeyboardInterrupt or "stopped before the spool's end" in str(ended.value)
    assert owned == [1, 1], "the record outlived the interrupt, as q did"
    assert not backfill_owner.active("pb-uat"), "the record went with q"
    after_first = read_rows(world.hdb, "2015.01.07")
    assert 0 < after_first < rows, "it stopped part way"

    again = import_it()
    assert not again["refused"], "no batch was refused for the interrupt"
    assert again["duplicate"] and len(again["committed"]) > len(again["duplicate"])
    assert read_rows(world.hdb, "2015.01.07") == rows
    assert not list(journal.parent.glob("logs/*.stop"))


def test_finish_waits_out_every_interrupt_and_then_raises(tmp_path):
    """Whoever holds the wait: a cover has no stop file, and is waited for all the same."""

    class Child:
        pid = os.getpid()
        waits = 0

        def wait(self):
            self.waits += 1
            if self.waits < 4:
                assert backfill_owner.active(NAME, tmp_path), "held while it runs"
                raise KeyboardInterrupt
            return 0

    from uqs.attach import backfill_child

    with config.locked(NAME, tmp_path):
        backfill_owner.claim(NAME, WORKER, Child.pid, "dest", tmp_path)
    child: Any = Child()
    stop = tmp_path / "x.stop"
    with pytest.raises(KeyboardInterrupt):
        backfill_child.finish(child, NAME, WORKER, attach_root=tmp_path, stop=stop)
    assert child.waits == 4 and not stop.exists()
    assert not backfill_owner.active(NAME, tmp_path)
