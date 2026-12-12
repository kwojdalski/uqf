"""The compression-config generator checks its CSV with TorQ's own loader (D11)."""

from __future__ import annotations

import importlib.util
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
_SPEC = importlib.util.spec_from_file_location(
    "compression_config", REPO / "scripts" / "generate" / "compression_config.py"
)
assert _SPEC and _SPEC.loader
cc = importlib.util.module_from_spec(_SPEC)
sys.modules["compression_config"] = cc
_SPEC.loader.exec_module(cc)


def _run_with(monkeypatch, stdout: str, returncode: int, seen: list[str]) -> None:
    monkeypatch.setattr(cc, "_interpreter", lambda: (Path("q"), {}))

    def fake(*args, **kwargs):
        seen.append(kwargs["input"])
        return subprocess.CompletedProcess(args, returncode, stdout, "")

    monkeypatch.setattr(cc.subprocess, "run", fake)


def test_compress_q_is_loaded_by_a_path_with_no_checkout_directory_in_it(monkeypatch):
    """q's \\l takes no path with a space, and a checkout may sit under one."""
    seen: list[str] = []
    _run_with(monkeypatch, "compress.q loaded\nrows 3\n", 0, seen)
    assert cc.torq_check("a,b\n") == 3
    assert "\\l lib/torq/code/common/compress.q" in seen[0]
    assert str(REPO) not in seen[0].split(".cmp.inputcsv")[0]


def test_a_failure_to_load_compress_q_is_not_reported_as_torqs_refusal(monkeypatch):
    _run_with(monkeypatch, "", 1, [])
    with pytest.raises(SystemExit, match="could not load TorQ's compress.q"):
        cc.torq_check("a,b\n")


def test_a_refusal_by_checkcsv_is_still_torqs(monkeypatch):
    _run_with(monkeypatch, "compress.q loaded\nbad row\n", 1, [])
    with pytest.raises(SystemExit, match="would refuse this compressionconfig.csv"):
        cc.torq_check("a,b\n")
