"""Shared doubles for the attached-backfill tests (#1454): a scripted stack that also answers
`hdb_reader` and `writer_state`, an attachment on disk, and the world a test runs in."""

from __future__ import annotations

import os
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import pytest
from attach_support import FakeStack

from uqs.attach import backfill as attached
from uqs.attach import backfill_coordination as coordination
from uqs.attach import backfill_plan as planning
from uqs.attach import config, service
from uqs.attach.config import Attachment, Publisher, Stack, Storage
from uqs.attach.facts import Host
from uqs.attach.manifest import Manifest
from uqs.attach.remote import Endpoint, IpcError
from uqs.cli.common import shared
from uqs.cli.job import backfill_attached
from uqs.interpreter import q_interpreter
from uqs.paths import paths_for_root

UQF_ROOT = Path(__file__).resolve().parents[3]
#: A tree worker over an ODBC source with a fixture on 2026.09.11: the shape the attached
#: backfill needs, with nothing outside the tree (the crypto worker is the cryptorust bundle's).
WORKER = "duckdb_deals_backfill"
DATASET = "duckdb_deals"
FROM = datetime(2026, 9, 11, tzinfo=UTC)
TO = datetime(2026, 9, 13, tzinfo=UTC)


def tree_table() -> Any:
    found = attached._table_in(UQF_ROOT / "src/etl/plant_tables.q", DATASET)
    if found is None:
        raise AssertionError("plant table missing")
    return found


class _ErrorLog:
    """What the CLI's `_die` logged: refusals go to the log, not stdout."""

    def __init__(self) -> None:
        self.messages: list[str] = []

    def error(self, message: str, *args) -> None:
        self.messages.append(str(message).format(*args))

    def __getattr__(self, _name: str):
        return lambda *a, **kw: None


class HdbStack(FakeStack):
    """FakeStack whose HDB reader answers `hdb_reader` like a TorQ hdb process."""

    def __init__(
        self,
        hdb: Path,
        other: Path | None = None,
        reader_ports: dict[str, int] | None = None,
        holds: str = DATASET,
    ) -> None:
        super().__init__(6000)
        #: ports of readers that listen but never answer (a hung process, not a stopped one)
        self.hung: set[int] = set()
        #: per-process overrides of writer_state's answer
        self.state_over: dict[str, dict[str, Any]] = {}
        for name in ("rdb1", "wdb1"):
            self.named(name)["hdbdir"] = f":{hdb}"
        # a healthy attachment: its tickerplant still registers the attached table `holds`,
        # as admission's live check asks of one a restart would not restore (#2761)
        for key in ("tables", "published"):
            self.named("stp1")[key].append(holds)
        self.readers = {
            "hdb1": {"stackid": "6000", "hdbdir": str(hdb), "partitions": 2},
        }
        if other is not None:
            self.add(
                {**self.named("hdb1"), "procname": "hdb2", "port": self.stack_id + 4},
                listed_only=True,
            )
            self.readers["hdb2"] = {"stackid": "6000", "hdbdir": str(other), "partitions": 1}
        for name, port in (reader_ports or {}).items():
            reader = next(p for k, p in self.procs.items() if k < 0 and p["procname"] == name)
            self.procs.pop(-reader["port"])
            reader["port"] = port
            # a real process a test started on this machine: listed where it listens
            reader["host"] = "localhost"
            self.procs[-port] = reader
        self.refresh_discovery()

    def writer_state(self, name: str) -> dict[str, Any]:
        """A healthy writer on 2026-10-16 midday, end of day at midnight; tests override."""
        base = {
            "procname": name,
            "now": "2026.10.16D12:00:00.000000000",
            "eod_date": "2026.10.16",
            "next_roll": "2026.10.17D00:00:00.000000000",
        }
        if name.startswith("wdb"):
            return base | {
                "proctype": "wdb",
                "partition": "2026.10.16",
                "reloadcomplete": True,
                "hdbdir": self.named(name)["hdbdir"],
            }
        return base | {
            "proctype": "rdb",
            "partitions": ["2026.10.16"],
            "savetables": False,
            "reloadenabled": True,
            "hdbdir": self.named(name)["hdbdir"],
        }

    def call(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
        if op in ("hdb_reader", "writer_state"):
            self.calls.append((endpoint.port, op, request))
            if endpoint.port in self.refuse:
                raise IpcError(endpoint, op, "the credential of user 'admin' was refused", True)
            if endpoint.port in self.down:
                raise IpcError(endpoint, op, "cannot connect: Connection refused")
            if endpoint.port in self.hung:
                raise IpcError(endpoint, op, "q error: timed out")
            if op == "writer_state":
                over = self.state_over.get(endpoint.procname, {})
                if endpoint.procname.startswith("rdb") and "partition" in over:
                    # shorthand for tests that move a whole stack to one date: an rdb holds
                    # that date alone unless the test lists its `partitions` itself
                    over = {"partitions": [over["partition"]]} | over
                return {**self.writer_state(endpoint.procname), **over}
            return {"procname": endpoint.procname, **self.readers[endpoint.procname]}
        return super().call(endpoint, op, request)


def snapshot(*roots: Path) -> dict[str, tuple[int, int]]:
    """Every path under `roots` (and the roots themselves) with its size and mtime."""
    seen: dict[str, tuple[int, int]] = {}
    for root in roots:
        seen[str(root)] = (-1, -1) if not root.exists() else (0, 0)
        if root.is_dir():
            for p in sorted(root.rglob("*")):
                st = p.stat()
                seen[str(p)] = (st.st_size, st.st_mtime_ns)
    return seen


def fake_popen(monkeypatch, popen) -> None:
    """Make `popen` the Popen backfill_run starts its worker with - in its own
    namespace only. Patching the shared subprocess module instead broke every
    other subprocess.run on the way there: on macOS, which has no
    /proc/mounts, facts.filesystem_of runs `mount` (#1879)."""
    import subprocess
    import types

    from uqs.attach import backfill_run

    shim = types.SimpleNamespace(**{**vars(subprocess), "Popen": popen})
    monkeypatch.setattr(backfill_run, "subprocess", shim)


def make_world(monkeypatch, tmp_path):
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    attach_dir, status = tmp_path / "attachments", tmp_path / "status"
    hdb = tmp_path / "hdb"
    (hdb / "2026.09.11" / DATASET).mkdir(parents=True)
    monkeypatch.setenv(config.ATTACH_DIR_ENV, str(attach_dir))
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    # The local path bootstraps this stack: its data directory, and the setenv.sh that now
    # records UQF_STATUS_DIR (#2038), belong in the test's tmp, not the checkout's output/.
    (tmp_path / "data").mkdir()
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path / "data"))
    # a developer shell may hold the credential: these tests mean the unconfigured source
    monkeypatch.setenv("UQF_SOURCE_CRED_DUCKDB_DEALS", "")
    errors = _ErrorLog()
    monkeypatch.setattr(shared, "log", errors)
    # bound at import, so not the patch above: its waiver warning would otherwise go to a sink an
    # earlier CliRunner left closed, and print a timestamped logging error into the output
    monkeypatch.setattr(backfill_attached, "log", errors)
    stack = HdbStack(hdb)
    # the scripted stack's host is 'testhost': it is this machine as far as these tests go
    monkeypatch.setattr(coordination, "HOST", Host(local_names=("testhost",)))
    # a local filesystem, whatever the machine: the real lookup runs `mount` on a host with no
    # /proc/mounts, which a test that doubles subprocess.Popen turns into a TypeError (macOS)
    monkeypatch.setattr(coordination, "filesystem_of", lambda path: "ext4")
    monkeypatch.setattr(service, "ipc_for", lambda att: stack)
    save_attachment("pb-uat", hdb)
    paths = paths_for_root(UQF_ROOT)
    return type(
        "World",
        (),
        {
            "stack": stack,
            "hdb": hdb,
            "status": status,
            "attach_dir": attach_dir,
            "paths": paths,
            "tmp": tmp_path,
            "errors": errors.messages,
            "monkeypatch": monkeypatch,
        },
    )


def save_attachment(
    name: str,
    hdb: Path,
    *,
    state: str | None = "verified",
    stack_id: int = 6000,
    pin: bool = True,
    host: str = "testhost",
    table=None,
    origin: dict | None = None,
    consumers: tuple[str, ...] = ("rdb1", "wdb1"),
) -> Attachment:
    att = Attachment(
        name=name,
        stack=Stack(stack_id, host, host, stack_id + 1, "stp1", consumers),
        publisher=Publisher("pb_job", "pb_ledger1"),
        tables=(table or tree_table(),),
        storage=Storage(hdb_dir=str(hdb) if pin else ""),
        origin=origin or {},
    )
    config.save(att)
    Manifest.path_for(name).unlink(missing_ok=True)
    if state is not None:
        m = Manifest.new(att, Manifest.path_for(name))
        m.set_state(state, "test")
    return att


def plan(world, *, ipc=None, port=None, fixture=False):
    return planning.plan_attached(
        world.paths,
        "pb-uat",
        WORKER,
        "v1",
        FROM,
        TO,
        ipc=ipc or world.stack,
        port=port,
        fixture=fixture,
        on_conflict="replace",
    )


def facts_of(**over):
    base = {
        "worker": WORKER,
        "dataset": DATASET,
        "source": DATASET,
        "source_version": "v1",
        "live": True,
        "custom_io": False,
        "on_conflict": "upsert",
        "width": "1D",
        "partition": "",
        "time_column": "source_time",
        "planned": 2,
        "cursor": "",
        "reload_owed": False,
        "windows": [
            {
                "range_from": "2026.09.11D00:00:00.000000000",
                "range_to": "2026.09.12D00:00:00.000000000",
                "decision": "covered",
            },
            {
                "range_from": "2026.09.12D00:00:00.000000000",
                "range_to": "2026.09.13D00:00:00.000000000",
                "decision": "fetch",
            },
        ],
        "dates": ["2026.09.12"],
    }
    return base | over


def plan_with(world, facts, *, ipc=None):
    world.monkeypatch.setattr(planning, "evaluate", lambda *a, **k: facts)
    return plan(world, ipc=ipc)


def free_port() -> int:
    import socket

    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    # a killed PeachQ leaves /tmp/kx.<port>, beside which none listens again
    return free_port() if Path(f"/tmp/kx.{port}").exists() else port


def start_upstream():
    """The q process a worker reads over IPC (tests/q/upstream_instance.q): the starter pack's 2015
    trades. Returns (process, port); the caller terminates it."""
    import socket
    import subprocess
    import time

    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter")
    port = free_port()
    proc = subprocess.Popen(
        [str(q), "tests/q/upstream_instance.q", "-p", str(port), "-q"],
        cwd=UQF_ROOT,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    for _ in range(100):
        try:
            socket.create_connection(("127.0.0.1", port), 0.2).close()
            return proc, port
        except OSError:
            time.sleep(0.2)
    proc.terminate()
    pytest.fail("the upstream q process did not come up")


# ------------------------------------------------- receivers a test started (#1760)
#
# `uqs job receiver start` starts scripts/jobs/attached_receiver.q in a session of its own,
# and the receiver stops itself only at its -deadline. A test that loses track of
# one - a refusal that started it anyway, a failed assertion, a stop that looked in
# the wrong attachment directory - leaves it idling on its port for as long as that
# deadline says. These find a test's receivers by the paths on their command line
# (each names its HDB and journal, under the test's tmp_path) and stop them.

RECEIVER_SCRIPT = "attached_receiver.q"


def receivers_under(root: Path) -> list[int]:
    """The live attached_receiver.q processes whose command line names a path under
    `root` - this test's (or this run's) receivers, and no one else's."""
    import subprocess

    spellings = {str(root), str(root.resolve())}
    listed = subprocess.run(
        ["ps", "-A", "-ww", "-o", "pid=,stat=,command="],
        capture_output=True,
        text=True,
        errors="surrogateescape",  # any process may hold bytes that are not UTF-8
        timeout=30,
        check=True,
    )
    found = []
    for line in listed.stdout.splitlines():
        pid, stat, command = (line.split(None, 2) + ["", ""])[:3]
        if stat.startswith("Z") or RECEIVER_SCRIPT not in command:
            continue
        if any(s + os.sep in command or command.endswith(s) for s in spellings):
            found.append(int(pid))
    return found


def _gone(pid: int) -> bool:
    try:
        reaped, _ = os.waitpid(pid, os.WNOHANG)
        if reaped == pid:
            return True
    except ChildProcessError:
        pass  # not this process's child, or already reaped
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


def stop_process(pid: int, grace: float = 5.0) -> None:
    """SIGTERM `pid`, then SIGKILL it if it is still there after `grace` seconds."""
    import signal
    import time

    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.kill(pid, sig)
        except ProcessLookupError:
            return
        until = time.monotonic() + grace
        while time.monotonic() < until:
            if _gone(pid):
                return
            time.sleep(0.05)


class Receivers:
    """The receivers one test starts: each is stopped in teardown whatever the
    test's outcome, and so is any other receiver under the test's tmp_path."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.pids: list[int] = []

    def start(self, paths, attachment: str, contract: str, *, port: int, ipc) -> dict[str, Any]:
        from uqs.attach import backfill_receiver

        started = backfill_receiver.receive(paths, attachment, contract, port=port, ipc=ipc)
        self.pids.append(started["pid"])
        return started

    def stop_all(self) -> None:
        for pid in dict.fromkeys([*self.pids, *receivers_under(self.root)]):
            stop_process(pid)
