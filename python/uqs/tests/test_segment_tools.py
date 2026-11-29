"""uqs-mcp's flow segmentation tools, called as an MCP client calls them (#3053):
uqs_segment_list, uqs_segment_show, uqs_segment_model_show, uqs_segment_model_diff.

Each mirrors a `uqs segment` command (cli/segment/segment.py), which makes one
`.qetl.segment.tools` call in a short-lived q (stack/segments.py). The fixture is
written by q, through the interfaces that write it in a running stack: two models
fitted on invented flow and pinned to the snapshot store, and the first one's
assignment of the next day saved as an HDB partition of flow_segment. So each
tool is held to what q computes from them, and to q's refusals, by name. The
numbers themselves are worked by hand in tests/q/test_flow_segment_tools.q.

Part of flow segmentation, and removed with it (tests/qrun/test_segmentation_removal.py).
"""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest
from mcp_support import call, refused, tools

from uqs.cli.segment import segment as segment_cli
from uqs.paths import UqsPaths

ROOT = Path(__file__).resolve().parents[3]

#: Two models of public_trade_curve, pinned; model A's day assigned, saved as an HDB
#: partition. argv: the HDB root. Prints each model's id, and how many of model A's
#: fit trades have a whole curve by the end of its fit window (N): the trades it is
#: fitted on. That count is worked from the invented flow, not written down - the
#: flow is seeded, and PeachQ's generator draws other numbers than KDB-X's, so a
#: trade near midnight whose curve ends past it is there on one and not the other.
SEED = r"""
\l src/init.q
\l src/etl/init.q
a:.qetl.segment.demo[];
b:.qetl.segment.run[`public_trade_curve;.qf.demo.flow_markouts[60;21;2026.09.16D00:00:00];
    .qf.demo.flow_markouts[60;22;2026.09.17D00:00:00];2026.09.17D00:00:00;2026.09.18D00:00:00];
.qetl.segment.pin_models (a;b)@\:`model_id;
hdb:hsym `$.z.x 0;
.Q.dd[hdb;2026.09.17,`flow_segment`] set .Q.en[hdb;a`rows];
-1 "A ",string a`model_id;
-1 "B ",string b`model_id;
fit:.qf.demo.flow_markouts[60;11;2026.09.16D00:00:00];
whole:select from fit where 2026.09.17D00:00:00>=source_time+max fit`horizon;
-1 "N ",string count distinct whole`fill_id;
exit 0
"""

_SEEDED: dict[str, object] = {}


def _seed(q_binary, root: Path) -> dict[str, object]:
    q, env = q_binary
    status, hdb = root / "status", root / "data" / "hdb"
    status.mkdir(parents=True)
    script = root / "seed.q"
    script.write_text(SEED)
    done = subprocess.run(
        [q, str(script), str(hdb), "-q"],
        capture_output=True,
        text=True,
        env={**env, "UQF_STATUS_DIR": str(status)},
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        timeout=120,
        check=False,
    )
    assert done.returncode == 0, done.stdout + done.stderr
    ids = dict(line.split() for line in done.stdout.splitlines() if line[:2] in ("A ", "B ", "N "))
    return {
        "root": root, "status": status, "hdb": hdb,
        "a": ids["A"], "b": ids["B"], "n_fit": int(ids["N"]),
    }  # fmt: skip


@pytest.fixture
def seeded(q_binary, tmp_path_factory, monkeypatch) -> dict[str, object]:
    """The store and HDB (written once per module), and the commands pointed at them."""
    if not _SEEDED:
        _SEEDED.update(_seed(q_binary, tmp_path_factory.mktemp("segment_tools")))
    root = Path(str(_SEEDED["root"]))
    paths = UqsPaths(
        repo_root=ROOT,
        torqhome=root / "torq",
        torqapphome=root / "app",
        torqdata=root / "data",
        scripts_dir=ROOT / "scripts",
        orchestrator_dir=root / "orchestrator",
    )
    monkeypatch.setattr(segment_cli, "_paths", lambda: paths)
    q, env = q_binary
    monkeypatch.setenv("QCMD", q)
    monkeypatch.setenv("QHOME", env["QHOME"])
    monkeypatch.setenv("UQF_STATUS_DIR", str(_SEEDED["status"]))
    return _SEEDED


def _ok(result) -> dict:
    assert not result.is_error, result
    return result.structured_content


# ------------------------------------------------------------------ the tools


def test_the_four_tools_are_listed_read_only_with_their_commands_parameters():
    listed = {t.name: t for t in tools() if t.name.startswith("uqs_segment_")}
    assert set(listed) == {
        "uqs_segment_list", "uqs_segment_show", "uqs_segment_model_show", "uqs_segment_model_diff"
    }  # fmt: skip
    assert all(t.annotations.read_only_hint for t in listed.values())
    params = {name: set(t.input_schema["properties"]) for name, t in listed.items()}
    window = {"segmentation", "range_from", "range_to", "date", "last", "live_job", "limit", "hdb"}
    assert window <= params["uqs_segment_show"]
    assert params["uqs_segment_model_diff"] >= {"snapshot_id_a", "snapshot_id_b"}
    assert listed["uqs_segment_show"].input_schema["required"] == ["segmentation"]


# --------------------------------------------------------------------- list


def test_list_names_each_segmentation_and_the_models_stored_for_it(seeded):
    doc = _ok(call("uqs_segment_list"))
    rows = {r["name"]: r for r in doc["segmentations"]}
    curve = rows["public_trade_curve"]
    assert curve["entity"] == "trade" and curve["model"] == "kmeans"
    assert curve["label"] == "curve_shape" and curve["input"] == "crypto_trade_markout"
    assert "markout_curve" in curve["features"]
    assert curve["models"] == 2
    assert set(curve["model_ids"]) == {seeded["a"], seeded["b"]}
    assert curve["config_id"].startswith("flow_segmentation_")
    assert rows["public_trade_market_state"]["models"] == 0


# --------------------------------------------------------------- model show


def test_model_show_is_the_stored_model_its_segments_and_centroids(seeded):
    doc = _ok(call("uqs_segment_model_show", snapshot_id=seeded["a"]))
    assert doc["model_id"] == seeded["a"]
    assert doc["segmentations"] == ["public_trade_curve"]
    assert doc["model_name"] == "kmeans" and doc["k"] == 3
    assert [s["label"] for s in doc["segments"]] == ["noise", "fast_reverting", "informed"]
    assert sum(s["share"] for s in doc["segments"]) == pytest.approx(1.0)
    columns = [s["column"] for s in doc["standardisation"]]
    assert len(doc["centroids"]) == doc["k"] * len(columns)  # one per segment and column
    assert doc["fit_from"].startswith("2026-09-10") and doc["fit_to"].startswith("2026-09-17")
    assert doc["n_fit"] == seeded["n_fit"]


def test_model_show_refuses_an_unknown_or_malformed_id_by_name(seeded):
    assert "flow_model_0000000000000000 is not recorded" in refused(
        call("uqs_segment_model_show", snapshot_id="flow_model_0000000000000000")
    )
    bad = call("uqs_segment_model_show", snapshot_id="Bad-Id")
    assert "'Bad-Id' is not a model id" in refused(bad)


# --------------------------------------------------------------- model diff


def test_model_diff_matches_centroids_and_shifts_shares(seeded):
    doc = _ok(call("uqs_segment_model_diff", snapshot_id_a=seeded["a"], snapshot_id_b=seeded["b"]))
    assert (doc["model_a"], doc["model_b"]) == (seeded["a"], seeded["b"])
    assert doc["same_config"] is True
    assert len(doc["matches"]) == 3 and len(doc["distances"]) == 3
    for m in doc["matches"]:
        assert m["distance"] == pytest.approx(min(doc["distances"][m["segment_a"]]))
        assert m["shift"] == pytest.approx(m["share_b"] - m["share_a"])
        assert m["label_changed"] is (m["label_a"] != m["label_b"])
    for row in doc["labels"]:
        assert row["shift"] == pytest.approx(row["share_b"] - row["share_a"])


def test_a_model_against_itself_has_moved_nowhere(seeded):
    doc = _ok(call("uqs_segment_model_diff", snapshot_id_a=seeded["a"], snapshot_id_b=seeded["a"]))
    assert [m["distance"] for m in doc["matches"]] == [0, 0, 0]
    assert not any(m["label_changed"] for m in doc["matches"])


# --------------------------------------------------------------------- show


def test_show_is_a_windows_segment_statistics_from_the_hdb(seeded):
    doc = _ok(call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-17"))
    assert doc["table"] == "flow_segment" and doc["entities"] == 180
    assert doc["other_config"] == 0
    assert [m["model_id"] for m in doc["models"]] == [seeded["a"]]
    segments = doc["segments"]
    assert sum(s["entities"] for s in segments) == 180
    assert sum(s["share"] for s in segments) == pytest.approx(1.0)
    assert sum(s["notional"] for s in segments) == pytest.approx(doc["notional"])
    venues = doc["by_venue"]
    assert venues["values"] == 2 and venues["truncated"] is False
    one = _ok(
        call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-17", limit=1)
    )
    assert one["by_venue"]["truncated"] is True
    assert len({r["venue"] for r in one["by_venue"]["rows"]}) == 1


def test_a_window_with_nothing_in_it_is_empty_not_refused(seeded):
    doc = _ok(call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-20"))
    assert doc["entities"] == 0 and doc["segments"] == []


@pytest.mark.parametrize(
    ("arguments", "says"),
    [
        ({}, "no --from"),
        ({"range_from": "2026-08-01", "range_to": "2026-09-17"}, "more than the 31D"),
        ({"date": "2026-09-17", "limit": 500}, "a breakdown lists 1 to 100"),
        ({"date": "2026-09-17", "live_job": True}, "no flow_segment_live table is loaded"),
        ({"date": "2026-09-17", "hdb": "/nonexistent-3053"}, "no HDB at /nonexistent-3053"),
    ],
)
def test_show_refuses_an_unbounded_or_over_long_read_by_name(seeded, arguments, says):
    assert says in refused(call("uqs_segment_show", segmentation="public_trade_curve", **arguments))


def test_show_refuses_an_unknown_segmentation_naming_the_ones_there_are(seeded):
    error = refused(call("uqs_segment_show", segmentation="nosuch", date="2026-09-17"))
    assert "nosuch is not a registered segmentation" in error
    assert "public_trade_curve" in error


def test_nothing_a_tool_runs_writes_the_store(seeded):
    """Read-only in fact, not only by annotation: the store and the HDB are byte-for-byte
    as seeded."""
    dirs = [Path(str(seeded["status"])), Path(str(seeded["hdb"]))]

    def files() -> dict[Path, bytes]:
        return {p: p.read_bytes() for d in dirs for p in d.rglob("*") if p.is_file()}

    before = files()
    call("uqs_segment_list")
    call("uqs_segment_model_show", snapshot_id=seeded["a"])
    call("uqs_segment_model_diff", snapshot_id_a=seeded["a"], snapshot_id_b=seeded["b"])
    call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-17")
    assert files() == before
