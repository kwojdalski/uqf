"""The pool of idle IPC handles the gateway client and the fleet's keep, and the budget
of open ones they share per process.

A handle goes back here only after a query that succeeded (the caller closes any
that failed), waits at most :data:`IDLE_TTL` seconds, and is closed explicitly -
on expiry, when the pool is full, or at shutdown - never left to the garbage
collector (O01: a per-call client's socket lived until a generation-2 collection,
and a process caps its handles at 16). A handle is keyed by (process, login) - where
it goes and who it logged in as - so it is never reused across addresses or credentials.
"""

from __future__ import annotations

import socket
import threading
import time
import weakref
from collections import defaultdict
from collections.abc import Callable, Hashable
from typing import Any

#: How long an idle handle may wait before it is closed. A constant, not a setting.
IDLE_TTL = 30.0


def close_handle(q: Any) -> None:
    try:
        q.disconnect()
    except Exception:  # pragma: no cover - disconnect failure is not actionable
        pass


def process_of(address: tuple[str, int]) -> tuple[str, int]:
    """The process at `address`, one name for every way this machine is spelled: the
    gateway's own setting and process.csv need not spell it alike."""
    host = address[0].strip().lower().rstrip(".")
    here = {"", "localhost", "127.0.0.1", "::1", socket.gethostname().lower()}
    return ("localhost" if host in here else host), address[1]


class Budget:
    """How many handles this server may have in use on one process at once."""

    def __init__(self, limit: int) -> None:
        self.limit = limit
        self.held = 0
        self._free = threading.Condition()

    def acquire(self, timeout: float) -> bool:
        with self._free:
            if not self._free.wait_for(lambda: self.held < self.limit, timeout):
                return False
            self.held += 1
            return True

    def release(self) -> None:
        with self._free:
            self.held -= 1
            self._free.notify()


#: Every (process, kind of client)'s budget while some call holds or waits for it,
#: whichever client the call is of (#3613): weak, so an address nothing asks any more
#: leaves nothing behind.
_budgets: weakref.WeakValueDictionary[Hashable, Budget] = weakref.WeakValueDictionary()
_pools: weakref.WeakSet[HandlePool] = weakref.WeakSet()
_registry = threading.Lock()


def budget_of(share: Hashable, limit: int) -> Budget:
    """The one budget of `share`, a process and the kind of client asking it. The caller
    keeps the reference while it uses it."""
    with _registry:
        budget = _budgets.get(share)
        if budget is None:
            budget = _budgets[share] = Budget(limit)
        return budget


def make_room(process: tuple[str, int], idle: int) -> None:
    """Close idle handles to `process`, any client's and login's, until at most `idle` wait:
    one held for another login would count beside the handle about to be opened."""
    with _registry:
        pools = list(_pools)
    for pool in pools:
        idle -= pool.trim(process, idle)


class HandlePool:
    """Idle handles by key: at most `per_key` of each, `total` in all."""

    def __init__(
        self,
        per_key: int,
        total: int,
        ttl: float = IDLE_TTL,
        clock: Callable[[], float] = time.monotonic,
        close: Callable[[Any], None] = close_handle,
    ) -> None:
        self._per_key, self._total, self._ttl = per_key, total, ttl
        self._clock, self._close = clock, close
        self._idle: dict[Hashable, list[tuple[float, Any]]] = defaultdict(list)
        self._lock = threading.Lock()
        self._timer: threading.Timer | None = None
        with _registry:
            _pools.add(self)

    def __len__(self) -> int:
        with self._lock:
            return sum(len(v) for v in self._idle.values())

    def take(self, key: Hashable) -> Any | None:
        """An idle handle for `key`, or None when the caller must open one."""
        with self._lock:
            expired = self._expire()
            held = self._idle.get(key)
            q = held.pop()[1] if held else None
        for e in expired:
            self._close(e)
        return q

    def give(self, key: Hashable, q: Any) -> None:
        """Keep `q` for `key`, or close it when the key or the pool is full."""
        with self._lock:
            expired = self._expire()
            full = len(self._idle[key]) >= self._per_key or (
                sum(len(v) for v in self._idle.values()) >= self._total
            )
            if not full:
                self._idle[key].append((self._clock(), q))
                self._arm()
        for e in expired:
            self._close(e)
        if full:
            self._close(q)

    def trim(self, process: tuple[str, int], keep: int) -> int:
        """Close the idle handles to `process` past the first `keep`; how many stay."""
        kept, gone = 0, []
        with self._lock:
            for key, held in self._idle.items():
                if isinstance(key, tuple) and key[0] == process:
                    here = held[-(keep - kept) :] if keep > kept else []  # the newest stay
                    gone += [q for _, q in held[: len(held) - len(here)]]
                    self._idle[key] = here
                    kept += len(here)
        for q in gone:
            self._close(q)
        return kept

    def reap(self) -> None:
        """Close every handle idle past the TTL."""
        with self._lock:
            expired = self._expire()
            if any(self._idle.values()):
                self._arm()
        for e in expired:
            self._close(e)

    def close(self) -> None:
        """Close every idle handle - for a shutdown."""
        with self._lock:
            held = [q for v in self._idle.values() for _, q in v]
            self._idle.clear()
            if self._timer is not None:
                self._timer.cancel()
                self._timer = None
        for q in held:
            self._close(q)

    def _expire(self) -> list[Any]:
        """Take out (under the lock) the handles past the TTL; the caller closes them."""
        cutoff = self._clock() - self._ttl
        gone = []
        for key in list(self._idle):
            keep = [(t, q) for t, q in self._idle[key] if t > cutoff]
            gone += [q for t, q in self._idle[key] if t <= cutoff]
            if keep:
                self._idle[key] = keep
            else:
                del self._idle[key]
        return gone

    def _arm(self) -> None:
        """Wake once after the TTL, so a handle nobody asks for is still closed."""
        if self._timer is None:
            self._timer = threading.Timer(self._ttl + 1, self._wake)
            self._timer.daemon = True
            self._timer.start()

    def _wake(self) -> None:
        with self._lock:
            self._timer = None
        self.reap()
