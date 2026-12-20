"""The live schema change's q files are composed into process.csv only with its switch on
(stack/schema_load.py): without it every process loads exactly what it loaded before the feature."""

from __future__ import annotations

import pytest

from uqs.cli.common.shared import _paths
from uqs.stack import procs, schema_load

PROCS = ("stp1", "rdb1", "wdb1", "sctp1", "tpreplay1")


def loads(monkeypatch, switch: str | None) -> dict[str, str]:
    if switch is None:
        monkeypatch.delenv(schema_load.SWITCH, raising=False)
    else:
        monkeypatch.setenv(schema_load.SWITCH, switch)
    return {r["procname"]: r["load"] for r in procs._composed_rows(_paths())}


@pytest.mark.parametrize("switch", [None, "", "0"])
def test_with_the_switch_off_no_process_loads_a_live_schema_file(monkeypatch, switch):
    got = loads(monkeypatch, switch)
    for name in PROCS:
        assert "uqs_live_schema" not in got[name] and "uqs_replay_pad" not in got[name], name
    assert "plant_tables.q" not in got["stp1"], "stp1 loads its vendored script alone, as before"
    assert got["tpreplay1"].split()[-2:] == [
        "${UQF_SCRIPTS}/processes/uqs_row_ids.q",
        "${KDBCODE}/processes/tickerlogreplay.q",
    ]


def test_with_the_switch_on_each_process_loads_its_files(monkeypatch):
    got = loads(monkeypatch, "1")
    for name in ("stp1", "rdb1", "wdb1", "sctp1"):
        assert "uqs_live_schema.q" in got[name], name
    assert "uqs_replay_pad.q" in got["tpreplay1"]
    assert got["wdb1"].index("uqs_live_schema.q") < got["wdb1"].index("wdb.q"), "before its script"
    assert got["stp1"].index("segmentedtickerplant.q") < got["stp1"].index("uqs_live_schema.q")
    row_ids = got["tpreplay1"].index("uqs_row_ids.q")
    assert (
        row_ids < got["tpreplay1"].index("uqs_replay_pad.q") < got["tpreplay1"].index("tickerlog")
    )
