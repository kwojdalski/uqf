"""The shared idle-handle pool and the fleet's use of it, with fakes and no q (#3587)."""

from __future__ import annotations

from typing import Any

from uqf_frontend.config import Settings
from uqf_frontend.fleet import MAX_CONCURRENT, KolaFleet
from uqf_frontend.pool import IDLE_TTL, HandlePool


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
    from uqf_frontend import gateway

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
