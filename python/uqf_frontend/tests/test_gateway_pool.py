"""KolaGateway's connection pool, with a fake connection and no q (#635).

The gateway used to open a connection per request. It now keeps idle handles
and reuses them; these pin the rules that make that safe. test_kola_ipc.py
proves the same against a live q, including a connection the server drops.
"""

from __future__ import annotations

import threading
from typing import Any

import kola
import pytest

from uqf_frontend.config import Settings
from uqf_frontend.errors import GatewayUnavailable, QueryRejected
from uqf_frontend.gateway import KolaGateway, _classify


class FakeConnection:
    """Answers every query with its own id; `fail_next` makes one query raise."""

    def __init__(self, ident: int) -> None:
        self.ident = ident
        self.fail_next: Exception | None = None
        self.closed = False

    def sync(self, program: str, *args: Any) -> Any:
        if self.fail_next is not None:
            exc, self.fail_next = self.fail_next, None
            raise exc
        return self.ident

    def disconnect(self) -> None:
        self.closed = True


class Factory:
    def __init__(self) -> None:
        self.made: list[FakeConnection] = []

    def __call__(self) -> FakeConnection:
        c = FakeConnection(len(self.made))
        self.made.append(c)
        return c


def gateway() -> tuple[KolaGateway, Factory]:
    factory = Factory()
    return KolaGateway(Settings(), connect=factory), factory


def test_sequential_requests_reuse_one_connection():
    gw, made = gateway()
    assert [gw.call("{x}", i) for i in range(5)] == [0] * 5
    assert len(made.made) == 1


def test_a_dropped_connection_is_replaced_on_the_next_request():
    """The acceptance case: a dead handle fails the request it was used for,
    and only that one - it is discarded, so the next request reconnects
    rather than every later request failing on it."""
    gw, made = gateway()
    gw.call("1")
    made.made[0].fail_next = kola.KolaIOError("Broken pipe (os error 32)")
    with pytest.raises(GatewayUnavailable):
        gw.call("1")
    assert made.made[0].closed
    assert gw.call("1") == 1
    assert len(made.made) == 2


def test_a_q_error_also_discards_the_handle():
    """Any failure: a timed-out query may still have its answer in flight,
    and the next request on that handle would read it as its own."""
    gw, made = gateway()
    gw.call("1")
    made.made[0].fail_next = kola.KolaError("type")
    with pytest.raises(QueryRejected):
        gw.call("1")
    assert gw.call("1") == 1


def test_concurrent_requests_each_get_their_own_connection():
    """Not one handle behind a lock: a slow query must not hold up a poll."""
    factory = Factory()
    inside = threading.Barrier(2, timeout=5)

    class Slow(FakeConnection):
        def sync(self, program: str, *args: Any) -> Any:
            inside.wait()
            return self.ident

    def connect() -> FakeConnection:
        c = Slow(len(factory.made))
        factory.made.append(c)
        return c

    gw = KolaGateway(Settings(), connect=connect)
    results: list[Any] = []
    threads = [threading.Thread(target=lambda: results.append(gw.call("1"))) for _ in range(2)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert sorted(results) == [0, 1]
    assert len(factory.made) == 2


def test_idle_connections_beyond_the_cap_are_closed():
    gw, made = gateway()
    held = [gw._checkout() for _ in range(KolaGateway.MAX_IDLE + 2)]
    for q in held:
        gw._checkin(q)
    assert sum(not c.closed for c in made.made) == KolaGateway.MAX_IDLE


def test_close_disconnects_every_idle_connection():
    gw, made = gateway()
    gw.call("1")
    gw.close()
    assert made.made[0].closed
    gw.call("1")
    assert len(made.made) == 2


def test_an_io_failure_is_transient_unavailable_not_a_rejection():
    """A rejection is a 400 and the browser stops polling on it; a dropped
    connection is reopened by the next request, so it must read as transient."""
    assert isinstance(_classify(kola.KolaIOError("Broken pipe (os error 32)")), GatewayUnavailable)


def test_an_io_timeout_is_still_a_timeout():
    from uqf_frontend.errors import QueryTimedOut

    assert isinstance(_classify(kola.KolaIOError("operation timed out")), QueryTimedOut)


class _Refused:
    """kola.Q whose connect is refused, as a wrong credential is."""

    def __init__(self, *a, **k) -> None:
        pass

    def connect(self) -> None:
        raise kola.KolaIOError("Wrong credential.")


@pytest.mark.parametrize(
    ("settings", "data", "variable"),
    [
        (Settings(user="admin", passwd="admin"), False, "UQF_FRONTEND_GATEWAY_USER"),
        (
            Settings(inspection_mode=True, inspection_user="reader", inspection_passwd="pw"),
            False,
            "UQF_FRONTEND_INSPECTION_USER",
        ),
        (Settings(data_user="browser", data_passwd="browser"), True, "UQF_FRONTEND_DATA_USER"),
    ],
)
def test_a_refused_connection_names_the_login_it_used(monkeypatch, settings, data, variable):
    """The hint always named UQF_FRONTEND_GATEWAY_USER - also for the
    inspection login and the data login, which other variables set (#3185)."""
    monkeypatch.setattr(kola, "Q", _Refused)
    gw = KolaGateway(settings)
    with pytest.raises(GatewayUnavailable) as raised:
        gw.browse("trades", [], [], [], 1, ["rdb"]) if data else gw.call("1+1")
    assert f"{variable} / _PASSWORD" in str(raised.value)
    others = {"UQF_FRONTEND_GATEWAY_USER", "UQF_FRONTEND_INSPECTION_USER"} - {variable}
    assert not any(o in str(raised.value) for o in others)
    # a refused login is configuration: no retry fixes it (FRONTPY-3)
    assert raised.value.transient is False


def test_an_unreachable_gateway_is_still_transient(monkeypatch):
    """Only a refused LOGIN is non-transient: a gateway that is down may come
    back, and the browser keeps polling it."""

    class Down(_Refused):
        def connect(self) -> None:
            raise kola.KolaIOError("Connection refused (os error 61)")

    monkeypatch.setattr(kola, "Q", Down)
    with pytest.raises(GatewayUnavailable) as raised:
        KolaGateway(Settings(user="admin", passwd="admin")).call("1+1")
    assert raised.value.transient is True


def test_a_connection_reset_is_the_licence_cap_not_a_wrong_address(monkeypatch):
    """A process at its connection cap resets a new handle. The address and
    login were right, so the remedy is not to change them (Y06)."""

    class Capped(_Refused):
        def connect(self) -> None:
            raise kola.KolaIOError("Connection reset by peer (os error 54)")

    monkeypatch.setattr(kola, "Q", Capped)
    with pytest.raises(GatewayUnavailable, match="licence connection cap") as raised:
        KolaGateway(Settings(user="admin", passwd="admin")).call("1+1")
    assert "UQF_FRONTEND_STACK_ROOT" not in str(raised.value)
    assert raised.value.transient is True


def test_a_fleet_probe_names_the_inspection_login_and_the_process(monkeypatch):
    """A fleet probe built its connection without inspection mode: a refused
    inspection login named UQF_FRONTEND_GATEWAY_USER, and every process was
    called "gateway" (FRONTPY-6)."""
    from uqf_frontend.fleet import KolaFleet

    monkeypatch.setattr(kola, "Q", _Refused)
    settings = Settings(inspection_mode=True, inspection_user="reader", inspection_passwd="pw")
    result = KolaFleet(settings).probe("127.0.0.1", 1, ".z.p")
    assert not result.ok and result.error is not None
    assert "UQF_FRONTEND_INSPECTION_USER / _PASSWORD" in result.error
    assert "UQF_FRONTEND_GATEWAY_USER" not in result.error
    assert result.error.startswith("process at 127.0.0.1:1"), result.error


def test_a_lone_surrogate_is_the_clients_input_error_not_a_gateway_rejection():
    """FE-7: kola failing to encode our own argument was reported as q
    rejecting the query (400)."""
    from uqf_frontend.errors import ValidationFailed

    gw, made = gateway()
    gw.call("1")
    made.made[0].fail_next = UnicodeEncodeError("utf-8", "\ud800", 0, 1, "surrogates not allowed")
    with pytest.raises(ValidationFailed, match="cannot be sent"):
        gw.call("1")
    assert gw.call("1") == 1


def test_open_handles_never_exceed_the_budget_and_the_extra_call_is_503():
    live = peak = 0
    lock = threading.Lock()
    release = threading.Event()

    class Slow(FakeConnection):
        def sync(self, program: str, *args: Any) -> Any:
            nonlocal live, peak
            with lock:
                live += 1
                peak = max(peak, live)
            release.wait(5)
            with lock:
                live -= 1
            return 0

    gw = KolaGateway(Settings(), connect=lambda: Slow(0))
    gw.OPEN_WAIT = 0.2
    outcomes: list[Any] = []

    def call() -> None:
        try:
            outcomes.append(gw.call("1"))
        except GatewayUnavailable as exc:
            outcomes.append(exc)

    threads = [threading.Thread(target=call) for _ in range(40)]
    for t in threads:
        t.start()
    threading.Event().wait(0.6)  # the 36 over budget have timed out
    release.set()
    for t in threads:
        t.join()
    refused = [o for o in outcomes if isinstance(o, GatewayUnavailable)]
    assert peak == KolaGateway.MAX_OPEN
    assert len(refused) == 40 - KolaGateway.MAX_OPEN
    assert "connection budget" in str(refused[0])


def test_idle_handles_of_the_gateway_and_its_data_client_stay_inside_the_budget():
    """FE2: a burst of calls, then a burst of browses, left two idle pools of MAX_IDLE open."""
    barrier = threading.Barrier(KolaGateway.MAX_OPEN)

    class Meeting(FakeConnection):
        def sync(self, program: str, *args: Any) -> Any:
            barrier.wait(5)
            return {"rows": None, "cap": 1} if program == ".uqf.browse" else 1

    made: list[Meeting] = []

    def connect() -> Meeting:
        made.append(Meeting(len(made)))
        return made[-1]

    gw = KolaGateway(Settings(data_user="browser", data_passwd="browser"), connect=connect)

    def burst(work) -> None:
        threads = [threading.Thread(target=work) for _ in range(KolaGateway.MAX_OPEN)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()

    burst(lambda: gw.call("1"))
    burst(lambda: gw.browse("t", [], [], [], 1, ["rdb"]))
    assert sum(not c.closed for c in made) <= KolaGateway.MAX_OPEN


def test_a_panic_from_kola_is_a_502_not_the_end_of_the_request_thread():
    """polars' PanicException is a BaseException: `except Exception` missed it, and the handle
    went back to the pool unclosed."""
    from uqf_frontend.errors import GatewayAnswerUnreadable

    class PanicException(BaseException):  # pyo3's, by name
        pass

    gw, factory = gateway()
    gw.call("1")
    conn = factory.made[0]
    conn.fail_next = PanicException("range")  # ty: ignore[invalid-assignment]
    with pytest.raises(GatewayAnswerUnreadable, match="could not be represented"):
        gw.call("{x}", 1)
    assert conn.closed, "the handle that met the panic is dropped"
