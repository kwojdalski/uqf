"""q's `.j.j` writes U+2028 and NEL raw inside a string, and `str.splitlines` ends a line at
each: the JSON a command read was cut in two (hunt 1225). Only a newline ends q's line."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

from uqs import timerange
from uqs.paths import default_paths
from uqs.stack import (
    dataset_verify,
    hdb_alter,
    hdb_compression,
    hdb_layout,
    hdb_locks,
    hdb_sample,
    hdb_sym,
    segments,
)


def _said(prefix: str = "", **doc) -> subprocess.CompletedProcess[str]:
    """What a q script prints: some loading noise, its one JSON line, DONE."""
    line = prefix + json.dumps(doc, ensure_ascii=False)
    return subprocess.CompletedProcess([], 0, f"loading\n{line}\nDONE\n", "")


@pytest.fixture(params=["\u2028", "\x85"], ids=["U+2028", "NEL"])
def name(request) -> str:
    return f"a{request.param}b"


def test_a_report_holding_a_unicode_separator_is_read_whole(name):
    assert hdb_sym.parse(_said(hdb=name))["hdb"] == name
    assert hdb_alter.parse(_said(hdb=name), "here")["hdb"] == name
    report = _said("report|", sort_checked=True, hdb=name)
    assert hdb_compression.parse(report, "")["hdb"] == name
    layout = _said("layout|", problems=[], segmented=False, tables=[name], partitions=[])
    assert hdb_layout.parse(layout.stdout, "", Path("/hdb")).tables == [name]


def test_so_is_the_answer_of_a_q_run_here(name, monkeypatch):
    for module in (hdb_locks, dataset_verify, segments):
        monkeypatch.setattr(module, "q_interpreter", lambda env=None: Path("q"))

    def answers(said):
        monkeypatch.setattr(subprocess, "run", lambda *a, **kw: said)

    paths = default_paths()
    answers(_said(hdb=name))
    assert hdb_locks.run(paths, "/hdb", free=False)["hdb"] == name
    answers(_said("ROW|", hdb=name))
    assert hdb_sample._run(paths, Path("q"), {}, [], "ROW|") == {"hdb": name}
    answers(_said(segments._MARK, ok=True, result=[name]))
    assert segments.listing(paths) == [name]
    monkeypatch.setattr(dataset_verify.source_settings, "q_load", lambda paths: ([], {}))
    answers(_said(dataset_verify._MARK, checks=[], dataset=name))
    window = timerange.resolve("2026-09-11", "2026-09-14")
    assert dataset_verify.verify(paths, "demo_deals", {}, window)["dataset"] == name
