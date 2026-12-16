"""A shared credential in sources.csv (#3488): one `hdb` row for every source that reads the
stack's HDB and has no credential of its own.

Which sources share a name is q's (`shared_credential`, exported as
q_facts.SOURCE_SHARED_CREDENTIALS); uqs shows it beside the row and stubs the row
with the transport those sources declare.
"""

from __future__ import annotations

import re
from pathlib import Path

import pytest
from plain_cli import PlainRunner

from uqs import cli
from uqs.generated import q_facts
from uqs.paths import UqsError, paths_for_root
from uqs.stack import source_settings as ss

HEADER = "source,transport,setting,secret_env\n"
runner = PlainRunner()


def _service(root: Path) -> Path:
    serv = ss.layers(paths_for_root(root, "uqf"))[1]
    serv.parent.mkdir(parents=True, exist_ok=True)
    return serv


def test_the_stacks_hdb_is_shared_by_the_sources_that_read_it():
    assert q_facts.SOURCE_SHARED_CREDENTIALS.get("hdb_market_data") == "hdb"
    assert "hdb_market_data" in ss.shared_by("hdb")
    assert ss.shared_by("hdb_market_data") == [], "a source's own name is shared by none"


def test_a_shared_row_says_which_sources_take_it(tmp_path, monkeypatch):
    _service(tmp_path).write_text(HEADER + "hdb,local,/data/hdb,\ndemo_deals,ipc,localhost:5010,\n")
    monkeypatch.setattr("uqs.cli.config.sources._paths", lambda: paths_for_root(tmp_path, "uqf"))
    _, rows = ss.describe(paths_for_root(tmp_path, "uqf"), ("ipc", "odbc", "local"))
    shared = {r["source"]: r["shared_by"] for r in rows}
    assert "hdb_market_data" in shared["hdb"]
    assert shared["demo_deals"] == []
    result = runner.invoke(cli.app, ["config", "sources"], env={"COLUMNS": "200"})
    said = " ".join(re.sub("[│╭╮╰╯─┃━┏┓┗┛┡┩└┘┌┐├┤┼]", " ", result.output).split())
    assert result.exit_code == 0, result.output
    assert "hdb (shared by" in said
    assert "hdb_market_data" in said.split("hdb (shared by", 1)[1]


def test_a_shared_name_is_stubbed_with_the_transport_its_sources_declare(tmp_path):
    assert ss.declared_transport("hdb") == q_facts.SOURCE_TRANSPORTS["hdb_market_data"]
    out = ss.add_stub(
        paths_for_root(tmp_path, "uqf"), "hdb", ss.declared_transport("hdb"), ("ipc", "local")
    )
    assert "added" in out


def test_a_shared_name_whose_sources_disagree_is_left_to_the_operator(monkeypatch):
    monkeypatch.setattr(q_facts, "SOURCE_SHARED_CREDENTIALS", {"a": "hdb", "b": "hdb"})
    monkeypatch.setattr(q_facts, "SOURCE_TRANSPORTS", {"a": "ipc", "b": "odbc"})
    with pytest.raises(
        UqsError, match="declare different transports .ipc, odbc. - add its row by hand"
    ):
        ss.declared_transport("hdb")
