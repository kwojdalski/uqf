"""monitor1's generated checks: a stale beat and a passed deadline per job process (#3609)."""

from __future__ import annotations

import csv

from uqs.paths import default_paths
from uqs.stack import monitor_checks, once


def test_rows_name_every_job_process_and_none_when_there_is_none():
    job = sorted(once.job_processes())[0]
    rows = monitor_checks.rows([job, "rdb1", "gateway1"])
    assert [r["metric"] for r in rows] == ["beatstale", "deadlinepassed"]
    assert {r["process"] for r in rows} == {job}
    assert [r["query"] for r in rows] == [
        ".qetl.metrics.beat_ok[]",
        ".qetl.metrics.deadline_ok[]",
    ]
    assert monitor_checks.rows(["rdb1", "gateway1"]) == []


def test_the_written_file_keeps_the_starter_rows_and_adds_ours(tmp_path, monkeypatch):
    paths = default_paths()
    target = tmp_path / "monitorconfig.csv"
    monkeypatch.setattr(type(paths), "generated_monitor_config", property(lambda self: target))
    job = sorted(once.job_processes())[0]
    assert monitor_checks.write_monitor_config(paths, [job, "rdb1"]) == 2
    got = list(csv.DictReader(target.read_text().splitlines(), delimiter="|"))
    assert list(got[0]) == list(monitor_checks.FIELDS)
    assert [r["family"] for r in got] == ["datadog", "uqf", "uqf"]
    assert got[1]["params"] == "`varname`cond!(`beatstale;`true)"
    assert got[1]["resultchecker"] == "truefalse"
