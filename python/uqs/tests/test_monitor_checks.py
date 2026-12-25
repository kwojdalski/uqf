"""monitor1's generated checks: a stale beat and a passed deadline per job process (#3609)."""

from __future__ import annotations

import csv
import dataclasses

from uqs.paths import default_paths
from uqs.stack import backfill, monitor_checks, once


def test_rows_name_every_job_process_and_none_when_there_is_none():
    job = sorted(once.job_processes())[0]
    rows = monitor_checks.rows([job, "rdb1", "gateway1"])
    assert [r["metric"] for r in rows] == ["beatstale", "deadlinepassed"]
    assert {r["process"] for r in rows} == {job}
    assert [r["query"] for r in rows] == [
        ".qetl.metrics.beat_ok",
        ".qetl.metrics.deadline_ok",
    ]
    assert monitor_checks.rows(["rdb1", "gateway1"]) == []


def test_the_written_file_keeps_the_starter_rows_and_adds_ours(tmp_path, monkeypatch):
    paths = default_paths()
    target = tmp_path / "monitorconfig.csv"
    monkeypatch.setattr(type(paths), "generated_monitor_config", property(lambda self: target))
    job = sorted(once.job_processes())[0]
    process_rows = [
        {"procname": job, "proctype": "metrics", "startwithall": "1"},
        {"procname": "rdb1", "proctype": "rdb", "startwithall": "1"},
    ]
    assert monitor_checks.write_monitor_config(paths, process_rows) == 2
    got = list(csv.DictReader(target.read_text().splitlines(), delimiter="|"))
    assert list(got[0]) == list(monitor_checks.FIELDS)
    assert [r["family"] for r in got] == ["datadog", "uqf", "uqf"]
    assert got[1]["params"] == "`varname`cond!(`beatstale;`true)"
    assert got[1]["resultchecker"] == "truefalse"


def _site(tmp_path, csv_text):
    """default_paths() over a starter pack of our own: a monitorconfig.csv and a monitor.q."""
    app = tmp_path / "app"
    paths = dataclasses.replace(default_paths(), torqapphome=app, torqdata=tmp_path)
    (app / "appconfig" / "settings").mkdir(parents=True)
    (app / "appconfig" / "monitorconfig.csv").write_text(csv_text)
    (app / "appconfig" / "settings" / "monitor.q").write_text("CONNECTIONS:`rdb`feed`metrics\n")
    return paths, paths.generated_monitor_config


def test_checks_name_only_processes_monitor1_connects_to(tmp_path):
    header = "|".join(monitor_checks.FIELDS) + "\n"
    paths, target = _site(tmp_path, header)
    job, worker = sorted(once.job_processes())[0], sorted(backfill.backfill_workers().values())[0]
    process_rows = [
        {"procname": job, "proctype": "metrics", "startwithall": "1"},
        {"procname": worker, "proctype": "backfill", "startwithall": "0"},
    ]
    assert monitor_checks.write_monitor_config(paths, process_rows) == 2
    got = list(csv.DictReader(target.read_text().splitlines(), delimiter="|"))
    assert {r["process"] for r in got} == {job}


def test_checks_name_only_processes_the_start_brings_up(tmp_path):
    paths, target = _site(tmp_path, "|".join(monitor_checks.FIELDS) + "\n")
    first, second = sorted(once.job_processes())[:2]
    process_rows = [
        {"procname": first, "proctype": "metrics", "startwithall": "1"},
        {"procname": second, "proctype": "metrics", "startwithall": "0"},
    ]
    monitor_checks.write_monitor_config(paths, process_rows)
    got = list(csv.DictReader(target.read_text().splitlines(), delimiter="|"))
    assert {r["process"] for r in got} == {first}
    monitor_checks.write_monitor_config(paths, process_rows, selected=[second])
    got = list(csv.DictReader(target.read_text().splitlines(), delimiter="|"))
    assert {r["process"] for r in got} == {second}


def test_a_site_row_with_a_q_string_is_kept_verbatim(tmp_path):
    row = 'site|cnt|rdb1|{count x}"trade"|truefalse|`varname`cond!(`c;`true)|0D00:01|0D00:00:05'
    paths, target = _site(tmp_path, "|".join(monitor_checks.FIELDS) + "\n" + row + "\n")
    monitor_checks.write_monitor_config(paths, [])
    assert target.read_text().splitlines()[1] == row


def test_a_site_row_with_a_trailing_separator_is_read_as_torq_reads_it(tmp_path):
    """Its ninth, empty cell failed the bootstrap with a ValueError (hunt 1225)."""
    row = "site|cnt|rdb1|f|truefalse|`c|0D00:01|0D00:00:05"
    paths, target = _site(tmp_path, "|".join(monitor_checks.FIELDS) + "\n" + row + "|\n")
    monitor_checks.write_monitor_config(paths, [])
    assert target.read_text().splitlines()[1] == row
