"""The q gateway client.

Reuses the kola IPC pattern already proven in this repo by
``uqs.stack.runtime.query()`` rather than introducing a second mechanism.

``Gateway`` is a Protocol so that tests run with a fake and no q process.
That is the same posture the q-side test doubles take: double the adapters at
the edges, test the logic in the middle directly.
"""

from __future__ import annotations

import socket
import threading
from collections.abc import Callable, Hashable
from dataclasses import dataclass
from typing import Any, Protocol, runtime_checkable

from uqf_frontend import instants
from uqf_frontend.config import Settings
from uqf_frontend.errors import (
    GatewayAnswerUnreadable,
    GatewayLoginUnusable,
    GatewayReloading,
    GatewayUnavailable,
    QueryRejected,
    QueryTimedOut,
    ValidationFailed,
)
from uqf_frontend.pool import Budget, HandlePool, budget_of, close_handle, make_room, process_of
from uqs import kola_safe

#: The text the vendored TorQ gateway (lib/torq/code/processes/gateway.q)
#: sends a client when an EOD reload refuses or fails its query - surfaced as
#: a transient state, not a failure. Its two messages, verbatim and lower
#: case: a looser marker turned permanent errors that merely mentioned
#: "reload" or "not available" into a 503 the browser polled forever.
#: test_reload_markers.py holds this to that file in both directions.
_RELOADING_MARKERS = (
    "unable to query multiple servers during eod reload",
    "query did not return prior to eod reload",
)
#: TorQ's own "query has exceeded specified timeout value", q's `query timeout`
#: and an OS "timed out". A bare "timeout" matched `timeouts+1` (an undefined
#: name) and "no timeout configured" as the gateway's timeout firing (Y02).
_TIMEOUT_MARKERS = ("query timeout", "exceeded specified timeout", "timed out")
#: How kola words its own read timeout (UQF_FRONTEND_TIMEOUT_SECONDS): the
#: socket's EAGAIN, errno 35 on macOS and 11 on Linux.
_READ_TIMEOUT_MARKERS = ("os error 35", "os error 11)", "temporarily unavailable", "would block")
#: A connect that was reset: what a process past its licence connection cap
#: does to a new handle (errno 54 on macOS, 104 on Linux) (Y06).
_RESET_MARKERS = ("reset by peer", "os error 54", "os error 104")
#: How kola words a q answer it cannot decode ("Not supported nested list -
#: k type 0.", "Not supported k type 100"), as opposed to an error q raised.
_UNDECODABLE_MARKERS = ("not supported",)


#: The backend tiers a query may be routed to. `rdb` holds today's session,
#: `hdb` the completed partitions - the split is explicit rather than
#: hidden, because hdb is expected to be slower.
TIERS: dict[str, list[str]] = {
    "rdb": ["rdb"],
    "hdb": ["hdb"],
    "both": ["rdb", "hdb"],
}


def kola_host(host: str, timeout: int) -> str:
    """The address to hand kola for `host`: its IPv4 address when a timeout is set.

    kola 2.5 connects to only the FIRST address a name resolves to when given
    a timeout, and on this Mac `localhost` resolves to `::1` first while q
    listens on IPv4 alone - so every connection with a timeout was refused
    ("Connection refused (os error 61)") against a process that was plainly
    up. Without a timeout kola tries every address and works. A name with no
    IPv4 address is returned unchanged. uqs.stack.runtime has the same
    helper; this package keeps uqs off its query path.
    """
    if not timeout:
        return host
    try:
        found = socket.getaddrinfo(host, None, socket.AF_INET, socket.SOCK_STREAM)
    except OSError:
        return host
    return str(found[0][4][0]) if found else host


@dataclass(frozen=True)
class Browsed:
    """What ``.uqf.browse`` read: the rows, and the row cap the read ran
    under - the limit asked for, or the query policy's maxrows where that is
    lower (#928). Without the cap a cut the policy made is indistinguishable
    from a complete result (#1255)."""

    rows: Any
    cap: int
    #: Where the read started, when no `time` or `date` filter said and the tiers hold
    #: older dates: rows before it were not read. None when nothing older was left out.
    since: str | None = None


@runtime_checkable
class Gateway(Protocol):
    """Everything the API layer needs from q. Deliberately tiny."""

    def call(self, program: str, *args: Any) -> Any:
        """Run a server-authored program on the gateway process itself."""
        ...

    def route(self, program: str, args: tuple[Any, ...], tiers: list[str]) -> Any:
        """Route a server-authored program to backend tiers via
        ``.gw.syncexec``, which razes the results.

        The program travels as a **char vector** at the head of a query list
        so the backend's ``value`` *applies* it to *args* instead of parsing
        anything. See queries.py.
        """
        ...

    def browse(
        self,
        table: str,
        columns: list[str],
        operators: list[str],
        values: list[Any],
        limit: int,
        tiers: list[str],
    ) -> Browsed:
        """Read one table as the data login, through the gateway's
        ``.uqf.browse`` - under that login's query policy (#889)."""
        ...


class KolaGateway:
    """A :class:`Gateway` backed by real kdb+ IPC connections, kept and reused.

    It used to connect per call: a TCP and auth handshake against the
    single-threaded gateway for every request, and the browser polls. Two tabs
    on the Ops views opened 72-84 connections a minute (#635). Now a request
    takes an idle handle from a small pool, or opens one, and gives it back.

    A POOL, not one handle behind a lock. Requests run on FastAPI's thread
    pool, and the TorQ gateway serves its clients concurrently; one shared
    handle would queue every poll behind the slowest query in flight - a
    /health check waiting out an HDB scan. Each handle is used by one request
    at a time, which is all kola needs, and the pool only grows to the
    concurrency the frontend actually sees.

    A handle that fails in ANY way is discarded rather than returned, so a
    gateway restart, the EOD reload window or a timed-out query with its
    answer still in flight cannot leave a dead or desynchronised handle for
    the next request: that one simply opens a fresh connection. Only a handle
    whose query succeeded goes back.
    """

    #: Idle handles kept for reuse. More can be open at once - one per
    #: concurrent request - but only this many wait between requests.
    MAX_IDLE = 4

    #: Handles open at once on the gateway, this client's and its data client's
    #: together (#3613), the fleet's few beside them (pool.budget_of). KDB-X refuses
    #: connections past 16, so an unbounded burst of route threads would lock out
    #: operators and TorQ reconnects.
    MAX_OPEN = 4

    #: Seconds a request waits for a handle before it is answered 503.
    OPEN_WAIT = 5.0

    def __init__(
        self,
        settings: Settings,
        connect: Callable[[], Any] | None = None,
        *,
        login: tuple[str, str] | None = None,
        login_variable: str | None = None,
        noun: str = "gateway",
        pool: HandlePool | None = None,
        pool_login: Hashable | None = None,
        open_wait: float | None = None,
        max_open: int | None = None,
    ) -> None:
        self._settings = settings
        if open_wait is not None:
            self.OPEN_WAIT = open_wait
        if max_open is not None:
            self.MAX_OPEN = max_open
        #: A pool lent by the caller, with the login identity this client's handles go
        #: under in it, or the client's own.
        self._own_pool = pool is None
        self._pool = HandlePool(self.MAX_IDLE, self.MAX_IDLE) if pool is None else pool
        self._pool_login = pool_login
        self._login = login or settings.service_login
        #: The variable that sets the login this client connects as, for the
        #: hint a refused connection gives: the one actually used (#3185).
        self._login_variable = login_variable or (
            service_login_variable(settings) if login is None else "UQF_FRONTEND_GATEWAY_USER"
        )
        #: What a refused connection calls the far end: a fleet probe reaches
        #: an rdb or a tickerplant, not the gateway (FRONTPY-6).
        self._noun = noun
        # None, not `self._kola_connect`: a bound method stored on self is a
        # reference cycle, which kept every per-call client's socket open
        # until a generation-2 collection (O01).
        self._connect = connect
        self._lock = threading.Lock()
        self._data: KolaGateway | None = None

    def call(self, program: str, *args: Any) -> Any:
        return self._exec(program, args)

    def route(self, program: str, args: tuple[Any, ...], tiers: list[str]) -> Any:
        # bytes, not str: kola maps str to a q symbol, and a symbol at the
        # head of the query list makes the backend's `value` try to resolve a
        # variable named the whole lambda.
        # A program with no arguments goes as the bare char vector: `value`
        # of a one-item list throws 'length on KDB-X, which took /catalog
        # and /query down there (L04).
        query = [program.encode(), *args] if args else program.encode()
        return self._exec(".gw.syncexec", (query, tiers))

    def browse(
        self,
        table: str,
        columns: list[str],
        operators: list[str],
        values: list[Any],
        limit: int,
        tiers: list[str],
    ) -> Browsed:
        from uqf_frontend import queries

        s = self._settings
        if not s.data_user:
            raise GatewayLoginUnusable(
                "table reads go through the gateway's query policy as their own login (#889) - "
                "set UQF_FRONTEND_DATA_USER / _PASSWORD (browser/browser on the demo stack)"
            )
        with self._lock:
            if self._data is None:
                connect = self._connect
                self._data = type(self)(
                    s,
                    connect,
                    login=(s.data_user, s.data_passwd),
                    login_variable="UQF_FRONTEND_DATA_USER",
                    pool=self._pool,  # one idle pool, so idle sockets stay inside MAX_OPEN
                )
            data = self._data
        read = data._exec(queries.BROWSE, (table, columns, operators, values, limit, tiers))
        if isinstance(read, dict):
            since = read.get("since")
            return Browsed(
                rows=read["rows"],
                cap=int(read["cap"]),
                since=None if since is None else instants.canonical(since.isoformat()),
            )
        # a bare table: a gateway that did not build the reply (and so did not
        # convert infinities or report the policy's cap); the cap is the limit asked
        return Browsed(rows=read, cap=limit)

    def _exec(self, program: str, args: tuple[Any, ...]) -> Any:
        address = self.address()
        budget = self._budget(process_of(address))
        if not budget.acquire(self.OPEN_WAIT):
            raise GatewayUnavailable(
                f"this server's connection budget ({self.MAX_OPEN}) on the {self._noun} at "
                f"{address[0]}:{address[1]} was in use for {self.OPEN_WAIT:g}s: it is slow to "
                "answer, not necessarily down; try again shortly"
            )
        try:
            return self._exec_held(program, args, address)
        finally:
            budget.release()

    def _budget(self, process: tuple[str, int]) -> Budget:
        # the fleet's clients ("process") apart: slow queries must not make the gateway look
        # down in a view of it, nor its viewers refuse a query
        return budget_of((process, self._noun), self.MAX_OPEN)

    def _exec_held(self, program: str, args: tuple[Any, ...], address: tuple[str, int]) -> Any:
        q = self._checkout(address)
        try:
            result = q.sync(program, *args)
        except UnicodeEncodeError as exc:
            # Our own encoding failed (a lone surrogate in a client's text): the
            # input's fault, a 422 and no gateway rejection (FE-7). The handle
            # is still dropped, as for any failure.
            _close(q)
            raise ValidationFailed(f"a value holds a character that cannot be sent: {exc}") from exc
        except Exception as exc:
            _close(q)
            raise _classify(exc) from exc
        except BaseException as exc:
            _close(q)
            if kola_safe.kola_panic(
                exc
            ):  # pyo3's PanicException: a BaseException `Exception` misses
                raise GatewayAnswerUnreadable(
                    f"the gateway's answer could not be represented: {exc}"
                ) from None
            raise
        self._checkin(q, address)
        return result

    def address(self) -> tuple[str, int]:
        """The gateway's host and port as the stack declares them now (#2027)."""
        facts = self._settings.facts()
        return facts.host, facts.port

    def _checkout(self, address: tuple[str, int] | None = None) -> Any:
        address = address or self.address()
        # Keyed by address: a handle opened to where the gateway USED to be is
        # never reused (after a restart on another base port it would answer as
        # whatever now holds the old port), and the pool's TTL closes it.
        q = self._pool.take(self._key(address))
        if q is not None:
            return q
        process = process_of(address)
        make_room(process, self.MAX_OPEN - self._budget(process).held)
        # Outside the pool's lock: a slow connect must not stall requests that
        # have an idle handle waiting.
        return (self._connect or self._kola_connect)()

    def _checkin(self, q: Any, address: tuple[str, int] | None = None) -> None:
        self._pool.give(self._key(address or self.address()), q)

    def _key(self, address: tuple[str, int]) -> Hashable:
        # the login too: the gateway and its data client share one pool, as different users
        login = self._login if self._pool_login is None else self._pool_login
        return process_of(address), login

    def close(self) -> None:
        """Disconnect every idle handle - for a shutdown. A pool lent by the
        caller (the fleet's) is the caller's to close."""
        if self._own_pool:
            self._pool.close()
        with self._lock:
            data, self._data = self._data, None
        if data is not None:
            data.close()

    def _kola_connect(self) -> Any:
        import kola

        s = self._settings
        host, port = self.address()
        try:
            q = kola.Q(
                kola_host(host, s.timeout),
                port,
                user=self._login[0],
                passwd=self._login[1],
                timeout=s.timeout,
            )
        except Exception as exc:  # pragma: no cover - construction rarely fails
            raise GatewayUnavailable(f"could not construct a gateway client: {exc}") from exc

        try:
            q.connect()
        except Exception as exc:
            # Name the variable that fixes it. The two failures here are a
            # wrong port and an unset credential, and both arrive as one
            # opaque line from the driver ("Wrong credential.") that says
            # nothing about where the setting lives - so the reader is left
            # guessing at a package they did not write. A refused login is
            # configuration, not an outage: no retry fixes it (FRONTPY-3).
            text = str(exc).lower()
            refused = any(m in text for m in _LOGIN_REFUSED_MARKERS)
            if not refused and any(m in text for m in _RESET_MARKERS):
                # The address and login were right: the far end took the
                # connection and reset it, which is what a process at its
                # licence connection cap does to a new handle (Y06).
                raise GatewayUnavailable(
                    f"{self._noun} at {host}:{port} reset the connection: {exc} - it is "
                    f"probably at its licence connection cap; see its open handles"
                ) from exc
            hint = (
                f" (set UQF_FRONTEND_STACK_ROOT, and {self._login_variable} / _PASSWORD "
                f"for the login this connection uses; the local demo stack's are "
                f"{_DEMO_LOGINS.get(self._login_variable, 'its own')})"
            )
            if refused and self._noun == "process":
                hint += (
                    " - the process is up, and this login is not on its access list (every "
                    "process has one): use a login that is, or name a list that holds this "
                    "one with `uqs config set PROC U=/path/to/list.txt` and restart it"
                )
            raise (GatewayLoginUnusable if refused else GatewayUnavailable)(
                f"{self._noun} at {host}:{port} "
                f"{'refused the login' if refused else 'is not reachable'}: {exc}{hint}"
            ) from exc
        return q


def service_login_variable(settings: Settings) -> str:
    """The variable that sets `settings.service_login`: the inspection
    login's while inspection mode uses one, else the gateway login's."""
    if settings.uses_inspection_login:
        return "UQF_FRONTEND_INSPECTION_USER"
    return "UQF_FRONTEND_GATEWAY_USER"


#: What the driver says when the gateway refuses the login: kola's
#: "Wrong credential.", q's own `access`.
_LOGIN_REFUSED_MARKERS = ("credential", "access")

#: The demo stack's credentials for each login, as a connect hint names them.
_DEMO_LOGINS = {
    "UQF_FRONTEND_GATEWAY_USER": "admin/admin",
    "UQF_FRONTEND_DATA_USER": "browser/browser",
}


_close = close_handle


def _classify(exc: Exception) -> Exception:
    """Map a raw kola/q failure onto the typed error the frontend reacts to.

    Matching on message text is unlovely, but q signals errors as strings and
    the alternative - treating every failure identically - would make a reload
    indistinguishable from a real failure.
    """
    message = str(exc).lower()
    if any(m in message for m in _TIMEOUT_MARKERS):
        return QueryTimedOut(f"the gateway's own query timeout fired: {exc}")
    # The connection itself failed: a pooled handle whose gateway restarted
    # ("Broken pipe"), or one the far end closed. Nothing judged the query,
    # and the next request opens a fresh connection, so this is transient -
    # reported as a rejection it was a 400, and the browser stops polling a
    # view on a non-transient error until the page is reloaded. Checked after
    # the timeout: a read that timed out is a timeout, whatever class kola
    # gives it.
    if type(exc).__name__ == "KolaIOError":
        if any(m in message for m in _READ_TIMEOUT_MARKERS):
            return QueryTimedOut(
                f"the query ran past the frontend's own timeout "
                f"(UQF_FRONTEND_TIMEOUT_SECONDS) and was given up on: {exc}"
            )
        return GatewayUnavailable(f"the gateway connection failed and will be reopened: {exc}")
    if any(m in message for m in _RELOADING_MARKERS):
        return GatewayReloading(f"the gateway is reloading and is refusing queries: {exc}")
    # kola's own refusal to decode what q sent back: q ran the query, and
    # the answer's shape is what failed (#3344).
    if message.startswith(_UNDECODABLE_MARKERS):
        return GatewayAnswerUnreadable(f"the gateway's answer could not be decoded: {exc}")
    return QueryRejected(f"the gateway rejected the query: {exc}")


#: The catalog a FakeGateway answers with unless a test stages its own.
#:
#: Hand-written rather than read from the q tree: a test double that loaded
#: the real declarations would fail for reasons that have nothing to do with
#: the test, and this package no longer depends on that tree at all - which
#: was the point of moving the catalog to the stack. The shapes here only
#: have to be REALISTIC, and the properties tests actually lean on are that
#: `trades` and `fx_orderbook` exist, that `fx_orderbook` has vector columns (a blank
#: `meta` type, which becomes QType.LIST and is unfilterable), and that
#: `etl_coverage` carries a guid `run_id`.
#:
#: tests/q/test_catalog.q is what holds the REAL catalog honest.
FAKE_CATALOG: list[dict[str, str]] = [
    {"table": "trades", "description": "Client fills"},
    {"table": "fx_orderbook", "description": "FX top-of-book and depth as per-row level vectors"},
    {"table": "position", "description": "Running position book marked to the prevailing mid"},
    {"table": "etl_coverage", "description": "Append-only completeness ledger"},
]

#: `meta`, as a data tier would report it for FAKE_CATALOG's tables.
#:
#: `fx_orderbook.bid_prices` is "F", not a blank, and that is deliberate: q reports
#: a nested column with an UPPERCASE character once the table has rows, and a
#: blank only while it is still empty. A fixture carrying the blank tests the
#: state no live stack is ever in, and hid a bug that made the whole catalog
#: unbuildable against a populated fx_orderbook. `ask_sizes` keeps the blank so both
#: spellings stay covered.
#:
#: Each table here is either q's WHOLE table or a deliberate projection of it,
#: and FAKE_SCHEMA_SHAPES says which (#1784). test_fake_schema_contract.py holds
#: a complete one to q's columns in q's order with compatible types, and a
#: projection to columns q has, with compatible types - against the contract
#: surface, which is exported from the loaded tree. So a column q adds, drops,
#: renames or retypes fails there rather than leaving this double describing a
#: table no stack serves.
FAKE_SCHEMA: list[dict[str, str]] = [
    {"table": "trades", "column": "time", "kind": "p"},
    {"table": "trades", "column": "sym", "kind": "s"},
    {"table": "trades", "column": "side", "kind": "j"},
    {"table": "trades", "column": "price", "kind": "f"},
    {"table": "trades", "column": "size", "kind": "f"},
    {"table": "trades", "column": "pip_factor", "kind": "j"},
    {"table": "trades", "column": "fill_id", "kind": "C"},
    {"table": "fx_orderbook", "column": "time", "kind": "p"},
    {"table": "fx_orderbook", "column": "sym", "kind": "s"},
    {"table": "fx_orderbook", "column": "bid_prices", "kind": "F"},
    {"table": "fx_orderbook", "column": "bid_sizes", "kind": "F"},
    {"table": "fx_orderbook", "column": "ask_prices", "kind": "F"},
    {"table": "fx_orderbook", "column": "ask_sizes", "kind": " "},
    {"table": "position", "column": "time", "kind": "p"},
    {"table": "position", "column": "sym", "kind": "s"},
    {"table": "position", "column": "qty", "kind": "f"},
    {"table": "etl_coverage", "column": "dataset", "kind": "s"},
    {"table": "etl_coverage", "column": "partition", "kind": "s"},
    {"table": "etl_coverage", "column": "source_version", "kind": "s"},
    {"table": "etl_coverage", "column": "range_from", "kind": "p"},
    {"table": "etl_coverage", "column": "range_to", "kind": "p"},
    {"table": "etl_coverage", "column": "rows_published", "kind": "j"},
    {"table": "etl_coverage", "column": "recorded_at", "kind": "p"},
    {"table": "etl_coverage", "column": "superseded_at", "kind": "p"},
    {"table": "etl_coverage", "column": "run_id", "kind": "g"},
    {"table": "etl_coverage", "column": "touched", "kind": "D"},
]

#: Whether each FAKE_SCHEMA table is q's whole table ("complete") or a subset
#: of its columns ("projection"). `position` is the one projection: the tests
#: that use it need a few numeric columns, not the eight-column book, and a
#: projection still has to name only columns q has.
FAKE_SCHEMA_SHAPES: dict[str, str] = {
    "trades": "complete",
    "fx_orderbook": "complete",
    "position": "projection",
    "etl_coverage": "complete",
}


class FakeGateway:
    """An in-process :class:`Gateway` for tests.

    Records every call so a test can assert on *what was sent*, which is the
    property that matters for security: the program text must be one of this
    package's own constants, and the caller's values must appear only in the
    argument list.
    """

    def __init__(self, responses: dict[str, Any] | None = None) -> None:
        from uqf_frontend import queries

        self.calls: list[tuple[str, tuple[Any, ...]]] = []
        self.routed: list[tuple[str, tuple[Any, ...], list[str]]] = []
        # The catalog answers are defaults, not overrides: a test that stages
        # its own - an empty catalog, a table that exists but is undescribed -
        # still gets exactly what it asked for.
        self._responses = {
            queries.CATALOG: FAKE_CATALOG,
            queries.SCHEMA: FAKE_SCHEMA,
            **(responses or {}),
        }
        self.raises: Exception | None = None
        #: The gateway query policy's maxrows for a browse, when a test wants
        #: one below the limit asked for; None leaves the limit as the cap.
        self.policy_maxrows: int | None = None
        #: What a browse reports as `since`: the policy's window cut the read.
        self.browsed_since: str | None = None
        #: `(program, tier) -> answer` for a routed program whose answer
        #: differs per tier - an HDB holding a table the rdb does not. A
        #: route to one tier named here gets that answer; any other route
        #: gets the plain response.
        self.by_tier: dict[tuple[str, str], Any] = {}

    def call(self, program: str, *args: Any) -> Any:
        self.calls.append((program, args))
        if self.raises is not None:
            raise self.raises
        return self._responses.get(program)

    def route(self, program: str, args: tuple[Any, ...], tiers: list[str]) -> Any:
        self.routed.append((program, args, tiers))
        if self.raises is not None:
            raise self.raises
        if len(tiers) == 1 and (program, tiers[0]) in self.by_tier:
            answer = self.by_tier[(program, tiers[0])]
            if isinstance(answer, Exception):
                raise answer
            return answer
        return self._responses.get(program)

    def browse(
        self,
        table: str,
        columns: list[str],
        operators: list[str],
        values: list[Any],
        limit: int,
        tiers: list[str],
    ) -> Browsed:
        from uqf_frontend import queries

        self.routed.append((queries.BROWSE, (table, columns, operators, values, limit), tiers))
        if self.raises is not None:
            raise self.raises
        cap = limit if self.policy_maxrows is None else min(limit, self.policy_maxrows)
        rows = self._responses.get(queries.BROWSE)
        # .uqf.browse returns at most `cap` rows: a canned list is the table,
        # read as q would read it.
        return Browsed(
            rows=rows[:cap] if isinstance(rows, list) else rows, cap=cap, since=self.browsed_since
        )

    @property
    def last_program(self) -> str:
        return self.routed[-1][0] if self.routed else self.calls[-1][0]

    @property
    def last_args(self) -> tuple[Any, ...]:
        return self.routed[-1][1] if self.routed else self.calls[-1][1]

    @property
    def last_tiers(self) -> list[str]:
        return self.routed[-1][2]
