"""Fan-out to individual TorQ processes.

``.usage.usage`` lives in each process and there is **no fleet-wide rollup**,
so a single query log across the stack must be assembled here by
querying each process directly.

The design rule: **one unreachable process must not blank the whole view.**
:meth:`Fleet.per_process` therefore returns a result *or* an error per
process, and the caller reports both. An ops dashboard that goes blank
because one process is down is worse than one that shows nine processes and
names the tenth as unreachable.
"""

from __future__ import annotations

import hashlib
from collections.abc import Callable, Iterable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from typing import Any, Protocol, runtime_checkable

from uqf_frontend.config import Settings
from uqf_frontend.pool import HandlePool, process_of
from uqf_frontend.stack import Process

#: At most this many processes are asked at once.
MAX_CONCURRENT = 16


def concurrently[In, Out](fn: Callable[[In], Out], items: Iterable[In]) -> list[Out]:
    """`[fn(i) for i in items]`, every call at once, in the items' order.

    A fan-out asked one process after another, so it took the SUM of their
    answers: two hung processes at the 30 s timeout were a minute, past the
    browser's 45 s wait, and the whole view failed over two processes the
    design says must not blank it (#3185). At once, it takes the slowest one.
    `fn` must not raise - each caller here turns a failure into a result.
    """
    todo = list(items)
    if len(todo) <= 1:
        return [fn(i) for i in todo]
    with ThreadPoolExecutor(max_workers=min(len(todo), MAX_CONCURRENT)) as pool:
        return list(pool.map(fn, todo))


@dataclass(frozen=True)
class ProcessResult:
    """What one process returned, or why it could not be reached."""

    process: str
    ok: bool
    value: Any = None
    error: str | None = None


@runtime_checkable
class Fleet(Protocol):
    """Reach individual processes, one at a time or all at once.

    ``one`` exists because per-process state - a capture watermark, say -
    means each process needs *different* arguments, which a single fan-out
    cannot express.
    """

    @property
    def processes(self) -> tuple[str, ...]: ...

    def one(self, process: str, program: str, *args: Any) -> ProcessResult: ...

    def per_process(self, program: str, *args: Any) -> list[ProcessResult]: ...

    def probe(self, host: str, port: int, program: str, *args: Any) -> ProcessResult:
        """Run a program against an arbitrary host and port.

        Distinct from :meth:`one`, which addresses a *configured* process by
        name. Fleet health probes what ``process.csv`` declares, which is a
        wider set than this package configures - so it needs to reach an
        address rather than a name.
        """
        ...


class KolaFleet:
    """A :class:`Fleet` over real IPC connections, one per process."""

    #: Seconds a call waits for one of its process's few handles (pool.budget_of). Longer
    #: than a gateway request does, as a refusal reads as a process that is not up, but
    #: short enough that a wait and then a timed-out read end within the browser's 45 s.
    OPEN_WAIT = 10.0

    #: Handles open at once on a process other than the gateway: what the stack's connection
    #: plan keeps free on each (uqs' INBOUND_RESERVE, which a server without a stack root
    #: does not import). More, and a full process refused the probe and read as down.
    MAX_OPEN = 2

    def __init__(self, settings: Settings) -> None:
        self._settings = settings
        #: Idle handles, one per (host, port, login) at most, never more than a
        #: fan-out opens at once (#3587): under the 16-handle cap of a process.
        self._pool = HandlePool(per_key=1, total=MAX_CONCURRENT)

    def close(self) -> None:
        """Close the idle handles - for a shutdown."""
        self._pool.close()

    @property
    def _by_name(self) -> dict[str, Process]:
        """The fan-out as the stack's process.csv declares it now, not as it did
        when the frontend started: a stack bootstrapped later, or restarted on
        another base port, is reached where it is (#2027)."""
        return {p.name: p for p in self._settings.facts().processes}

    @property
    def processes(self) -> tuple[str, ...]:
        return tuple(self._by_name)

    def _client(self, host: str, port: int) -> Any:
        """A connection to `host:port` as this server's service login, whose
        refusal names the variable that sets it - the inspection login's in
        inspection mode - and the process, not "gateway" (FRONTPY-6)."""
        from uqf_frontend.gateway import KolaGateway, service_login_variable

        at = Settings(
            host=host,
            port=port,
            timeout=self._settings.timeout,
            max_rows=self._settings.max_rows,
        )
        facts = self._settings.facts()
        gateway = process_of((host, port)) == process_of((facts.host, facts.port))
        user, password = self._settings.service_login
        # The credential's identity, not the password itself, keys the pool: a
        # handle is never reused across logins.
        login_id = (user, hashlib.sha256(password.encode()).hexdigest())
        return KolaGateway(
            at,
            pool=self._pool,
            pool_login=login_id,
            open_wait=self.OPEN_WAIT,
            # the gateway, which every view asks, has its own client's share
            max_open=None if gateway else self.MAX_OPEN,
            login=self._settings.service_login,
            login_variable=service_login_variable(self._settings),
            noun="process",
        )

    def one(self, process: str, program: str, *args: Any) -> ProcessResult:
        proc = self._by_name.get(process)
        if proc is None:
            return ProcessResult(process=process, ok=False, error="not a configured process")
        client = self._client(proc.host, proc.port)
        try:
            return ProcessResult(process=process, ok=True, value=client.call(program, *args))
        except Exception as exc:
            # Deliberately broad: any failure reaching one process is reported
            # against that process so the fan-out continues.
            return ProcessResult(process=process, ok=False, error=str(exc))

    def per_process(self, program: str, *args: Any) -> list[ProcessResult]:
        return concurrently(lambda name: self.one(name, program, *args), self.processes)

    def probe(self, host: str, port: int, program: str, *args: Any) -> ProcessResult:
        label = f"{host}:{port}"
        client = self._client(host, port)
        try:
            return ProcessResult(process=label, ok=True, value=client.call(program, *args))
        except Exception as exc:
            return ProcessResult(process=label, ok=False, error=str(exc))


class FakeFleet:
    """An in-process :class:`Fleet` for tests."""

    def __init__(self, responses: dict[str, Any] | None = None) -> None:
        #: process name -> value, or process name -> Exception to simulate a
        #: process being down. A callable is invoked with the call args, so a
        #: test can vary the answer by watermark.
        self.responses: dict[str, Any] = responses or {}
        self.calls: list[tuple[str, str, tuple[Any, ...]]] = []
        #: address ("host:port") or bare port -> value / Exception, for probe()
        self.probes: dict[Any, Any] = {}

    @property
    def processes(self) -> tuple[str, ...]:
        return tuple(self.responses)

    def one(self, process: str, program: str, *args: Any) -> ProcessResult:
        self.calls.append((process, program, args))
        value = self.responses.get(process)
        if isinstance(value, Exception):
            return ProcessResult(process=process, ok=False, error=str(value))
        if callable(value):
            value = value(*args)
        return ProcessResult(process=process, ok=True, value=value)

    def per_process(self, program: str, *args: Any) -> list[ProcessResult]:
        return [self.one(name, program, *args) for name in self.processes]

    def probe(self, host: str, port: int, program: str, *args: Any) -> ProcessResult:
        """Answers by ``host:port``, so a test can stage a specific address."""
        label = f"{host}:{port}"
        self.calls.append((label, program, args))
        value = self.probes.get(label, self.probes.get(port))
        if value is None:
            return ProcessResult(process=label, ok=False, error="connection refused")
        if isinstance(value, Exception):
            return ProcessResult(process=label, ok=False, error=str(value))
        return ProcessResult(process=label, ok=True, value=value)
