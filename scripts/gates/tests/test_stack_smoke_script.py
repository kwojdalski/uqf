"""`scripts/gates/stack_smoke.py`'s restart: the base port reaches the stop and
the start, and a failed one stops the smoke (#3187, GATES-12).

No stack is started: `_stack`, the one call that runs `uqs`, is replaced.
"""

from __future__ import annotations

import importlib.util
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
_SPEC = importlib.util.spec_from_file_location(
    "stack_smoke_script", REPO / "scripts" / "gates" / "stack_smoke.py"
)
assert _SPEC and _SPEC.loader
smoke = importlib.util.module_from_spec(_SPEC)
sys.modules["stack_smoke_script"] = smoke
_SPEC.loader.exec_module(smoke)


def _fake(monkeypatch, rcs: dict[str, int]) -> list[tuple[str, ...]]:
    calls: list[tuple[str, ...]] = []

    def stack(*args: str) -> subprocess.CompletedProcess[str]:
        calls.append(args)
        return subprocess.CompletedProcess(args, rcs.get(args[0], 0), "", f"{args[0]} broke\n")

    monkeypatch.setattr(smoke, "_stack", stack)
    return calls


def test_the_base_port_reaches_the_stop_and_the_start(monkeypatch):
    calls = _fake(monkeypatch, {})
    assert smoke._restart(6150) is None
    assert calls == [("stop", "--base-port", "6150"), ("start", "--base-port", "6150")]


def test_a_failed_stop_is_reported_and_nothing_is_started(monkeypatch):
    calls = _fake(monkeypatch, {"stop": 1})
    assert smoke._restart(6150) == "`uqs stop --base-port 6150` exited 1: stop broke"
    assert [c[0] for c in calls] == ["stop"]


def test_a_failed_start_fails_the_smoke_before_it_watches(monkeypatch, capsys):
    _fake(monkeypatch, {"start": 2})
    monkeypatch.setattr(
        smoke, "_running", lambda *a: (_ for _ in ()).throw(AssertionError("probed"))
    )
    monkeypatch.setattr(sys, "argv", ["stack_smoke.py", "--port", "6150"])
    assert smoke.main() == 1
    assert "FAILED: `uqs start --base-port 6150` exited 2: start broke" in capsys.readouterr().out


def test_the_default_base_port_is_the_runtime_s_whose_paths_are_watched(monkeypatch, capsys):
    """`--port` defaulted to uqf's base port while the paths followed UQS_RUNTIME,
    so another runtime's smoke restarted and probed the uqf stack (GATES-14)."""
    from uqs.runtimes import RUNTIMES

    other = next(name for name in RUNTIMES if name != next(iter(RUNTIMES)))
    monkeypatch.setenv("UQS_RUNTIME", other)
    calls = _fake(monkeypatch, {"start": 2})
    monkeypatch.setattr(sys, "argv", ["stack_smoke.py"])
    assert smoke.main() == 1
    port = str(RUNTIMES[other].base_port)
    assert calls[0] == ("stop", "--base-port", port), calls


def test_rows_are_counted_on_rdb1s_resolved_port(monkeypatch):
    """The count went to base+2 whatever rdb1's resolved port was (health #10)."""
    seen: list[int] = []
    monkeypatch.setattr(smoke, "_running", lambda *a: {"rdb1"})
    monkeypatch.setattr(smoke.listing, "configured_ports", lambda *a: {"rdb1": "6177"})
    monkeypatch.setattr(smoke, "_row_counts", lambda tables, port: seen.append(port) or {})
    monkeypatch.setattr(smoke.time, "sleep", lambda s: None)
    monkeypatch.setattr(sys, "argv", ["stack_smoke.py", "--port", "6150", "--no-restart"])
    smoke.main()
    assert seen == [6177]
