"""scripts/peachq/full_suite.py: --q and --keep mean the same from inside the copied tree."""

from __future__ import annotations

import importlib.util
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def _full_suite():
    spec = importlib.util.spec_from_file_location(
        "uqf_full_suite_args", REPO / "scripts/peachq/full_suite.py"
    )
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_a_relative_q_and_keep_are_made_absolute_and_a_command_name_is_left_alone(
    tmp_path, monkeypatch
):
    absolute = _full_suite().absolute
    monkeypatch.chdir(tmp_path)
    assert absolute("./bin/q", Path("work")) == (str(tmp_path / "bin/q"), tmp_path / "work")
    assert absolute("q", None) == ("q", None)
