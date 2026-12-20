"""Why monitor1's heartbeat query failed, by what `uqs status` can say of it (#3509, Y03)."""

from __future__ import annotations


def heartbeat_failure(exc: BaseException) -> str:
    """Why a heartbeat query failed, by what `uqs status` can say of it: "reset" (the
    handshake was dropped - what a process at its licence connection cap does),
    "refused" (nothing listening), "timeout" (it did not answer in time: busy, or
    still loading), "access" (the login was refused) or "error"."""
    # A refused q login is told by its type - kola's KolaAuthError says only "Wrong credential."
    if "auth" in type(exc).__name__.lower():
        return "access"
    low = str(exc).lower()
    # kola's own timeouts: the socket read's EAGAIN ("Resource temporarily unavailable
    # (os error 35)", 11 on Linux), or "Not Connected." when the first query timed out
    slow = ("timed out", "timeout", "temporarily unavailable", "would block", "not connected")
    if isinstance(exc, TimeoutError) or any(w in low for w in slow):
        return "timeout"
    if "refused" in low or "failed to connect" in low:
        return "refused"
    if "reset" in low or "broken pipe" in low:
        return "reset"
    if any(w in low for w in ("access", "denied", "login", "auth")):
        return "access"
    return "error"
