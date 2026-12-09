"""What a start line gains through torq.sh's `-extras` (split from stack/runtime.py)."""

from __future__ import annotations

from uqs.stack import no_lock as no_lock_run
from uqs.stack.no_lock import NoLock

#: What `trace=True` appends to each start line, through torq.sh's `-extras`:
#: the flag uqf's process scripts read to switch source-query tracing on before
#: their first source request, as torq_backfill.q always has (#2675).
TRACE_EXTRAS = ("-trace",)


def flags(trace: bool, no_lock: NoLock | None = None) -> tuple[str, ...]:
    """What a start line gains through `-extras`: `-trace`, and `-no_lock` with its
    `-lock_reason` when `no_lock` asks (stack/no_lock.py, #3484)."""
    return (*(TRACE_EXTRAS if trace else ()), *no_lock_run.flags(no_lock))


def argv(trace: bool, no_lock: NoLock | None = None) -> list[str]:
    """torq.sh's `-extras` for a start or restart: `flags`, or nothing."""
    extras = flags(trace, no_lock)
    return ["-extras", *extras] if extras else []
