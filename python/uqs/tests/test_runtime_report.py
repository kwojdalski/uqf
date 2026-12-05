"""`uqs runtime list` and `uqs runtime diff` (#763). The guide's runtime
table is held to the declarations by test_runtime_declarations.py."""

from __future__ import annotations

import json
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.common.pipelines import pipelines_only
from uqs.paths import UqsError, paths_for_root
from uqs.runtimes import DEFAULT_RUNTIME, RUNTIMES
from uqs.stack import alive, runtime_report

ROOT = Path(__file__).resolve().parents[3]
runner = CliRunner()


@pytest.fixture(autouse=True)
def _nothing_running(monkeypatch):
    """The listing asks the OS what is up; nothing is, here."""
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())


def _rows(monkeypatch, selected: str | None = None):
    if selected is None:
        monkeypatch.delenv("UQS_RUNTIME", raising=False)
    else:
        monkeypatch.setenv("UQS_RUNTIME", selected)
    return {r["runtime"]: r for r in runtime_report.list_runtimes(paths_for_root(ROOT))}


def test_every_declared_runtime_is_listed_in_declaration_order(monkeypatch):
    assert list(_rows(monkeypatch)) == list(RUNTIMES)


def test_the_default_and_the_selected_runtime_are_marked(monkeypatch):
    rows = _rows(monkeypatch, "torq")
    assert [n for n, r in rows.items() if r["default"]] == [DEFAULT_RUNTIME]
    assert [n for n, r in rows.items() if r["selected"]] == ["torq"]
    assert [n for n, r in _rows(monkeypatch).items() if r["selected"]] == [DEFAULT_RUNTIME]


def test_torq_is_the_starter_pack_alone(monkeypatch):
    torq = _rows(monkeypatch)["torq"]
    assert (torq["tables"], torq["layers"]) == (3, ["TorQ", "starter pack"])
    assert torq["data_dir"] == "output/uqs-torq" and torq["base_port"] == RUNTIMES["torq"].base_port


def test_data_dir_is_where_the_data_is_when_uqs_data_root_moves_it(monkeypatch, tmp_path):
    """A deployed release sets UQS_DATA_ROOT: the listing names the directory
    each runtime uses there, not output/<dir>, so it agrees with `data` (#2467)."""
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path))
    for name, row in _rows(monkeypatch).items():
        assert row["data_dir"] == str(tmp_path / RUNTIMES[name].data_dir), name


def test_running_counts_only_this_runtimes_processes(monkeypatch):
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: {"rdb1", "fxfeed1"})
    rows = _rows(monkeypatch)
    assert rows["uqf"]["running"] == 2
    assert rows["torq"]["running"] == 1, "fxfeed1 is not a torq process"


def test_the_diff_says_what_uqf_adds_to_the_starter_pack():
    d = runtime_report.diff(ROOT, "uqf", "torq", pipelines_only())
    assert all(not side["only_b"] for side in d.values()), "torq adds nothing of its own"
    assert "fx_orderbook" in d["tables"]["only_a"]
    assert "fxfeed1" in d["processes"]["only_a"]
    assert d["layers"]["only_a"] == ["uqf service layer"]
    assert d["commands"]["only_a"] == sorted(pipelines_only())
    assert "job backfill" in d["commands"]["only_a"]


def test_a_runtime_diffed_with_itself_differs_in_nothing():
    d = runtime_report.diff(ROOT, "fx", "fx")
    assert all(not v for side in d.values() for v in side.values())


def test_an_unknown_runtime_is_refused_naming_the_real_ones():
    with pytest.raises(UqsError, match="'nope' is not a runtime - choose from uqf, torq"):
        runtime_report.diff(ROOT, "uqf", "nope")


def test_both_commands_print_json(monkeypatch):
    monkeypatch.delenv("UQS_RUNTIME", raising=False)
    listed = runner.invoke(cli.app, ["runtime", "list", "--json"])
    assert listed.exit_code == 0, listed.output
    assert [r["runtime"] for r in json.loads(listed.stdout)["runtimes"]] == list(RUNTIMES)
    diffed = runner.invoke(cli.app, ["runtime", "diff", "uqf", "torq", "--json"])
    assert diffed.exit_code == 0, diffed.output
    doc = json.loads(diffed.stdout)
    assert set(doc) == {"a", "b", *runtime_report.DIFF_SECTIONS}
    assert (doc["a"], doc["b"]) == ("uqf", "torq")


@pytest.mark.parametrize(("a", "b"), [("fx", "fx"), ("uqf", "peachq-etl")])
def test_the_diffs_keys_are_one_snake_case_pair_whatever_the_runtimes(a, b):
    """#3182: keys were only_<runtime> - only_peachq-etl, and one key for `fx fx`."""
    d = runtime_report.diff(ROOT, a, b)
    assert all(list(side) == ["only_a", "only_b"] for side in d.values())
