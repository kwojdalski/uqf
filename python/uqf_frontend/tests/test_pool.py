"""The shared idle-handle pool and the fleet's use of it, with fakes and no q (#3587)."""

from __future__ import annotations

import gc
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from typing import Any

from uqf_frontend import gateway
from uqf_frontend import pool as pool_mod
from uqf_frontend.config import Settings
from uqf_frontend.fleet import MAX_CONCURRENT, KolaFleet
from uqf_frontend.pool import IDLE_TTL, HandlePool
from uqs.model.pipeline_edges import INBOUND_RESERVE


class Handle:
    def __init__(self) -> None:
        self.closed = False

    def disconnect(self) -> None:
        self.closed = True


class Clock:
    now = 0.0

    def __call__(self) -> float:
        return self.now


def pool(per_key: int = 1, total: int = 16, clock: Clock | None = None) -> HandlePool:
    return HandlePool(per_key, total, clock=clock or Clock())


def test_a_handle_is_reused_for_the_same_key():
    p, h = pool(), Handle()
    p.give(("h", 1, "a"), h)
    assert p.take(("h", 1, "a")) is h and not h.closed
    assert p.take(("h", 1, "a")) is None


def test_a_different_credential_gets_a_different_handle():
    p, h = pool(), Handle()
    p.give(("h", 1, "alice"), h)
    assert p.take(("h", 1, "bob")) is None
    assert p.take(("h", 1, "alice")) is h


def test_one_idle_handle_per_key_the_extra_is_closed():
    p, a, b = pool(), Handle(), Handle()
    p.give("k", a)
    p.give("k", b)
    assert (a.closed, b.closed) == (False, True)


def test_an_idle_handle_closes_after_its_ttl_without_any_request():
    clock = Clock()
    p, h = pool(clock=clock), Handle()
    p.give("k", h)
    clock.now = IDLE_TTL - 1
    p.reap()
    assert not h.closed
    clock.now = IDLE_TTL + 1
    p.reap()
    assert h.closed and len(p) == 0
    p.close()


def test_an_expired_handle_is_never_handed_out():
    clock = Clock()
    p, h = pool(clock=clock), Handle()
    p.give("k", h)
    clock.now = IDLE_TTL + 1
    assert p.take("k") is None and h.closed
    p.close()


def test_the_total_never_exceeds_the_cap():
    p = pool(total=MAX_CONCURRENT)
    handles = [Handle() for _ in range(MAX_CONCURRENT + 5)]
    for i, h in enumerate(handles):
        p.give(i, h)
    assert len(p) == MAX_CONCURRENT
    assert sum(h.closed for h in handles) == 5
    p.close()
    assert all(h.closed for h in handles)


def test_the_fleet_reuses_a_handle_and_closes_it_on_an_error(monkeypatch):
    """A fan-out call opens through the shared pool: the second call reuses the handle,
    one that failed is closed and not pooled."""
    made: list[Any] = []

    class Conn(Handle):
        fail = False

        def sync(self, program: str, *args: Any) -> Any:
            if self.fail:
                raise RuntimeError("boom")
            return 1

    def connect(self: gateway.KolaGateway) -> Conn:
        made.append(Conn())
        return made[-1]

    monkeypatch.setattr(gateway.KolaGateway, "_kola_connect", connect)
    fleet = KolaFleet(Settings())
    proc = type("P", (), {"host": "h", "port": 1})()
    monkeypatch.setattr(KolaFleet, "_by_name", {"p1": proc})
    assert fleet.one("p1", "{1}").ok and fleet.one("p1", "{1}").ok
    assert len(made) == 1 and not made[0].closed
    made[0].fail = True
    assert not fleet.one("p1", "{1}").ok
    assert made[0].closed and len(fleet._pool) == 0
    fleet.close()


class _Counted(Handle):
    """A handle that knows how many like it are open on its process, idle or in use."""

    open_: dict[tuple[str, int], int] = {}
    peak: dict[tuple[str, int], int] = {}
    lock = threading.Lock()

    def __init__(self, at: tuple[str, int]) -> None:
        super().__init__()
        self.at = at
        with self.lock:
            self.open_[at] = self.open_.get(at, 0) + 1
            self.peak[at] = max(self.peak.get(at, 0), self.open_[at])

    def disconnect(self) -> None:
        super().disconnect()
        with self.lock:
            self.open_[self.at] -= 1

    def sync(self, program: str, *args: Any) -> Any:
        time.sleep(0.05)
        if program == "fail":
            raise RuntimeError("boom")
        return 1


def _counted(monkeypatch) -> type[_Counted]:
    monkeypatch.setattr(_Counted, "open_", {})
    monkeypatch.setattr(_Counted, "peak", {})

    def connect(self: gateway.KolaGateway) -> _Counted:
        if self.address()[1] == 9:
            raise gateway.GatewayUnavailable("refused")
        return _Counted(pool_mod.process_of(self.address()))

    monkeypatch.setattr(gateway.KolaGateway, "_kola_connect", connect)
    return _Counted


def _at_once(*work: Any) -> list[Any]:
    with ThreadPoolExecutor(len(work)) as ex:
        return [f.result() for f in [ex.submit(w) for w in work]]


def test_every_client_of_a_process_shares_one_budget_of_open_handles(monkeypatch):
    """#3613 held for the gateway client alone: each fleet call had a budget of its own, so N
    viewers of a view opened N handles on every process, past the 16 KDB-X accepts."""
    seen = _counted(monkeypatch)
    monkeypatch.setattr(gateway.KolaGateway, "OPEN_WAIT", 10.0)
    fleets = [KolaFleet(Settings(host="localhost", port=1, user=u, passwd=u)) for u in ("a", "b")]
    gw = gateway.KolaGateway(Settings(host="localhost", port=1, user="a", passwd="a"))
    calls = [lambda: gw.call("1") == 1 for _ in range(12)]
    for f in fleets:  # as another spelling of the same process, and another process beside it
        calls += [lambda f=f: f.probe("127.0.0.1", 1, "1").ok for _ in range(12)]
        calls += [lambda f=f: f.probe("localhost", 2, "1").ok for _ in range(12)]
    assert all(_at_once(*calls))
    # idle ones counted; two is what the stack's connection plan keeps free on any process
    assert seen.peak[("localhost", 1)] <= 6  # the client's 4, and 2 of the fleets'
    assert seen.peak[("localhost", 2)] == 2
    gw.close()
    for f in fleets:
        f.close()
    assert set(seen.open_.values()) == {0}


def test_queries_and_views_of_the_gateway_do_not_take_each_others_places(monkeypatch):
    """Four slow queries must not show the gateway down, nor its viewers refuse a query."""
    _counted(monkeypatch)
    monkeypatch.setattr(KolaFleet, "OPEN_WAIT", 0.1)
    monkeypatch.setattr(gateway.KolaGateway, "OPEN_WAIT", 0.1)
    fleet, gw = KolaFleet(Settings()), gateway.KolaGateway(Settings(host="localhost", port=1))
    for noun, limit, ask in (
        ("gateway", 4, lambda: fleet.probe("localhost", 1, "1").ok),
        ("process", 2, lambda: gw.call("1") == 1),
    ):
        held = pool_mod.budget_of((("localhost", 1), noun), limit)
        assert all(held.acquire(0) for _ in range(limit)) and not held.acquire(0)
        assert ask()
        for _ in range(limit):
            held.release()
    gw.close()
    fleet.close()


def test_a_fleets_share_of_a_process_is_what_the_connection_plan_keeps_free():
    assert KolaFleet.MAX_OPEN == INBOUND_RESERVE


def test_a_call_past_the_budget_is_told_the_process_is_busy_and_the_others_answer(monkeypatch):
    _counted(monkeypatch)
    monkeypatch.setattr(KolaFleet, "OPEN_WAIT", 0.1)
    fleet = KolaFleet(Settings())
    held = pool_mod.budget_of((("localhost", 1), "process"), 2)
    for _ in range(2):
        assert held.acquire(0)
    one, two = _at_once(
        lambda: fleet.probe("localhost", 1, "1"), lambda: fleet.probe("localhost", 2, "1")
    )
    assert two.ok and not one.ok
    assert "connection budget (2) on the process at localhost:1" in (one.error or "")
    assert "not necessarily down" in (one.error or "")
    held.release()
    assert fleet.probe("localhost", 1, "1").ok
    fleet.close()


def test_a_failed_call_gives_its_place_back_and_an_unused_budget_is_forgotten(monkeypatch):
    """A failed connect or query must not eat the budget, and a target re-pointed to other
    ports leaves nothing behind for the old ones."""
    _counted(monkeypatch)
    monkeypatch.setattr(KolaFleet, "OPEN_WAIT", 0.1)
    fleet = KolaFleet(Settings())
    for _ in range(6):
        assert "refused" in (fleet.probe("localhost", 9, "1").error or "")
        assert "boom" in (fleet.probe("localhost", 3, "fail").error or "")
    assert fleet.probe("localhost", 3, "1").ok
    gc.collect()
    gone = {(("localhost", port), "process") for port in (9, 3)}
    assert not gone & set(pool_mod._budgets)
    fleet.close()
