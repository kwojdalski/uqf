"""Talking to the processes of a stack that is not ours.

Everything an attachment reads or changes on a running TorQ process goes
through ONE operation: send a q lambda (python/uqs/src/uqs/attach/q/<op>.q) and
ONE JSON string argument, get one JSON string back. Reasons:

  * No q code is left behind on a shared process. A lambda sent over IPC runs
    and is gone; the only thing an attachment ever leaves in a process is its
    ownership record, `.uqfattach.owned`, written by the operations that
    change something and read by the ones that undo it.
  * No type guessing between Python and q. kola turns a Python str into a q
    symbol and a nested dict into whatever it likes; JSON text in and out
    sidesteps both, and every operation validates its own input.
  * The same seam is the test seam: `Ipc` is a Protocol, tests pass a scripted
    one, and failure injection wraps the real one.

A fresh connection per call: an attachment makes a handful of calls over
minutes, a held handle would go stale, and a connection holds one of the
process's inbound slots only for the length of the call.
"""

from __future__ import annotations

import json
import socket
import threading
from dataclasses import dataclass
from functools import cache
from importlib import resources
from typing import Any, Protocol

from uqs.attach.config import AttachmentError
from uqs.stack.runtime import kola_host

#: The credential uqs uses for the processes it starts on this machine (stack/channel.py).
LOCAL_USER = LOCAL_PASSWORD = "admin"


class IpcError(AttachmentError):
    """A process did not answer, or answered with a q error."""

    def __init__(
        self,
        endpoint: Endpoint,
        op: str,
        reason: str,
        refused: bool = False,
        *,
        unresponsive: bool = False,
    ) -> None:
        super().__init__(f"{endpoint.label} ({op}): {reason}")
        self.endpoint = endpoint
        self.op = op
        self.reason = reason
        #: the process refused the credential: it is up, and says no (#1651)
        self.refused = refused
        #: the call did not end within its bound (Bounded): the process holds the
        #: connection and says nothing - not an address that cannot be reached (#1684)
        self.unresponsive = unresponsive


@dataclass(frozen=True)
class Endpoint:
    procname: str
    host: str
    port: int
    #: a process uqs started on this machine (the publisher): asked with uqs's own
    #: credential, not the stack's
    local: bool = False

    @property
    def label(self) -> str:
        return f"{self.procname} at {self.host}:{self.port}"


class Ipc(Protocol):
    """What an attachment needs of a connection to a process."""

    def call(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
        """Run operation `op` on `endpoint`; the decoded JSON answer.

        Raises IpcError when the process cannot be reached or q raises.
        """
        ...


@cache
def source(op: str) -> str:
    """The lambda text of operation `op`: the .q file without its header
    comment (lines starting with `/` in column 0)."""
    text = resources.files("uqs.attach").joinpath("q", f"{op}.q").read_text(encoding="utf-8")
    body = "\n".join(line for line in text.splitlines() if not line.startswith("/")).strip()
    if not body.startswith("{"):
        raise AttachmentError(f"attach operation {op}.q must be one lambda")
    return body


class KolaIpc:
    """The real thing: kola, one connection per call."""

    def __init__(self, user: str, password: str, timeout_ms: int = 8000) -> None:
        self._user, self._password, self._timeout = user, password, timeout_ms

    def call(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
        import kola  # lazy: only the commands that talk to a stack need it

        host = endpoint.host
        user, password = (
            (LOCAL_USER, LOCAL_PASSWORD) if endpoint.local else (self._user, self._password)
        )
        try:
            socket.getaddrinfo(host, endpoint.port)
        except OSError:
            # said as what it is (#1651): a name discovery lists that this machine cannot resolve
            raise IpcError(
                endpoint, op, f"{endpoint.host} does not resolve from this machine"
            ) from None
        # kola's timeout is whole seconds, and 0 waits forever: milliseconds handed over as
        # they were made a 3 s probe a 50-minute one (#2877). A part second rounds up.
        seconds = max(1, -(-self._timeout // 1000))
        try:
            # IPv4, not the name: with a timeout kola tries only the first address, and this
            # machine's own name (as discovery lists every process) resolves to ::1 first
            # while q listens on IPv4 (M04).
            conn = kola.Q(
                kola_host(host, seconds), endpoint.port, user=user, passwd=password, timeout=seconds
            )
        except Exception as exc:  # noqa: BLE001 - kola raises its own, untyped, errors
            raise _failure(endpoint, op, exc, user, "cannot connect") from None
        try:
            answer = conn.sync(source(op), json.dumps(request))
        except Exception as exc:  # noqa: BLE001
            # kola connects on the first call, so a refused credential surfaces here
            raise _failure(endpoint, op, exc, user, "q error") from None
        finally:
            _close(conn)
        try:
            decoded = json.loads(answer)
        except TypeError, ValueError:
            raise IpcError(
                endpoint, op, f"answered something other than JSON: {answer!r:.80}"
            ) from None
        if not isinstance(decoded, dict):
            raise IpcError(endpoint, op, f"answered JSON that is not an object: {answer!r:.80}")
        return decoded


class Bounded:
    """An Ipc whose every call ends within `seconds`, answered or not (#1684).

    kola's own timeout bounds the TCP connect, not the wait for an answer: a
    process that accepts the connection and never answers - a q still inside its
    startup script, whose port the OS already accepts on - holds the call
    forever. So the call runs on a daemon thread and is waited on for at most
    `seconds`; past that it raises IpcError(unresponsive=True). The abandoned
    thread keeps its socket until the process answers or uqs exits - the price
    of a bound that does not depend on kola, whose timeout cannot reach q on
    localhost on every machine (KolaIpc's comment).
    """

    def __init__(self, inner: Ipc, seconds: float, slow: dict[str, float] | None = None) -> None:
        # `slow`: operations allowed longer than `seconds` - a reload of a large
        # database answers in minutes, and still must answer in the end.
        self.inner, self.seconds, self.slow = inner, seconds, slow or {}

    def call(self, endpoint: Endpoint, op: str, request: dict[str, Any]) -> dict[str, Any]:
        seconds = self.slow.get(op, self.seconds)
        box: dict[str, Any] = {}

        def run() -> None:
            try:
                box["answer"] = self.inner.call(endpoint, op, request)
            except BaseException as exc:  # noqa: BLE001 - re-raised on the caller's thread
                box["error"] = exc

        worker = threading.Thread(target=run, name=f"uqs-ipc-{op}", daemon=True)
        worker.start()
        worker.join(seconds)
        if worker.is_alive():
            raise IpcError(
                endpoint,
                op,
                f"did not answer within {seconds:g}s",
                unresponsive=True,
            )
        if "error" in box:
            raise box["error"]
        return box["answer"]


def _failure(endpoint: Endpoint, op: str, exc: Exception, user: str, what: str) -> IpcError:
    """kola's error as an IpcError: a refused credential said as that (#1651) - the
    process is up and says no - not as a process that does not answer."""
    if type(exc).__name__ == "KolaAuthError":
        return IpcError(
            endpoint, op, f"the credential of user {user!r} was refused ({_clean(exc)})", True
        )
    return IpcError(endpoint, op, f"{what}: {_clean(exc)}")


def _clean(exc: Exception) -> str:
    return str(exc).replace("Internal Server Error - ", "").strip() or type(exc).__name__


def _close(conn: Any) -> None:
    try:
        conn.disconnect()
    except Exception:  # noqa: BLE001, S110 - closing a dead connection is not an error
        pass
