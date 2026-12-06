"""The end-of-day fence `uqs data replay` asks of q (stack/replay_fence.py)."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

from uqs.interpreter import q_interpreter
from uqs.paths import UqsError
from uqs.stack import replay_fence

UQF_ROOT = Path(__file__).resolve().parents[3]


def test_a_fence_that_does_not_answer_in_time_is_a_refusal(monkeypatch):
    """STACKB-19: a slow q was a TimeoutExpired traceback, not a refusal."""

    def slow(cmd, **kw):
        raise subprocess.TimeoutExpired(cmd, kw["timeout"])

    monkeypatch.setattr(replay_fence, "q_interpreter", lambda: Path("q"))
    monkeypatch.setattr(replay_fence.subprocess, "run", slow)
    with pytest.raises(UqsError, match="did not answer within 60s - nothing was replayed"):
        replay_fence.replayable_days(["2026.01.02"], Path("/data/hdb"), None)


def test_the_fence_loads_in_a_checkout_whose_path_has_a_space(monkeypatch, tmp_path):
    """STACKB-17: `\\l` splits at a space, so the fence was never loaded from a
    checkout such as "my checkout"; it is loaded relative to the root now."""
    if q_interpreter(os.environ) is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    root = tmp_path / "my checkout"
    eod = root / "src" / "etl" / "core"
    eod.mkdir(parents=True)
    os.symlink(UQF_ROOT / "src" / "etl" / "core" / "io_hdb_eod.q", eod / "io_hdb_eod.q")
    monkeypatch.setattr(replay_fence, "repo_root", lambda: root)
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    assert replay_fence.replayable_days(["2026.01.02"], hdb, None) == frozenset({"2026.01.02"})
