"""What a command prints and exports: stored text as markup, an export that
wrote nothing or lost a column, a document out of order or doubled (#3183).

Every store and process is stubbed: nothing here connects or writes into the tree.
"""

from __future__ import annotations

import csv
import json
import sys
from types import SimpleNamespace

import pytest
from plain_cli import PlainRunner

from uqs.cli.entry import app


def _run(monkeypatch, *argv: str):
    monkeypatch.setattr(sys, "argv", ["uqs", *argv])  # what json_requested reads
    return PlainRunner().invoke(app, list(argv), env={"COLUMNS": "300"})


@pytest.fixture
def process_row(monkeypatch):
    from uqs.stack import procs

    row = {"procname": "rdb1", "port": "6052", "startwithall": "1", "extras": "-x [/opt/x]"}
    monkeypatch.setattr(procs, "get_process_config", lambda paths, proc, **kw: dict(row))
    return row


def test_config_show_field_export_writes_the_field(monkeypatch, tmp_path, process_row):
    """CLI2-1: `config show PROC FIELD --export F` printed the value and wrote nothing;
    stdout stays the value alone, for `$(...)`."""
    out = tmp_path / "f.csv"
    result = _run(monkeypatch, "config", "show", "rdb1", "port", "--export", str(out))
    assert result.exit_code == 0, result.output
    assert result.stdout == "6052\n"
    assert list(csv.DictReader(out.open())) == [{"field": "port", "value": "6052"}]


def test_config_show_json_types_its_fields_as_process_list_does(monkeypatch, process_row):
    """CLI2-2: a port a number, startwithall a flag - as `process list --json`."""
    doc = json.loads(_run(monkeypatch, "config", "show", "rdb1", "--json").stdout)
    values = {f["field"]: f["value"] for f in doc["fields"]}
    assert values["port"] == 6052 and values["startwithall"] is True
    doc = json.loads(_run(monkeypatch, "config", "show", "rdb1", "port", "--json").stdout)
    assert doc["value"] == 6052


def test_schema_pattern_export_keeps_whose_columns_they_are(monkeypatch, tmp_path):
    """CLI2-7: a pattern matching two tables exported their columns without the table."""
    from uqs.checks import schema_view

    col = {"column": "sym", "type": "symbol", "q": "s", "attribute": ""}
    monkeypatch.setattr(schema_view, "match_tables", lambda pat, port, host, **kw: ["ta", "tb"])
    monkeypatch.setattr(schema_view, "columns", lambda name, port, host, **kw: [dict(col)])
    monkeypatch.setattr(schema_view, "resolve_port", lambda paths, proc, base: 6052)
    out = tmp_path / "cols.csv"
    result = _run(monkeypatch, "schema", "rdb1", "t*", "--export", str(out))
    assert result.exit_code == 0, result.output
    assert [r["table"] for r in csv.DictReader(out.open())] == ["ta", "tb"]


def test_a_json_export_that_fails_prints_one_document(monkeypatch, tmp_path, process_row):
    """CLI2-8: the document was printed, then the export's refusal as a second one."""
    from uqs.stack import table_export

    def fail(rows, path):
        raise table_export.UqsError("disk full")

    monkeypatch.setattr(table_export, "export_table", fail)
    result = _run(
        monkeypatch, "config", "show", "rdb1", "--json", "--export", str(tmp_path / "f.csv")
    )
    assert result.exit_code == 1
    assert json.loads(result.stdout) == {"ok": False, "error": "disk full"}


def test_remove_json_carries_the_regeneration_it_points_to(monkeypatch):
    """CLI2-10: --json captured the failed regeneration's report away, and the
    refusal still said "fix what is reported above"."""
    import uqs.cli.job.remove as remove_cli
    from uqs.cli.common.shared import console

    removal = SimpleNamespace(name="zz_job", deletes=[], rewrites=[], notes=[], references=[],
                              render=lambda: "", apply=lambda root: None)  # fmt: skip
    monkeypatch.setattr(remove_cli, "plan_removal", lambda root, name, force=False: removal)

    def regenerate(root):
        console.print("GENERATOR ERROR: src/etl/jobs.q line 4")
        return False

    monkeypatch.setattr(remove_cli, "report_regeneration", regenerate)
    result = _run(monkeypatch, "job", "remove", "zz_job", "--json", "--yes")
    assert result.exit_code == 1
    doc = json.loads(result.stdout)
    assert doc["ok"] is False and "reported above" not in doc["error"]
    assert doc["regeneration"] == ["GENERATOR ERROR: src/etl/jobs.q line 4"]


def test_stored_text_is_shown_as_text_not_markup(monkeypatch):
    """CLI2-16: a reason or a fact holding `[/data/hdb]` crashed the listing."""
    from uqs.stack import runs, snapshots

    reason = "moved HDB to [/data/hdb] [red]now[/red]"
    monkeypatch.setattr(snapshots, "listing", lambda paths, dataset=None: [{
        "snapshot_id": "s1", "kind": "markout", "datasets": ["fx_markout"], "digest": "d",
        "created_at": "2026-09-13T00:00:00", "actor": "kw", "reason": reason, "digest_ok": True,
    }])  # fmt: skip
    result = _run(monkeypatch, "data", "snapshot", "list")
    assert result.exit_code == 0, result.exception
    assert "[/data/hdb] [red]now[/red]" in result.stdout

    run_id = "0a1b2c3d-0000-0000-0000-000000000000"
    row = {"run_id": run_id, "worker": "w", "dataset": "d", "status": "completed",
           "range_from": "2026-09-13T00:00:00", "range_to": "2026-09-14T00:00:00"}  # fmt: skip
    fact = {"run_id": run_id, "dataset": "d", "range_from": "", "range_to": "",
            "label": "source", "text": "[red]v2[/red] from [/mnt/src]"}  # fmt: skip
    monkeypatch.setattr(runs, "show", lambda paths, run_id, **kw: ([row], [fact]))
    result = _run(monkeypatch, "job", "runs", "show", run_id)
    assert result.exit_code == 0, result.exception
    assert "[red]v2[/red] from [/mnt/src]" in result.stdout


def test_config_show_prints_a_value_as_text(monkeypatch, process_row):
    """CLI2-16: a process.csv value holding `[/opt/x]` was read as a closing tag."""
    result = _run(monkeypatch, "config", "show", "rdb1")
    assert result.exit_code == 0, result.exception
    assert "-x [/opt/x]" in result.stdout


def test_an_empty_listing_says_so(monkeypatch):
    """CLI2-18: an empty listing printed one blank line."""
    from uqs.stack import listing

    monkeypatch.setattr(listing, "list_items", lambda paths, kind, base_port=None: [])
    result = _run(monkeypatch, "config", "list")
    assert result.exit_code == 0, result.output
    assert result.stdout.strip() == "no overrides"


def test_config_history_json_follows_the_sort(monkeypatch):
    """CLI2-19: --sort ordered the table and left the --json pushes as received."""
    import uqs.cli.target.target_config as target_config

    pushes = [{"push_id": f"p{i}", "created": "2026-09-01", "file_count": n, "total_bytes": n}
              for i, n in ((1, 1), (2, 9), (3, 5))]  # fmt: skip
    answer = {"dest": "/srv", "pushes": pushes, "total": 3, "truncated": False, "pruned": []}
    monkeypatch.setattr(target_config, "_call", lambda work, name: answer)
    argv = ["target", "config", "history", "t1", "--sort", "files", "--reverse", "--json"]
    doc = json.loads(_run(monkeypatch, *argv).stdout)
    assert [p["push_id"] for p in doc["pushes"]] == ["p2", "p3", "p1"]
