"""The stack reaching a running publisher back, and what runtime-only costs it (#1651).

Preflight can check only the name the publisher registers under; whether the
stack can open its port is tried once it runs - in the workflow straight after
the start, and in verify when it is already up. Both ask discovery, with the
read-only `reach` operation, to open and close a handle to it.
"""

from __future__ import annotations

import json
import socket
import subprocess
import threading
import time
from collections.abc import Iterator
from dataclasses import replace
from pathlib import Path

import pytest
from attach_support import FakeStack, make_bundle

from uqs.attach import config, facts, plan, reach, resolution, service, verify, workflow
from uqs.attach.config import Attachment
from uqs.attach.facts import Host
from uqs.attach.manifest import Manifest
from uqs.attach.remote import Bounded, Endpoint, IpcError, KolaIpc, source
from uqs.paths import repo_root

ROOT = repo_root()
#: This machine, where only its own names are local: uat-box.example is not.
HERE = Host(lambda h, p: False, ("localhost",))
#: The same machine with the publisher listening on it.
LISTENING = Host(lambda h, p: True, ("localhost",))


class Publisher:
    def __init__(self, listens: bool = True) -> None:
        self.on, self.started, self.listens = False, 0, listens

    def running(self, att) -> bool:
        return self.on and self.listens

    def start(self, att) -> None:
        self.on, self.started = True, self.started + 1

    def stop(self, att) -> None:
        self.on = False


@pytest.fixture(autouse=True)
def no_real_ports(monkeypatch):
    monkeypatch.setattr(facts, "_tcp_open", lambda host, port: False)
    monkeypatch.setattr(reach, "START_WAIT_S", 0.0)


@pytest.fixture
def bundle(tmp_path: Path) -> Path:
    return make_bundle(tmp_path / "piggybank")


def _att(bundle: Path, host: str = "uat-box.example") -> Attachment:
    att = service.create(
        "pb-uat", "pb_general_ledger", bundle, 6000, ROOT, host=host, runtime_only=True
    )
    return replace(att, publisher=replace(att.publisher, advertised_host="laptop.corp"))


def _where(att: Attachment) -> str:
    return f"laptop.corp:{plan.publisher_port(att, ROOT).port}"


def _run(att: Attachment, fake: FakeStack, state: Path, publisher: Publisher, host=HERE):
    resolved = resolution.Resolved(att, "new", config.directory(att.name, state))
    return workflow.execute(
        resolved, plan.build(att, fake, ROOT), fake, ROOT, publisher, state_dir=state, host=host
    )


def _reach_calls(fake: FakeStack) -> list[tuple[int, dict]]:
    return [(port, req) for port, op, req in fake.calls if op == "reach"]


# ------------------------------------------------------------------- the check


def test_discovery_is_asked_to_reach_the_advertised_address(bundle):
    fake, att = FakeStack(6000), _att(bundle)
    assert reach.check(att, fake, 6020) is None
    assert _reach_calls(fake) == [
        (6001, {"host": "laptop.corp", "port": 6020, "timeout": reach.TIMEOUT_MS})
    ]


def test_an_address_the_stack_cannot_open_is_a_blocker_naming_it(bundle):
    fake, att = FakeStack(6000), _att(bundle)
    fake.unreachable["laptop.corp:6020"] = "timeout"
    found = reach.check(att, fake, 6020)
    assert found is not None and found.level == "blocker"
    assert found.code == "PUBLISHER_UNREACHABLE_FROM_STACK"
    assert "cannot connect back to pb_ledger1 at laptop.corp:6020: timeout" in found.message
    assert found.facts == {"address": "laptop.corp:6020"}


def test_a_discovery_that_cannot_be_asked_is_no_pass(bundle):
    fake, att = FakeStack(6000), _att(bundle)
    fake.down.add(6001)
    found = reach.check(att, fake, 6020)
    assert found is not None and found.code == "DISCOVERY_UNREACHABLE", found
    assert "could not be asked whether it reaches" in found.message


def test_a_just_started_publisher_is_retried_until_it_listens(bundle):
    fake, att, pub = FakeStack(6000), _att(bundle), Publisher()
    answers, now, slept = iter([False, False, True]), [0.0], []
    pub.running = lambda a: next(answers)  # ty: ignore[invalid-assignment]

    def sleep(s: float) -> None:
        slept.append(s)
        now[0] += s

    found = reach.after_start(att, fake, 6020, pub, wait_s=10, sleep=sleep, clock=lambda: now[0])
    assert found is None and slept == [1.0, 1.0] and len(_reach_calls(fake)) == 1


# ------------------------------------------------------------------ the workflow


def test_a_publisher_the_stack_reaches_is_attached(bundle, tmp_path):
    fake, att, pub = FakeStack(6000), _att(bundle), Publisher()
    out = _run(att, fake, tmp_path, pub)
    assert out.ok, out.stages
    assert [s.name for s in out.stages] == ["save", "apply", "verify", "start", "reach"]
    assert out.stages[-1].status == "done" and pub.on
    assert Manifest.load(att.name, tmp_path).state == "verified"
    assert [r["host"] for _, r in _reach_calls(fake)] == ["laptop.corp"]


def test_a_publisher_the_stack_cannot_reach_is_never_reported_attached(bundle, tmp_path):
    fake, att, pub = FakeStack(6000), _att(bundle), Publisher()
    fake.unreachable[_where(att)] = "hop. OS reports: Connection refused"
    out = _run(att, fake, tmp_path, pub)
    assert not out.ok
    last = out.stages[-1]
    assert (last.name, last.status) == ("reach", "failed")
    assert last.detail.startswith("PUBLISHER_UNREACHABLE_FROM_STACK: ")
    assert _where(att) in last.detail and "Connection refused" in last.detail
    assert not pub.on, "the publisher this run started is stopped again"
    assert out.recovery[0] == "pb_ledger1 was stopped"
    m = Manifest.load(att.name, tmp_path)
    assert m.state == "applied", "the start gate is closed again"


def test_a_publisher_that_never_listens_is_reported_as_that(bundle, tmp_path):
    """ATTACH2-9 (#3250): a publisher that died was reported as the stack unable
    to connect back, with firewall advice; it is its own finding now."""
    fake, att = FakeStack(6000), _att(bundle)
    out = _run(att, fake, tmp_path, Publisher(listens=False))
    assert out.stages[-1].status == "failed"
    assert out.stages[-1].detail.startswith("PUBLISHER_NOT_RUNNING: pb_ledger1 is not running")
    assert not any("firewall" in line for line in out.recovery)
    assert "find why pb_ledger1 stopped" in out.recovery[-1]
    assert _reach_calls(fake) == [], "nothing to ask the stack to reach"


def test_a_stack_on_this_machine_is_not_asked(bundle, tmp_path):
    fake, att = FakeStack(6000), _att(bundle, host="localhost")
    out = _run(att, fake, tmp_path, Publisher())
    assert out.ok and [s.name for s in out.stages][-1] == "start"
    assert "reach" not in fake.ops()


# ------------------------------------------------------------------------ verify


def _applied(att: Attachment, fake: FakeStack, state: Path) -> None:
    out = _run(att, fake, state, Publisher(), host=HERE)
    assert out.ok, out.stages


def test_verify_asks_the_stack_to_reach_a_running_publisher(bundle, tmp_path):
    fake, att = FakeStack(6000), _att(bundle)
    _applied(att, fake, tmp_path)
    r = verify.verify(att, fake, tmp_path, ROOT, LISTENING)
    assert r.ok and f"the stack reaches pb_ledger1 at {_where(att)}" in [c.name for c in r.checks]

    fake.unreachable[_where(att)] = "timeout"
    r = verify.verify(att, fake, tmp_path, ROOT, LISTENING)
    failed = [c for c in r.checks if not c.ok]
    assert [c.name for c in failed] == [f"the stack reaches pb_ledger1 at {_where(att)}"]
    assert failed[0].detail.startswith("PUBLISHER_UNREACHABLE_FROM_STACK: ")
    assert r.state == "applied"


def test_verify_does_not_try_a_publisher_that_is_not_running(bundle, tmp_path):
    fake, att = FakeStack(6000), _att(bundle)
    _applied(att, fake, tmp_path)
    before = len(_reach_calls(fake))
    assert verify.verify(att, fake, tmp_path, ROOT, HERE).ok
    assert len(_reach_calls(fake)) == before


# ------------------------------------------------------------------ runtime-only


def test_runtime_only_on_a_remote_stack_says_the_re_apply_is_the_operators(bundle, tmp_path):
    fake, att = FakeStack(6000), _att(bundle)
    shown = plan.build(att, fake, ROOT, facts.Facts(host=HERE))
    (warned,) = [f.message for f in shown.findings if f.code == "RUNTIME_ONLY"]
    assert "restarting the tickerplant DROPS the registration" in warned
    assert "stop pb_ledger1 (`uqs stop pb_ledger1 --base-port 6000`)" in warned
    assert "then re-apply (`uqs job attachment add pb-uat`)" in warned
    assert "The stack is on uat-box.example" in warned

    out = _run(att, fake, tmp_path, Publisher())
    assert out.verified is not None and out.verified.warnings == [warned]
    verified = next(s for s in out.stages if s.name == "verify")
    assert warned in verified.detail


def test_runtime_only_on_this_machine_says_the_restart_without_the_remote_part(bundle):
    fake, att = FakeStack(6000), _att(bundle, host="localhost")
    shown = plan.build(att, fake, ROOT, facts.Facts(host=HERE))
    (warned,) = [f.message for f in shown.findings if f.code == "RUNTIME_ONLY"]
    assert "must be re-applied" in warned and "The stack is on" not in warned
    assert "stop pb_ledger1 (`uqs stop pb_ledger1 --base-port 6000`)" in warned, (
        "the same instruction as on a remote stack (#2765)"
    )
    assert "then re-apply (`uqs job attachment add pb-uat`)" in warned


# ---------------------------------------------------------------- reach.q itself

_REACH_Q = """\\p 0W
f:value "\\n" sv read0 hsym `$getenv`UQS_REACH_Q;
ask:{[port] -1 "OUT ",f .j.j `host`port`timeout!("localhost";port;2000)};
ask system"p";
ask "J"$getenv`UQS_FREE_PORT;
.servers.USERPASS:`admin:hunter2;
ask system"p";
exit 0
"""


def test_reach_q_opens_and_closes_a_handle_and_never_answers_the_credential(
    q_binary, tmp_path, unused_port
):
    q, env = q_binary
    (tmp_path / "reach.q").write_text(source("reach") + "\n")
    (tmp_path / "run.q").write_text(_REACH_Q)
    run = subprocess.run(
        [q, str(tmp_path / "run.q"), "-q"],
        env={**env, "UQS_REACH_Q": str(tmp_path / "reach.q"), "UQS_FREE_PORT": str(unused_port)},
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60, check=False,
    )  # fmt: skip
    lines = [line[4:] for line in run.stdout.splitlines() if line.startswith("OUT ")]
    assert len(lines) == 3, f"{run.stdout}{run.stderr}"
    itself, closed, credentialed = (json.loads(line) for line in lines)
    assert itself["reached"] is True and itself["error"] == ""
    assert closed["reached"] is False and closed["address"] == f"localhost:{unused_port}"
    assert closed["error"], "q's own reason is passed on"
    assert credentialed["reached"] is True and "hunter2" not in lines[2]


# ------------------------------------------- a publisher that never answers (#1684)


@pytest.fixture
def silent_port() -> Iterator[int]:
    """A port that accepts every connection and never sends a byte: a q stuck in
    its startup script, whose port the OS already accepts on."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.bind(("127.0.0.1", 0))
    srv.listen(8)
    held: list[socket.socket] = []

    def accept() -> None:
        while True:
            try:
                held.append(srv.accept()[0])
            except OSError:
                return

    threading.Thread(target=accept, daemon=True).start()
    try:
        yield srv.getsockname()[1]
    finally:
        srv.close()
        for conn in held:
            conn.close()


def _local(att: Attachment, discovery_port: int) -> Attachment:
    """The stack's discovery at `discovery_port` on this machine, so a real q can open it."""
    return replace(
        att, stack=replace(att.stack, discovery_host="127.0.0.1", discovery_port=discovery_port)
    )


def test_a_publisher_that_never_answers_is_said_as_unresponsive_within_the_bound(
    bundle, silent_port
):
    att = _local(_att(bundle), silent_port)
    t = time.monotonic()
    found = reach.outbound(att, KolaIpc("admin", "admin"), silent_port, None)
    took = time.monotonic() - t
    assert found is not None and found.code == reach.UNRESPONSIVE, found
    assert reach.ANSWER_S <= took < reach.ANSWER_S + 2, took
    assert f"localhost:{silent_port}" in found.message and "did not answer" in found.message
    assert found.code not in (reach.OUTBOUND, reach.CODE), "not said as a network path"


def test_after_start_on_a_publisher_that_never_answers_ends_with_that_finding(bundle, silent_port):
    att = _local(_att(bundle), silent_port)
    pub = Publisher()
    pub.start(att)
    t = time.monotonic()
    found = reach.after_start(att, KolaIpc("admin", "admin"), silent_port, pub, wait_s=0)
    assert time.monotonic() - t < reach.ANSWER_S + 2
    assert found is not None and found.code == reach.UNRESPONSIVE


def test_a_responsive_publisher_still_reaches_the_stack(bundle, start_q, tmp_path):
    boot = tmp_path / "pub.q"
    boot.write_text("")
    with start_q(str(boot)) as port:
        # one q is both the publisher and the discovery it opens: q can hopen itself
        att = _local(_att(bundle), port)
        t = time.monotonic()
        found = reach.outbound(att, KolaIpc("admin", "admin"), port, None)
        assert found is None, found
        assert time.monotonic() - t < reach.ANSWER_S


def test_bounded_passes_on_an_answer_and_an_error_unchanged():
    class Answers:
        def call(self, endpoint, op, request):
            if op == "boom":
                raise IpcError(endpoint, op, "q error: type")
            return {"echo": request}

    ep = Endpoint("p", "localhost", 1, local=True)
    bounded = Bounded(Answers(), 1.0)
    assert bounded.call(ep, "reach", {"a": 1}) == {"echo": {"a": 1}}
    with pytest.raises(IpcError, match="q error: type") as err:
        bounded.call(ep, "boom", {})
    assert not err.value.unresponsive


@pytest.mark.parametrize(("timeout_ms", "seconds"), [(3000, 3), (8000, 8), (1500, 2), (200, 1)])
def test_kola_is_given_the_timeout_in_seconds_its_own_unit(monkeypatch, timeout_ms, seconds):
    """`timeout_ms` is milliseconds and kola's `timeout` is seconds: a probe
    meant to give up after 3 s was allowed 3000 s (#2877). A part second is
    rounded up, never down to kola's 0, which waits forever."""
    import sys
    import types

    given: list = []

    class Q:
        def __init__(self, *a, timeout=0, **k):
            given.append(timeout)

        def sync(self, *_a):
            return '{"ok": true}'

        def disconnect(self):
            pass

    monkeypatch.setitem(sys.modules, "kola", types.SimpleNamespace(Q=Q))
    KolaIpc("u", "p", timeout_ms=timeout_ms).call(
        Endpoint("rdb1", "127.0.0.1", 5000), "writer_state", {}
    )
    assert given == [seconds]


def test_kola_is_given_the_ipv4_address_of_a_name_that_resolves_to_ipv6_first(monkeypatch):
    """Discovery lists every process under the machine's own name, which
    resolves to ::1 first, and kola with a timeout tries only that address:
    every process came back unreachable on a stack that was up (M04)."""
    import sys
    import types

    from uqs.attach import remote

    hosts: list = []

    class Q:
        def __init__(self, host, *a, **k):
            hosts.append(host)

        def sync(self, *_a):
            return '{"ok": true}'

        def disconnect(self):
            pass

    def resolve(host, port, family=0, *a):
        if family == 0:
            return [(0, 0, 0, "", ("::1", port)), (0, 0, 0, "", ("127.0.0.1", port))]
        return [(0, 0, 0, "", ("127.0.0.1", port))]

    monkeypatch.setitem(sys.modules, "kola", types.SimpleNamespace(Q=Q))
    monkeypatch.setattr(remote.socket, "getaddrinfo", resolve)
    KolaIpc("u", "p").call(Endpoint("rdb1", "this-mac.local", 5000), "writer_state", {})
    assert hosts == ["127.0.0.1"]


def test_attachment_calls_end_on_a_process_that_never_answers(bundle, silent_port, monkeypatch):
    """kola's timeout bounds the connect, not the answer: attach, detach, backfill
    and HDB scoping waited forever on a process that accepted and never answered.
    Every call through `service.ipc_for` now ends within its bound."""
    monkeypatch.setattr(service, "ANSWER_S", 1.0)
    ipc = service.ipc_for(_att(bundle))
    ep = Endpoint("rdb", "127.0.0.1", silent_port, local=True)
    t = time.monotonic()
    with pytest.raises(IpcError, match="did not answer within 1s") as err:
        ipc.call(ep, "writer_state", {})
    assert err.value.unresponsive
    assert time.monotonic() - t < 3


def test_a_reload_is_allowed_its_longer_bound_and_others_are_not():
    class Slow:
        def call(self, endpoint, op, request):
            time.sleep(0.3)
            return {"op": op}

    ep = Endpoint("hdb", "localhost", 1, local=True)
    bounded = Bounded(Slow(), 0.1, {"hdb_reload": 2.0})
    assert bounded.call(ep, "hdb_reload", {}) == {"op": "hdb_reload"}
    with pytest.raises(IpcError, match="within 0.1s"):
        bounded.call(ep, "probe", {})


def test_the_live_check_and_the_attach_workflow_both_bound_their_calls(bundle):
    from uqs.attach import live

    att = _att(bundle)
    ipc = service.ipc_for(att)
    assert isinstance(ipc, Bounded) and ipc.slow == service.SLOW_S
    assert isinstance(live.ipc_for(att), Bounded)
