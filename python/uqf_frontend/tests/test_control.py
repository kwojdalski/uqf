"""Tests for the write surface - the /control/* routes.

EVERY OTHER ROUTE IN THIS PACKAGE READS. These four families change
something, on a deployment whose access control is documented as "one shared
credential" and whose identity is a header anyone can set.
That posture is defensible while everything is a read. It is not defensible
for "stop the fleet", so the whole surface is off unless
UQF_FRONTEND_ENABLE_WRITES says otherwise.

The first group of tests is therefore the most important one in the file:
each route, called with writes off, must refuse - and refuse in a way that
tells the operator which of the two possible causes applies, since "you may
not" and "nobody may, here, yet" have different next steps.

Nothing here starts a process. `control` reaches the orchestrator through
lazily-imported functions, and each test patches the one it exercises.
"""

from __future__ import annotations

import subprocess
from dataclasses import dataclass
from typing import Any

import pytest
from fastapi.testclient import TestClient

from uqf_frontend import control
from uqf_frontend.app import create_app
from uqf_frontend.config import Settings
from uqf_frontend.errors import ValidationFailed
from uqf_frontend.gateway import FakeGateway

#: The real lock, before conftest's autouse fixture stands it in.
REAL_HOLDING = control._holding


@dataclass
class FakeCompleted:
    returncode: int = 0
    stdout: str = "done"


#: The write token the writeable app is started with. TestClient sends
#: `Host: testserver`, so the fixture allows that host too.
TOKEN = "s3cret-write-token"


def _writes_on(**kw) -> Settings:
    return Settings(
        max_rows=5000,
        enable_writes=True,
        write_token=TOKEN,
        allowed_hosts=("localhost", "testserver"),
        **kw,
    )


@pytest.fixture
def writeable(gw: FakeGateway) -> TestClient:
    """A client with writes switched ON and the token sent, for the behaviour tests."""
    return TestClient(
        create_app(gateway=gw, settings=_writes_on()),
        headers={"Authorization": f"Bearer {TOKEN}"},
    )


# ------------------------------------------------- the write token and the host (#631)


def test_writes_on_without_a_token_refuses_to_start(gw):
    """Writes on and no token is writes open to anyone who reaches the port."""
    with pytest.raises(ValueError, match="UQF_FRONTEND_WRITE_TOKEN is unset"):
        create_app(gateway=gw, settings=Settings(enable_writes=True))


@pytest.mark.parametrize(
    "authorization",
    [None, "Bearer", "Bearer wrong", f"Basic {TOKEN}", f"Bearer {TOKEN}x"],
)
def test_a_control_action_without_the_token_is_a_401(gw, authorization):
    headers = {} if authorization is None else {"Authorization": authorization}
    c = TestClient(create_app(gateway=gw, settings=_writes_on()), headers=headers)
    r = c.post("/control/lifecycle/start", json={"procs": "rdb1"})
    assert r.status_code == 401, r.text
    assert r.headers["www-authenticate"] == "Bearer"
    assert TOKEN not in r.text, "a refusal must never echo the secret"


def test_reads_and_the_control_status_need_no_token(gw):
    """The UI asks /control whether to draw controls at all, before it has
    any token to send."""
    c = TestClient(create_app(gateway=gw, settings=_writes_on()))
    assert c.get("/health").status_code != 401
    assert c.get("/control").status_code == 200


def test_a_host_this_api_was_not_told_it_is_is_refused_while_writes_are_on(gw):
    """DNS rebinding: evil.example resolved to 127.0.0.1 reaches this server
    from a browser on the same machine, carrying `Host: evil.example`."""
    c = TestClient(
        create_app(gateway=gw, settings=_writes_on()),
        headers={"Authorization": f"Bearer {TOKEN}", "Host": "evil.example"},
    )
    for r in (c.get("/control"), c.post("/control/lifecycle/start", json={"procs": "rdb1"})):
        assert r.status_code == 403, r.text
        assert "evil.example" in r.json()["detail"]


def test_an_allowed_host_matches_with_or_without_its_port(gw):
    settings = Settings(enable_writes=True, write_token=TOKEN, allowed_hosts=("localhost", "::1"))
    app = create_app(gateway=gw, settings=settings)
    for host in ("localhost", "localhost:8000", "LOCALHOST:8000", "[::1]:8000"):
        r = TestClient(app, headers={"Host": host}).get("/control")
        assert r.status_code == 200, (host, r.text)


@pytest.mark.parametrize("path", ["/control/processes/rdb1/config", "/services/box/files"])
def test_a_root_path_prefix_does_not_take_a_route_out_of_the_token_check(gw, path):
    """Behind a reverse proxy the API is served under a prefix (`uvicorn
    --root-path /api`). The router strips it; the token check must judge the
    same path the router routes, or every control action and ssh operation
    runs without the token (#2018)."""
    c = TestClient(create_app(gateway=gw, settings=_writes_on()), root_path="/api")
    r = (
        c.put(f"/api{path}", json={"field": "extras", "value": "v"})
        if "control" in path
        else c.get(f"/api{path}")
    )
    assert r.status_code == 401, r.text
    assert r.json()["error"] == "WriteTokenRequired"
    assert gw.calls == [], "the handler must not have run"


def test_with_writes_off_the_host_check_still_guards_reads(gw):
    """A read-only deployment still serves desk tables, query text and the
    audit log: a page that rebinds its name to 127.0.0.1 must not read them
    (#3344). No token is asked for, but the Host is checked."""
    app = create_app(gateway=gw, settings=Settings())
    rebound = TestClient(app, headers={"Host": "evil.example"})
    for r in (
        rebound.get("/control"),
        rebound.post("/query", json={"table": "trades"}),
        rebound.get("/activity"),
    ):
        assert r.status_code == 403, r.text
        assert r.json()["error"] == "HostNotAllowed"
        assert "evil.example" in r.json()["detail"]
    assert TestClient(app, headers={"Host": "localhost:8000"}).get("/control").status_code == 200


# ------------------------------------------------- off by default, loudly


@pytest.mark.parametrize(
    ("method", "path", "body"),
    [
        ("post", "/control/lifecycle/start", {"procs": "all"}),
        ("post", "/control/lifecycle/stop", {"procs": "rdb1", "confirmed": True}),
        ("post", "/control/lifecycle/restart", {"procs": "all", "confirmed": True}),
        ("put", "/control/processes/rdb1/config", {"field": "startwithall", "value": "1"}),
        (
            "post",
            "/control/backfill",
            {
                "worker": "demo_deals_backfill",
                "source_version": "v1",
                "range_from": "2026-09-11T00:00:00Z",
                "range_to": "2026-09-12T00:00:00Z",
            },
        ),
    ],
)
def test_every_control_route_is_refused_by_default(client, method, path, body):
    """The security property. A fresh deployment cannot be made to change
    anything by anyone who can reach the port."""
    resp = getattr(client, method)(path, json=body)
    assert resp.status_code == 403


def test_the_refusal_names_the_variable_that_would_enable_it(client):
    """ "Forbidden" alone sends an operator to check the policy. The cause
    here is different - nobody may, anywhere, yet - and the fix is a server
    setting, so the message says which."""
    resp = client.post("/control/lifecycle/start", json={"procs": "all"})
    assert "UQF_FRONTEND_ENABLE_WRITES" in resp.json()["detail"]


def test_a_read_route_is_unaffected_by_the_switch(client):
    """The switch must gate writes and nothing else - a kill switch that
    also broke the dashboard would be turned on to make the dashboard work."""
    assert client.get("/health").status_code == 200


def test_the_control_status_route_works_with_writes_off(client):
    """A UI needs to know whether to render controls. Discovering that by
    provoking a 403 on a real action means, for a lifecycle route, having
    already stopped the fleet."""
    body = client.get("/control").json()
    assert body["writes_enabled"] is False
    assert body["settable_fields"] == []


def test_the_control_status_route_lists_fields_when_enabled(writeable, monkeypatch):
    _patch_core(monkeypatch, list_process_choices=lambda paths: [])
    body = writeable.get("/control").json()
    assert body["writes_enabled"] is True
    assert "startwithall" in body["settable_fields"]
    assert body["lifecycle_actions"] == ["start", "stop", "restart"]


def test_the_control_status_route_lists_the_processes_a_selector_may_name(writeable, monkeypatch):
    """A picker over a closed list, like settable_fields: the rows are the
    orchestrator's own effective process.csv, so what the UI offers and what
    `start all` acts on cannot differ. startwithall arrives as the string
    process.csv carries and leaves as a boolean."""
    _patch_core(
        monkeypatch,
        list_process_choices=lambda paths: [
            {"procname": "rdb1", "proctype": "rdb", "startwithall": "1"},
            {"procname": "cross1", "proctype": "metrics", "startwithall": "0"},
        ],
    )
    body = writeable.get("/control").json()
    assert body["processes"] == [
        {"process": "rdb1", "proctype": "rdb", "start_with_all": True},
        {"process": "cross1", "proctype": "metrics", "start_with_all": False},
    ]


def test_the_process_list_is_empty_while_writes_are_off(client):
    """Nothing is read from the stack tree for a read-only deployment - the
    same posture as settable_fields."""
    assert client.get("/control").json()["processes"] == []


# ---------------------------------------------------------- lifecycle


def test_start_calls_the_orchestrator_with_the_selector(writeable, monkeypatch):
    seen: dict[str, Any] = {}

    def fake_start(paths, procs, base_port=6050, capture=False, timeout=None):
        seen.update(procs=procs, base_port=base_port, capture=capture, timeout=timeout)
        return FakeCompleted()

    _patch_core(monkeypatch, start=fake_start)
    resp = writeable.post("/control/lifecycle/start", json={"procs": "rdb1 hdb1"})
    assert resp.status_code == 200
    assert seen["procs"] == "rdb1 hdb1", "the selector passes through unreinterpreted"
    assert seen["capture"] is True, "an HTTP caller cannot read the server's stdout"
    # what the look before left of the budget (FRONTPY-12): here it took ~0 s
    assert seen["timeout"] == pytest.approx(Settings().lifecycle_timeout, abs=1), (
        "a lifecycle call is bounded just inside the browser's wait (#1370)"
    )
    assert seen["timeout"] <= Settings().lifecycle_timeout


@pytest.mark.parametrize("action", ["start", "stop", "restart"])
def test_each_lifecycle_verb_reaches_its_own_function(writeable, monkeypatch, action):
    called: list[str] = []
    _patch_core(
        monkeypatch,
        start=lambda *a, **k: called.append("start") or FakeCompleted(),
        stop=lambda *a, **k: called.append("stop") or FakeCompleted(),
        restart=lambda *a, **k: called.append("restart") or FakeCompleted(),
    )
    writeable.post(f"/control/lifecycle/{action}", json={"procs": "all", "confirmed": True})
    assert called == [action]


def test_a_nonzero_exit_is_reported_rather_than_swallowed(writeable, monkeypatch):
    """torq.sh distinguishes "nothing to do" from "failed". Collapsing that
    into ok/not-ok loses the thing an operator acts on, so the exit code is
    carried through."""
    _patch_core(monkeypatch, start=lambda *a, **k: FakeCompleted(returncode=3, stdout="boom"))
    body = writeable.post("/control/lifecycle/start", json={"procs": "all"}).json()
    assert body["exit_code"] == 3
    assert body["ok"] is False
    assert "boom" in body["output"]


def test_a_lifecycle_request_with_a_blank_selector_is_refused(writeable, monkeypatch):
    """A whitespace-only `procs` selected nothing, torq.sh exited 0, and the API said success."""
    called: list[str] = []
    _patch_core(monkeypatch, start=lambda *a, **k: called.append("start") or FakeCompleted())
    resp = writeable.post("/control/lifecycle/start", json={"procs": "   "})
    assert resp.status_code == 422, resp.text
    assert called == []


@pytest.mark.parametrize("body", [{}, {"selector": "rdb1"}])
def test_a_lifecycle_request_without_procs_is_refused_not_read_as_all(writeable, monkeypatch, body):
    """#1361: `procs` used to default to "all", so a body without it - a field
    renamed on the browser's side - stopped the whole fleet. Now it is a 422
    and nothing runs."""
    called: list[str] = []
    _patch_core(monkeypatch, stop=lambda *a, **k: called.append("stop") or FakeCompleted())
    resp = writeable.post("/control/lifecycle/stop", json=body)
    assert resp.status_code == 422, resp.text
    assert called == []
    locs = [tuple(e["loc"]) for e in resp.json()["errors"]]
    assert ("body", "procs") in locs, "the refusal names the missing field"


@pytest.mark.parametrize(
    ("method", "path", "body"),
    [
        ("post", "/control/lifecycle/stop", {"procs": "rdb1", "confirmed": True}),
        ("put", "/control/processes/rdb1/config", {"field": "startwithall", "value": "1"}),
        (
            "post",
            "/control/backfill",
            {
                "worker": "demo_deals_backfill",
                "source_version": "v1",
                "range_from": "2026-09-11T00:00:00Z",
                "range_to": "2026-09-12T00:00:00Z",
            },
        ),
    ],
)
def test_a_control_request_with_an_unknown_key_is_refused(
    writeable, monkeypatch, method, path, body
):
    """#1361: a stale field is a 422, not ignored in favour of a default."""
    called: list[str] = []
    _patch_core(monkeypatch, stop=lambda *a, **k: called.append("stop") or FakeCompleted())
    resp = getattr(writeable, method)(path, json={**body, "stale": "x"})
    assert resp.status_code == 422, resp.text
    assert called == []
    (error,) = resp.json()["errors"]
    assert error["type"] == "extra_forbidden"
    assert tuple(error["loc"]) == ("body", "stale")


def test_an_unknown_action_is_refused(writeable, monkeypatch):
    _patch_core(monkeypatch, start=lambda *a, **k: FakeCompleted())
    resp = writeable.post("/control/lifecycle/obliterate", json={"procs": "all"})
    assert resp.status_code == 404
    assert resp.json()["error"] == "ActionNotFound"


def test_clean_is_not_reachable(writeable):
    """Deliberately absent. `clean` deletes logs, tplogs, wdb and the copied
    sample data - the one orchestrator verb whose blast radius is DATA, and
    not something to offer to anyone who can reach the port on a deployment
    with a claimed identity. `uqs clean` remains, at a terminal."""
    assert writeable.post("/control/lifecycle/clean", json={"procs": "all"}).status_code == 404
    assert "clean" not in control.LIFECYCLE_ACTIONS


# ------------------------------------- lifecycle against the stack as it is now (#2027)


def _stack_root(tmp_path, base_port: int):
    """A stack root uqs accepts, bootstrapped at *base_port*: its setenv.sh."""
    from uqs import paths as stack_paths

    root = tmp_path / "stack"
    (root / "src" / "etl").mkdir(parents=True)
    (root / "python" / "uqs").mkdir(parents=True)
    paths = stack_paths.paths_for_root(root)
    paths.torqdata.mkdir(parents=True)
    paths.generated_setenv.write_text(f'export KDBBASEPORT="{base_port}"\n')
    return root, paths


def _observed(monkeypatch, *states: dict[str, list[int]]) -> list[int]:
    """Answer the process table with *states* in turn - before the action,
    then each look after it - the last repeating. Returns the base ports asked."""
    asked: list[int] = []
    queue = list(states)

    def observe(paths, base_port, timeout=None):
        asked.append(base_port)
        return queue.pop(0) if len(queue) > 1 else queue[0]

    monkeypatch.setattr(control, "_observe", observe)
    monkeypatch.setattr(control, "VERIFY_POLL_SECONDS", 0)
    return asked


def test_a_stop_after_a_base_port_change_runs_at_the_new_base_port(tmp_path, monkeypatch):
    """`uqs restart all --base-port 7050` under a running frontend: its Stop
    used to run torq.sh at 6050, which found nothing, exited 0 - and the API
    said ok while rdb1 kept running at 7050."""
    from uqs.stack import runtime

    root, paths = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root, base_port=6050)
    paths.generated_setenv.write_text('export KDBBASEPORT="7050"\n')
    seen: dict[str, Any] = {}

    def stop(p, procs, base_port=None, **k):
        seen.update(bp=base_port)
        return FakeCompleted()

    monkeypatch.setattr(runtime, "stop", stop)
    asked = _observed(monkeypatch, {"rdb1": [41]}, {"rdb1": []})
    result = control.lifecycle(settings, "stop", "rdb1")
    assert seen["bp"] == 7050
    assert set(asked) == {7050}
    assert result.ok


def test_torq_sh_finding_nothing_to_stop_is_not_success_when_the_process_was_up(
    tmp_path, monkeypatch
):
    """torq.sh prints "not currently running" and exits 0 when it looked in
    the wrong place. The process was up a moment before: that is a failure."""
    from uqs.stack import runtime

    root, _ = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root)
    monkeypatch.setattr(
        runtime,
        "stop",
        lambda *a, **k: FakeCompleted(stdout="10:00:00 | rdb1 is not currently running"),
    )
    _observed(monkeypatch, {"rdb1": [41]})
    result = control.lifecycle(settings, "stop", "rdb1")
    assert result.exit_code == 0
    assert not result.ok
    assert "rdb1 was running" in result.output


def test_a_stop_that_leaves_the_process_running_is_not_success(tmp_path, monkeypatch):
    from uqs.stack import runtime

    root, _ = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root)
    shutting = FakeCompleted(stdout="Shutting down rdb1...")
    monkeypatch.setattr(runtime, "stop", lambda *a, **k: shutting)
    monkeypatch.setattr(control, "VERIFY_SECONDS", 0)
    _observed(monkeypatch, {"rdb1": [41]})
    result = control.lifecycle(settings, "stop", "rdb1")
    assert not result.ok
    assert "rdb1 is still running" in result.output


def test_a_stop_of_all_checks_a_process_started_by_name_is_down_too(tmp_path, monkeypatch):
    """`all` stops every process of the stack that is up, a startwithall=0 one
    started by name included (#3033), so the look after holds it to that."""
    from uqs.stack import runtime

    root, _ = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root)
    monkeypatch.setattr(runtime, "stop", lambda *a, **k: FakeCompleted(stdout="stopped"))
    monkeypatch.setattr(control, "_targets", lambda _paths, _procs: ["rdb1"])
    monkeypatch.setattr(control, "VERIFY_SECONDS", 0)
    _observed(
        monkeypatch, {"rdb1": [41], "crypto_book_1s1": [42]}, {"rdb1": [], "crypto_book_1s1": [42]}
    )
    result = control.lifecycle(settings, "stop", "all")
    assert not result.ok
    assert "crypto_book_1s1 is still running" in result.output

    _observed(
        monkeypatch, {"rdb1": [41], "crypto_book_1s1": [42]}, {"rdb1": [], "crypto_book_1s1": []}
    )
    assert control.lifecycle(settings, "stop", "all").ok


@pytest.mark.parametrize("action", ["start", "restart"])
def test_a_start_is_success_only_once_the_process_is_up(tmp_path, monkeypatch, action):
    from uqs.stack import runtime

    root, _ = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root)
    monkeypatch.setattr(runtime, action, lambda *a, **k: FakeCompleted(stdout="Starting rdb1..."))
    _observed(monkeypatch, {"rdb1": []}, {"rdb1": []}, {"rdb1": [42]})
    assert control.lifecycle(settings, action, "rdb1").ok

    monkeypatch.setattr(control, "VERIFY_SECONDS", 0)
    _observed(monkeypatch, {"rdb1": []})
    result = control.lifecycle(settings, action, "rdb1")
    assert not result.ok
    assert "rdb1 is not running" in result.output


def test_a_restart_that_leaves_the_same_process_running_is_not_success(tmp_path, monkeypatch):
    """torq.sh can exit 0 from a restart that restarted nothing ("already
    running"); the old pid still up is the old process, not a new one, and
    used to pass the look after (FRONTPY-2)."""
    from uqs.stack import runtime

    root, _ = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root)
    monkeypatch.setattr(
        runtime, "restart", lambda *a, **k: FakeCompleted(stdout="rdb1 is already running")
    )
    monkeypatch.setattr(control, "VERIFY_SECONDS", 0.05)
    _observed(monkeypatch, {"rdb1": [41]})
    result = control.lifecycle(settings, "restart", "rdb1")
    assert not result.ok
    assert "rdb1 is still the process it was before (pid 41)" in result.output

    _observed(monkeypatch, {"rdb1": [41]}, {"rdb1": [41]}, {"rdb1": [57]})
    assert control.lifecycle(settings, "restart", "rdb1").ok


def test_a_restart_whose_stop_uqs_already_did_is_judged_by_the_new_pid(tmp_path, monkeypatch):
    """uqs stops the process, then torq.sh's restart prints "is not currently
    running" for it and starts it again: the restart worked, and that line was
    read as "nothing was stopped" (L07)."""
    from uqs.stack import runtime

    root, _ = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root)
    out = (
        "Restarting rdb1 ...\n10:00:00 | rdb1 is not currently running\n10:00:00 | Starting rdb1..."
    )
    monkeypatch.setattr(runtime, "restart", lambda *a, **k: FakeCompleted(stdout=out))
    monkeypatch.setattr(control, "VERIFY_SECONDS", 0.05)
    _observed(monkeypatch, {"rdb1": [41]}, {"rdb1": [57]})
    result = control.lifecycle(settings, "restart", "rdb1")
    assert result.ok, result.output


def test_a_lifecycle_action_shares_one_budget_across_its_steps(tmp_path, monkeypatch):
    """The look before, torq.sh and the look after share lifecycle_timeout:
    torq.sh is given what the look before left, and no look is taken past the
    deadline - each used to get its own allowance, so the action outlasted
    the browser's wait (FRONTPY-12)."""
    from uqs.stack import runtime

    root, _ = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root, timeout=1)
    clock = [1000.0]
    monkeypatch.setattr(control.time, "monotonic", lambda: clock[0])
    monkeypatch.setattr(control.time, "sleep", lambda s: clock.__setitem__(0, clock[0] + s))
    looks: list[float] = []

    def observe(paths, base_port, timeout=None):
        looks.append(clock[0])
        clock[0] += 3  # each look at the process table takes 3 s
        return {"rdb1": []}

    given: dict[str, float] = {}

    def start(paths, procs, timeout: float, **kw):
        given["timeout"] = timeout
        clock[0] += timeout  # torq.sh uses all it is given
        return FakeCompleted()

    monkeypatch.setattr(control, "_observe", observe)
    monkeypatch.setattr(runtime, "start", start)
    result = control.lifecycle(settings, "start", "rdb1")
    budget = settings.lifecycle_timeout
    assert given["timeout"] == pytest.approx(budget - 3)
    assert all(t < 1000.0 + budget for t in looks), looks
    assert not result.ok
    assert "was not verified: its time budget ran out" in result.output


def test_a_lifecycle_refusal_names_no_command_line_flag(writeable, monkeypatch):
    """uqs words a torq.sh timeout for its command line ("raise --timeout");
    the browser has no such flag, so the API names the setting that bounds
    it (ERRMSG-16)."""
    from uqs.paths import UqsError

    def slow(*a, **k):
        raise UqsError(
            "torq.sh start rdb1 did not finish within 40s. It is still bootstrapping, "
            "or a process it queries is not answering - raise --timeout if the stack "
            "is simply slow to start"
        )

    _patch_core(monkeypatch, start=slow)
    resp = writeable.post("/control/lifecycle/start", json={"procs": "rdb1"})
    assert resp.status_code == 422, resp.text
    detail = resp.json()["detail"]
    assert "--timeout" not in detail
    assert "raise UQF_FRONTEND_TIMEOUT_SECONDS on the server" in detail


def test_a_process_this_host_cannot_see_is_not_judged(tmp_path, monkeypatch):
    """A process.csv row on another host has no local pid to look for:
    torq.sh's exit code is all there is, as before."""
    from uqs.stack import runtime

    root, _ = _stack_root(tmp_path, 6050)
    settings = Settings(enable_writes=True, write_token=TOKEN, stack_root=root)
    monkeypatch.setattr(runtime, "start", lambda *a, **k: FakeCompleted())
    _observed(monkeypatch, {})
    assert control.lifecycle(settings, "start", "remote1").ok


def test_a_lifecycle_action_while_another_holds_the_stack_is_a_409(tmp_path, monkeypatch, gw):
    """Two tabs, or a tab and a terminal: the second is refused rather than
    queued behind the first, and runs nothing (#2028)."""
    import threading

    from uqs.stack import generated, runtime

    root, paths = _stack_root(tmp_path, 6050)
    monkeypatch.setattr(control, "_holding", REAL_HOLDING)
    monkeypatch.setattr(runtime, "stop", lambda *a, **k: pytest.fail("ran torq.sh"))
    _observed(monkeypatch, {})
    client = TestClient(
        create_app(gateway=gw, settings=_writes_on(stack_root=root)),
        headers={"Authorization": f"Bearer {TOKEN}"},
    )
    taken, release = threading.Event(), threading.Event()

    def hold() -> None:
        with generated.lifecycle_lock(paths):
            taken.set()
            release.wait(10)

    holder = threading.Thread(target=hold)
    holder.start()
    try:
        assert taken.wait(10)
        resp = client.post("/control/lifecycle/stop", json={"procs": "rdb1", "confirmed": True})
    finally:
        release.set()
        holder.join()
    assert resp.status_code == 409
    assert "another start, stop or restart" in resp.json()["detail"]


# ------------------------------------------------------ process config


def test_setting_a_field_returns_the_effective_row(writeable, monkeypatch):
    """The row, not an acknowledgement: what the process will start with is
    the interesting part, and a caller who must ask again often will not."""
    written: dict[str, Any] = {}
    _patch_core(
        monkeypatch,
        set_process_config=lambda p, n, f, v, dry_run=False: (
            None if dry_run else written.update(proc=n, field=f, value=v)
        ),
        get_process_config=lambda p, n, base_port=6050: {"procname": n, "startwithall": "1"},
    )
    body = writeable.put(
        "/control/processes/rdb1/config", json={"field": "startwithall", "value": "1"}
    ).json()
    assert written == {"proc": "rdb1", "field": "startwithall", "value": "1"}
    assert body["config"]["startwithall"] == "1"


@pytest.mark.parametrize("field", ["nope", "taskset_no"])
def test_a_field_off_the_http_allowlist_is_refused_before_the_orchestrator(
    writeable, monkeypatch, field
):
    """An unknown column, and a site column `UQS_PROCESS_FIELDS` declares
    (which uqs itself would accept), are both off the allowlist (FRONT3-4):
    refused by name, with the orchestrator never reached."""
    called: list[Any] = []
    _patch_core(
        monkeypatch,
        list_process_names=lambda p: ["rdb1"],
        set_process_config=lambda *a, **k: called.append(a),
    )
    resp = writeable.put("/control/processes/rdb1/config", json={"field": field, "value": "1"})
    assert resp.status_code == 422
    assert f"{field!r} cannot be set over HTTP" in resp.json()["detail"]
    assert called == []


@pytest.mark.parametrize("field", ["qcmd", "host", "load", "extras", "U", "proctype", "procname"])
def test_a_field_that_chooses_what_or_where_the_stack_runs_is_refused(
    writeable, monkeypatch, field
):
    """#1658: torq.sh evals `$qcmd ...` on the next start, so a qcmd made only
    of whitelisted characters still names the program the host runs, and the
    same token can start it. `load` names the script it runs, `extras` can add
    TorQ's `-load`, `U` the access list, `proctype`/`procname` the code and
    config TorQ loads - the old denylist let all of those through (FRONT3-4).
    HTTP refuses them before the orchestrator is reached; `uqs config set` on
    the host still may."""
    written: list[Any] = []
    _patch_core(
        monkeypatch,
        list_process_names=lambda p: ["rdb1"],
        _write_overrides=lambda p, o: written.append(o),
    )
    resp = writeable.put(
        "/control/processes/rdb1/config", json={"field": field, "value": "touch x"}
    )
    assert resp.status_code == 422, resp.text
    assert f"{field!r} cannot be set over HTTP" in resp.json()["detail"]
    assert "uqs config set" in resp.json()["detail"]
    assert written == []


def test_the_fields_offered_over_http_are_the_allowlist(writeable, monkeypatch):
    """An allowlist (FRONT3-4): only fields whose values uqs holds to a numeric
    domain, so a column added to process.csv is not settable over HTTP until
    someone decides it is safe."""
    _patch_core(monkeypatch, list_process_choices=lambda paths: [])
    fields = writeable.get("/control").json()["settable_fields"]
    assert fields == ["T", "g", "localtime", "port", "startwithall", "w"]


def test_a_value_torq_sh_would_split_is_refused_before_it_is_written(writeable, monkeypatch):
    """#777: the write API reaches the same setter, and the same refusal."""
    written: list[Any] = []
    _patch_core(
        monkeypatch,
        list_process_names=lambda p: ["fxfeed1"],
        _write_overrides=lambda p, o: written.append(o),
    )
    resp = writeable.put(
        "/control/processes/fxfeed1/config",
        json={"field": "port", "value": "-pairs EURUSD,USDJPY"},
    )
    assert resp.status_code == 422
    assert "contains a comma, quote or newline" in resp.json()["detail"]
    assert written == []


@pytest.mark.parametrize("ch", "#*?[]~{}!")
def test_a_value_torq_sh_s_eval_would_act_on_is_refused_before_it_is_written(
    writeable, monkeypatch, ch
):
    """#1252: the write API reaches the same setter, and the same refusal,
    naming the character."""
    written: list[Any] = []
    _patch_core(
        monkeypatch,
        list_process_names=lambda p: ["fxfeed1"],
        _write_overrides=lambda p, o: written.append(o),
    )
    resp = writeable.put(
        "/control/processes/fxfeed1/config", json={"field": "port", "value": f"-note a{ch}b"}
    )
    assert resp.status_code == 422
    assert f"shell metacharacters {ch!r}" in resp.json()["detail"]
    assert written == []


# ------------------------------------------------------- worker config


@pytest.mark.parametrize("path", ["/control/worker/config", "/control/worker-config"])
def test_the_worker_config_route_is_gone_and_says_why(writeable, gw, path):
    """It sent `.qetl.cfg.set_override` to the rdb, which never loads
    `.qetl.cfg` - the only tiers the gateway routes to are the rdb and the
    hdb, and neither holds worker config (#3185). 410, naming the reason,
    and nothing is sent to q."""
    r = writeable.put(path, json={"key": "dry_run", "value": "true"})
    assert r.status_code == 410, r.text
    assert r.json()["error"] == "Gone"
    assert "no process the gateway can address loads `.qetl.cfg`" in r.json()["detail"]
    assert gw.calls == [] and gw.routed == []


# ----------------------------------------------------------- backfill


def _backfill_body(**over: Any) -> dict[str, Any]:
    body = {
        "worker": "demo_deals_backfill",
        "source_version": "v1",
        "range_from": "2026-09-11T00:00:00Z",
        "range_to": "2026-09-12T00:00:00Z",
    }
    body.update(over)
    return body


def test_a_backfill_is_started_through_torq_sh_as_uqs_backfill_starts_it(writeable, monkeypatch):
    """Through TorQ's launcher, not `q torq_backfill.q` run bare: that died at
    once on `.proc.procname`, with its output sent to /dev/null, while this
    endpoint answered 200 with the pid of a process already gone. Patched at
    the torq.sh boundary - the one `uqs job backfill`'s own tests patch - so the
    command asserted here is the command that runs."""
    seen = _patch_torq_sh(monkeypatch)
    r = writeable.post("/control/backfill", json=_backfill_body())

    assert r.status_code == 200, r.text
    body = r.json()
    assert body["process"] == "deals_backfill1", "the process to `uqs logs`"
    assert body["status_path"] == "/ops/backfill"
    args = seen["args"]
    assert args[:3] == ["start", "deals_backfill1", "-extras"], (
        "torq.sh start <procname> -extras ..."
    )


@pytest.mark.parametrize("field", ["range_from", "range_to"])
@pytest.mark.parametrize("bound", ["1600-01-01T00:00:00Z", "2300-01-01T00:00:00Z"])
def test_a_bound_q_cannot_hold_is_refused_not_started(writeable, monkeypatch, field, bound):
    """ "P"$ reads such a year as null, and only the worker's log said why (#2951)."""
    seen = _patch_torq_sh(monkeypatch)
    r = writeable.post("/control/backfill", json=_backfill_body(**{field: bound}))
    assert r.status_code == 422 or r.status_code == 400, r.text
    assert field in r.text and "a timestamp can hold in q" in r.text
    assert "args" not in seen, "nothing was started"


def test_the_range_reaches_the_process_as_flags_with_q_timestamps(writeable, monkeypatch):
    """`scripts/processes/torq_backfill.q` reads -worker, -version, -from and -to
    off its command line, and parses the bounds with "P"$, which wants
    2026.09.11D00:00:00 rather than ISO-8601. Converting here keeps the HTTP
    surface ISO like every other timestamp it takes."""
    seen = _patch_torq_sh(monkeypatch)
    r = writeable.post("/control/backfill", json=_backfill_body())
    assert r.status_code == 200, r.text

    extras = seen["args"][3:]
    flags = dict(zip(extras[0::2], extras[1::2], strict=True))
    assert flags["-worker"] == "demo_deals_backfill"
    assert flags["-version"] == "v1"
    assert flags["-from"].startswith("2026.09.11D00:00:00")
    assert flags["-to"].startswith("2026.09.12D00:00:00")


def test_a_backfill_of_a_worker_already_running_is_refused(writeable, monkeypatch):
    """torq.sh's `start` of a running procname echoes "already running" and
    exits 0: this answered 200 for a range that never ran, where `uqs job
    backfill` refuses (#3344, #2862). Nothing is started."""
    from uqf_frontend import control

    seen = _patch_torq_sh(monkeypatch)
    monkeypatch.setattr(control, "_observe", lambda paths, base_port, timeout=None: {
        "deals_backfill1": [4242]})  # fmt: skip
    r = writeable.post("/control/backfill", json=_backfill_body())
    assert r.status_code == 422, r.text
    assert "deals_backfill1 is already running, so this range would not start" in r.text
    assert seen == {}, "torq.sh was not asked to start it"


def test_a_backfill_of_a_declared_worker_that_is_down_starts(writeable, monkeypatch):
    """alive.instances lists every declared process, [] for one that is down:
    only a worker with a pid is running, so a down one starts."""
    from uqf_frontend import control

    seen = _patch_torq_sh(monkeypatch)
    monkeypatch.setattr(control, "_observe", lambda paths, base_port, timeout=None: {
        "deals_backfill1": [], "rdb1": [7]})  # fmt: skip
    r = writeable.post("/control/backfill", json=_backfill_body())
    assert r.status_code == 200, r.text
    assert seen != {}, "torq.sh was asked to start it"


def test_a_launcher_failure_is_a_502_naming_the_process(writeable, monkeypatch):
    """torq.sh failing is not the caller's fault (422) and must not read as
    started (200)."""
    _patch_torq_sh(monkeypatch, returncode=1)
    r = writeable.post("/control/backfill", json=_backfill_body())
    assert r.status_code == 502, r.text
    assert "uqs logs deals_backfill1" in r.text


def test_a_backfill_refusal_names_no_command_line_flag(writeable, monkeypatch):
    """The PeachQ capability refusal points at `--mode validate`, a flag the
    HTTP backfill does not have; the API says what a backfill started here
    does instead (ERRMSG-16)."""
    from uqs.paths import UqsError
    from uqs.stack import capabilities

    _patch_torq_sh(monkeypatch)

    def refuse(paths, worker, mode=None):
        raise UqsError(
            f"{worker} cannot run on the peachq runtime: q lacks\n  - x: y\n"
            "Nothing was started. `--mode validate` and `plan` open no source; a "
            "PeachQ build that can load shared libraries runs it"
        )

    monkeypatch.setattr(capabilities, "refuse_unsupported", refuse)
    resp = writeable.post("/control/backfill", json=_backfill_body())
    assert resp.status_code == 422, resp.text
    detail = resp.json()["detail"]
    assert "--mode" not in detail
    assert "a backfill started here always runs for real" in detail


def test_a_backfill_value_a_shell_would_interpret_is_refused(writeable, monkeypatch):
    """The flags reach q on a start line, so a value like `v1;rm` is refused
    before any process starts - the same rule `uqs job backfill` applies."""
    _patch_torq_sh(monkeypatch)
    resp = writeable.post("/control/backfill", json=_backfill_body(source_version="v1;rm"))
    assert resp.status_code == 422


@pytest.mark.parametrize("field", ["worker", "source_version", "range_from", "range_to"])
def test_every_backfill_field_is_required(writeable, field):
    """The explicit-range rule at the HTTP surface: a backfill that guessed a range would
    publish the wrong window and record it as covered."""
    resp = writeable.post("/control/backfill", json=_backfill_body(**{field: ""}))
    assert resp.status_code == 422


def test_a_naive_range_bound_is_refused(writeable):
    """Identical reasoning to the coverage endpoint's: a naive timestamp is
    read as the server's local time, and a backfill an hour wide of where the
    caller meant records coverage for the wrong window."""
    resp = writeable.post(
        "/control/backfill", json=_backfill_body(range_from="2026-09-11T00:00:00")
    )
    assert resp.status_code == 422
    assert "needs an explicit timezone offset" in resp.text


def test_a_malformed_range_bound_says_what_it_wanted(writeable):
    resp = writeable.post("/control/backfill", json=_backfill_body(range_to="not-a-date"))
    assert resp.status_code == 422
    assert "is not an ISO-8601 instant" in resp.text


def test_a_range_bound_finer_than_a_microsecond_is_refused_not_truncated(writeable, monkeypatch):
    """`fromisoformat` keeps the first six digits of a nine-digit fraction
    without a word, so `range_to ...123456789Z` started a worker 789 ns short
    of the range the caller sent, and recorded that as covered (#1317). The
    rule `uqs job backfill` applies to its own bounds, applied at this surface."""
    seen = _patch_torq_sh(monkeypatch)
    resp = writeable.post(
        "/control/backfill", json=_backfill_body(range_to="2026-09-12T00:00:00.123456789Z")
    )
    assert resp.status_code == 422, resp.text
    detail = resp.json()["detail"]
    assert "range_to: '2026-09-12T00:00:00.123456789Z' is finer than a microsecond" in detail
    assert "args" not in seen, "refused before any process starts"


def test_a_microsecond_range_bound_reaches_the_process_intact(writeable, monkeypatch):
    seen = _patch_torq_sh(monkeypatch)
    resp = writeable.post(
        "/control/backfill", json=_backfill_body(range_to="2026-09-12T00:00:00.123456Z")
    )
    assert resp.status_code == 200, resp.text
    extras = seen["args"][3:]
    flags = dict(zip(extras[0::2], extras[1::2], strict=True))
    assert flags["-to"] == "2026.09.12D00:00:00.123456000"


# ------------------------------------------------------------- helpers


def _patch_core(monkeypatch, **fns: Any) -> None:
    """Patch orchestrator functions on the module that defines each - where
    `control`, which imports them lazily, looks them up."""
    from uqs import paths as stack_paths
    from uqs.stack import procs, runtime

    for name, fn in fns.items():
        (module,) = [m for m in (runtime, procs) if hasattr(m, name)]
        monkeypatch.setattr(module, name, fn)
    monkeypatch.setattr(stack_paths, "default_paths", lambda: "PATHS")


def _patch_torq_sh(monkeypatch, returncode: int = 0) -> dict[str, Any]:
    """Record what torq.sh would be run with, and answer `returncode`."""
    from uqs import paths as stack_paths
    from uqs.stack import runtime

    seen: dict[str, Any] = {}

    def run(paths, args, base_port=6050, capture=False, timeout=None):
        seen.update(args=list(args), base_port=base_port)
        return subprocess.CompletedProcess(args, returncode, "", "")

    monkeypatch.setattr(stack_paths, "default_paths", lambda: _FakePaths())
    monkeypatch.setattr(runtime, "run_torq_sh", run)
    return seen


@dataclass
class _FakePaths:
    repo_root: Any = "."
    scripts_dir: Any = None

    def __post_init__(self):
        from pathlib import Path

        self.repo_root = Path(".").resolve()
        self.scripts_dir = self.repo_root / "scripts"

    @property
    def runtime_declaration(self):
        """The default runtime: a backfill asks it which interpreter it runs."""
        from uqs.runtimes import DEFAULT_RUNTIME, RUNTIMES

        return RUNTIMES[DEFAULT_RUNTIME]


def test_a_deployed_release_is_accepted_as_the_stack_root(tmp_path):
    """A release ships no lib/ and runs an external TorQ (#773, #796). It holds
    uqs's own root markers, so the frontend accepts it as uqs does - it used to
    refuse it for lacking lib/torq/torq.sh (#802)."""
    from uqs import paths as stack_paths

    for marker in (stack_paths.ETL_DIR, stack_paths.PACKAGE_DIR):
        (tmp_path / marker).mkdir(parents=True)
    assert not (tmp_path / "lib").exists()
    assert control._paths(Settings(stack_root=tmp_path)).repo_root == tmp_path


def test_a_stack_root_without_the_tree_is_refused_naming_what_is_missing(tmp_path):
    with pytest.raises(
        ValidationFailed, match="does not look like the repository: it holds no src/etl"
    ):
        control._paths(Settings(stack_root=tmp_path))


@pytest.mark.parametrize(
    ("method", "path", "said"),
    [
        ("get", "/services/box/files", "a read that reaches a deploy target over ssh"),
        ("post", "/control/lifecycle/start", "a change needs the write token"),
    ],
)
def test_a_token_refusal_names_what_needed_it(gw, method, path, said):
    """Every 401 said "control actions need the write token", a read of a
    target's files included (#3185). It says what this request is."""
    r = getattr(TestClient(create_app(gateway=gw, settings=_writes_on())), method)(path)
    assert r.status_code == 401, r.text
    assert said in r.json()["detail"]
    assert "control actions" not in r.json()["detail"]


def test_the_control_status_names_an_override_uqs_refuses_not_a_500(writeable, monkeypatch):
    """A hand-written process_overrides.csv row uqs refuses made GET /control - the read
    the browser decides from whether to draw controls - a bare 500, while each write
    route names the problem as a 422."""
    from uqs.stack import procs

    monkeypatch.setattr(procs, "_read_overrides", lambda paths: {"rdb1": {"extras": "-p 1; $(x)"}})
    r = writeable.get("/control")
    assert r.status_code == 422, r.text
    assert "shell metacharacters" in r.json()["detail"]
