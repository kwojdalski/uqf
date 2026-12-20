"""uqs-mcp's flow segmentation tools, called as an MCP client calls them (#3053):
uqs_segment_list, uqs_segment_show, uqs_segment_model_show, uqs_segment_model_diff.

Each mirrors a `uqs segment` command (cli/segment/segment.py), which makes one
`.qetl.segment.tools` call in a short-lived q (stack/segments.py). The fixture is
written by q, through the interfaces that write it in a running stack: two models
fitted on invented flow and pinned to the snapshot store, and the first one's
assignment of the next day saved as an HDB partition of flow_segment. So each
tool is held to what q computes from them, and to q's refusals, by name. The
numbers themselves are worked by hand in tests/q/test_flow_segment_tools.q.

`show` reads flow_segment_stats, the cells the flow_segment_stats1 job publishes
(#3061), across the RDB and the HDB through this machine's gateway. No test
reaches a real stack: every one is handed a gateway that is not there, or a
FIXTURE GATEWAY - a q this module starts on a free port of its own and always
stops, serving .gw.syncexec over the HDB and an RDB table it was given.

Part of flow segmentation, and removed with it (tests/qrun/test_segmentation_removal.py).
"""

from __future__ import annotations

import shutil
import subprocess
from contextlib import ExitStack, contextmanager
from pathlib import Path

import pytest
from mcp_support import call, refused, tools
from plain_cli import PlainRunner

from uqs import cli
from uqs.cli.segment import segment as segment_cli
from uqs.deploy import diff_endpoints
from uqs.paths import UqsPaths
from uqs.stack import data_diff, segments

ROOT = Path(__file__).resolve().parents[3]

#: Two models of public_trade_curve, pinned; model A's day assigned, saved as an HDB
#: partition, and its interval statistics - the cells flow_segment_stats1 publishes,
#: through the one computation (.qpipe.transform.segment_cells.rows) - saved as flow_segment_stats,
#: all in the 2026.09.17 partition, which is so the HDB's newest. argv: the HDB root.
#: Prints each model's id, and how many of model A's fit trades have a whole curve by
#: the end of its fit window (N): the trades it is fitted on. That count is worked
#: from the invented flow, not written down - the flow is seeded, and PeachQ's
#: generator draws other numbers than KDB-X's, so a trade near midnight whose curve
#: ends past it is there on one and not the other.
SEED = r"""
\l src/init.q
\l src/etl/init.q
a:.qetl.segment.demo[];
b:.qetl.segment.run[`public_trade_curve;.qf.demo.flow_markouts[60;21;2026.09.16D00:00:00];
    .qf.demo.flow_markouts[60;22;2026.09.17D00:00:00];2026.09.17D00:00:00;2026.09.18D00:00:00];
.qetl.segment.pin_models (a;b)@\:`model_id;
hdb:hsym `$.z.x 0;
.Q.dd[hdb;2026.09.17,`flow_segment`] set .Q.en[hdb;a`rows];
cells:.qpipe.transform.segment_cells.rows a`rows;
.Q.dd[hdb;2026.09.17,`flow_segment_stats`] set .Q.en[hdb;cells];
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
    reach_gateway(monkeypatch, data_diff.Endpoint(data_diff.LOCAL, error=NO_STACK))
    q, env = q_binary
    monkeypatch.setenv("QCMD", q)
    monkeypatch.setenv("QHOME", env["QHOME"])
    monkeypatch.setenv("UQF_STATUS_DIR", str(_SEEDED["status"]))
    return _SEEDED


#: Why the gateway was not reached, in a test with no stack: no test reaches a real one.
NO_STACK = "gateway1 on this machine: no stack in this test"


def reach_gateway(monkeypatch, endpoint: data_diff.Endpoint) -> list[tuple[str, str]]:
    """`uqs segment show` hands q `endpoint` for this machine's gateway; returns the
    (name, login) each reach was asked for."""
    asked: list[tuple[str, str]] = []

    @contextmanager
    def reached(name, user, passwd, paths=None, base_port=None):
        asked.append((name, f"{user}:{passwd}"))
        yield endpoint

    monkeypatch.setattr(diff_endpoints, "reach", reached)
    return asked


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
    window = {"segmentation", "range_from", "range_to", "date", "last", "limit", "hdb"}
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
    # a time is ISO-8601 with its offset, as every --json document gives it (#3063)
    assert (doc["fit_from"], doc["fit_to"]) == (
        "2026-09-10T00:00:00.000000000+00:00", "2026-09-17T00:00:00.000000000+00:00"
    )  # fmt: skip
    assert doc["n_fit"] == seeded["n_fit"]


@pytest.mark.parametrize("snapshot_id", ["flow_model_0000000000000000", "Bad-Id", 'a"b;exit 3'])
def test_model_show_refuses_an_unknown_id_in_a_models_words(seeded, snapshot_id):
    """One refusal however the id is spelled, and in words about a model, not
    about publishing a result (#3063): the id reaches q as data, never code."""
    error = refused(call("uqs_segment_model_show", snapshot_id=snapshot_id))
    assert error == (
        f"segment: {snapshot_id} is no stored model - see `uqs segment list` for the models stored"
    )
    diff = call("uqs_segment_model_diff", snapshot_id_a=seeded["a"], snapshot_id_b=snapshot_id)
    assert refused(diff) == error
    out = PlainRunner().invoke(cli.app, ["segment", "model", "show", snapshot_id])
    assert out.exit_code == 1, out.output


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
    assert doc["fit_a"]["fit_to"] == "2026-09-17T00:00:00.000000000+00:00"


def test_a_model_against_itself_has_moved_nowhere(seeded):
    doc = _ok(call("uqs_segment_model_diff", snapshot_id_a=seeded["a"], snapshot_id_b=seeded["a"]))
    assert [m["distance"] for m in doc["matches"]] == [0, 0, 0]
    assert not any(m["label_changed"] for m in doc["matches"])


# --------------------------------------------------------------------- show


def test_show_is_a_windows_cells_summed_from_the_hdb(seeded):
    doc = _ok(call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-17"))
    assert doc["table"] == "flow_segment_stats" and doc["entities"] == 180
    assert (doc["range_from"], doc["range_to"]) == (
        "2026-09-17T00:00:00.000000000+00:00", "2026-09-18T00:00:00.000000000+00:00"
    )  # fmt: skip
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
        ({"date": "2026-09-17", "limit": 500}, "1<=x<=100"),  # the CLI's own range (#3088)
        ({"date": "2026-09-17", "hdb": "/nonexistent-3053"}, "no HDB at /nonexistent-3053"),
    ],
)
def test_show_refuses_an_unbounded_or_over_long_read_by_name(seeded, arguments, says):
    assert says in refused(call("uqs_segment_show", segmentation="public_trade_curve", **arguments))


@pytest.mark.parametrize("name", ["nosuch", "NoSuch", "public-trade-curve", 'x";exit 3;"'])
def test_show_refuses_an_unknown_segmentation_naming_the_ones_there_are(seeded, name):
    """One rule for a name, the registry's, and one refusal whatever its spelling
    (#3063): it reaches q as data, and q names the registered ones."""
    error = refused(call("uqs_segment_show", segmentation=name, date="2026-09-17"))
    assert error.startswith(f"segment: {name} is not a registered segmentation - registered: ")
    assert "public_trade_curve" in error
    out = PlainRunner().invoke(cli.app, ["segment", "show", name, "--date", "2026-09-17"])
    assert out.exit_code == 1, out.output


def test_a_refused_window_or_name_is_named_before_a_missing_hdb(seeded, tmp_path):
    """No HDB and no stack answered "no HDB" to a command line that was wrong as given."""
    absent = str(tmp_path / "no-hdb-yet")
    over = refused(call("uqs_segment_show", segmentation="public_trade_curve",
                        range_from="2026-08-01", range_to="2026-09-17", hdb=absent))  # fmt: skip
    assert "more than the 31D" in over
    unknown = refused(
        call("uqs_segment_show", segmentation="nosuch", date="2026-09-17", hdb=absent)
    )
    assert "nosuch is not a registered segmentation - registered: " in unknown


def test_no_default_hdb_yet_is_nothing_to_show_exit_zero(seeded, tmp_path, monkeypatch):
    """cli.md: no HDB is "nothing to show" (exit 0); a named --hdb that is absent is refused."""
    bare = UqsPaths(
        repo_root=ROOT, torqhome=tmp_path / "t", torqapphome=tmp_path / "a",
        torqdata=tmp_path / "data", scripts_dir=ROOT / "scripts",
        orchestrator_dir=tmp_path / "o",
    )  # fmt: skip
    monkeypatch.setattr(segment_cli, "_paths", lambda: bare)
    args = ["segment", "show", "public_trade_curve", "--date", "2026-09-17"]
    out = PlainRunner().invoke(cli.app, args)
    assert out.exit_code == 0 and "nothing to show" in out.output, out.output
    named = PlainRunner().invoke(cli.app, [*args, "--hdb", str(tmp_path / "nope")])
    assert named.exit_code == 1, named.output


def test_a_name_reaches_q_as_a_symbol_whatever_its_spelling():
    """A name the registry accepts - `Desk_Curve` - is asked for, not refused before q."""
    assert segments._symbol("Desk_Curve", "segmentation") == '(`$("Desk_Curve"))'
    assert segments._symbol('a"b\\', "segmentation") == '(`$("a\\"b\\\\"))'


@pytest.mark.parametrize(
    "args",
    [
        ["--from", "2026-08-01", "--to", "2026-09-17"],
        ["--date", "2026-09-17", "--limit", "0"],
        ["--date", "2026-09-17", "--limit", "101"],
        ["--from", "2026-09-18", "--to", "2026-09-17"],
        ["--date", "2026-09-17", "--hdb", ""],
    ],
)
def test_a_command_line_wrong_as_given_exits_2_whoever_refuses_it(seeded, args):
    """q's window and limit refusals are usage errors, as Python's reversed
    window is (#3063): a script tells "fix your flags" from "refused" by 2."""
    out = PlainRunner().invoke(cli.app, ["segment", "show", "public_trade_curve", *args])
    assert out.exit_code == 2, out.output


def test_an_empty_hdb_is_refused_by_name_and_never_the_working_directory(seeded):
    """`hdb: ""` was Path("."): the working directory loaded as the HDB (#3063)."""
    error = refused(
        call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-17", hdb="")
    )
    assert "--hdb" in error and "is empty" in error


def test_a_directory_that_does_not_load_as_an_hdb_is_refused_naming_it(seeded, tmp_path):
    """`--hdb .` at the tree's root failed with q's bare `parse` of a file in it (#3063).
    A directory q cannot enter (read, no search) fails on every interpreter."""
    shut = tmp_path / "shut"
    shut.mkdir(mode=0o400)  # readable, but not entered
    try:
        error = refused(call("uqs_segment_show", segmentation="public_trade_curve",
                             date="2026-09-17", hdb=str(shut)))  # fmt: skip
    finally:
        shut.chmod(0o700)
    assert error.startswith(f"segment: --hdb {shut.resolve()} does not load as an HDB: ")


def test_an_hdb_whose_path_has_a_space_is_read(seeded, tmp_path):
    """q's `\\l` cannot take a space; the path reaches q as data instead (#3063)."""
    spaced = tmp_path / "with space" / "hdb"
    shutil.copytree(Path(str(seeded["hdb"])), spaced)
    doc = _ok(call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-17",
                   hdb=str(spaced)))  # fmt: skip
    assert doc["tiers"] == ["hdb"] and doc["entities"] == 180


def test_with_no_tier_holding_the_table_show_says_what_to_run(seeded, tmp_path):
    bare = tmp_path / "hdb"
    bare.mkdir()
    error = refused(
        call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-17",
             hdb=str(bare))
    )  # fmt: skip
    assert "no tier holds a flow_segment_stats table" in error
    assert "flow_segment_stats1" in error and NO_STACK in error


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


# ------------------------------------------------- across the tiers, the gateway

#: A gateway in miniature (#3061), over the seeded HDB (FIXTURE_HDB, loaded at the root,
#: answering the `hdb` tier) and an RDB in `.rdb` (answering `rdb`). .gw.syncexec applies
#: the program it is sent, as a TorQ tier's `value` does - for the rdb in `.rdb`, so the
#: program's `tables[]` and table are the RDB's. The RDB holds model A's cells twice:
#: stamped on 2026.09.17 - the HDB's newest partition, so already the HDB's - and a day
#: on (bar_start and time), which only the RDB holds. GATEWAY_SHAPE=bare: an RDB without
#: the table.
GATEWAY = r"""
\l src/init.q
\l src/etl/init.q
c:.qpipe.transform.segment_cells.rows (.qetl.segment.demo[])`rows;
held:update time:2026.09.17D23:59:00 from c;
later:update time:2026.09.18D23:59:00, bar_start:bar_start+1D from c;
.rdb.started:.z.p;
if[not `bare~`$getenv`GATEWAY_SHAPE; .rdb.flow_segment_stats:held,later];
system "l ",getenv`FIXTURE_HDB;
.gw.syncexec:{[qry;procs]
    if[procs~`hdb; :value qry];
    if[not procs~`rdb; '"routed to ",-3!procs];
    system "d .rdb"; r:@[value;qry;{[e] system "d ."; 'e}]; system "d ."; r};
"""


@pytest.fixture
def gateway(seeded, start_q, tmp_path, monkeypatch):
    """Start a fixture gateway by shape and point `show` at it; yields shape -> the
    logins it was reached with. Each is stopped when the test ends."""
    script = tmp_path / "gateway.q"
    script.write_text(GATEWAY)
    with ExitStack() as servers:

        def start(shape: str = "same") -> list[tuple[str, str]]:
            monkeypatch.setenv("GATEWAY_SHAPE", shape)
            monkeypatch.setenv("FIXTURE_HDB", str(seeded["hdb"]))
            port = servers.enter_context(start_q(str(script), "-q", startup_seconds=60))
            endpoint = data_diff.Endpoint(data_diff.LOCAL, f"localhost:{port}")
            return reach_gateway(monkeypatch, endpoint)

        yield start


def _show(**arguments) -> dict:
    return _ok(call("uqs_segment_show", segmentation="public_trade_curve", **arguments))


def test_with_no_stack_the_hdb_stands_alone_and_says_so(seeded):
    doc = _show(date="2026-09-17")
    assert doc["tiers"] == ["hdb"]
    assert doc["reason"] == NO_STACK


def test_the_rdb_and_hdb_are_read_through_the_gateway_and_no_cell_twice(gateway):
    """The RDB's cells stamped on a day the HDB holds are the HDB's; only the later day's
    are added. So the two-day window holds the HDB's day and the RDB's later one, once each."""
    hdb_only = _show(range_from="2026-09-17", range_to="2026-09-19")
    asked = gateway()
    both = _show(range_from="2026-09-17", range_to="2026-09-19")
    assert asked == [("local", "admin:admin")]
    assert (both["tiers"], both["reason"]) == (["rdb", "hdb"], "")
    assert hdb_only["entities"] == 180
    assert both["entities"] == 2 * hdb_only["entities"]
    assert both["notional"] == pytest.approx(2 * hdb_only["notional"])
    later = _show(date="2026-09-18")
    assert later["tiers"] == ["rdb", "hdb"] and later["entities"] == hdb_only["entities"]


def test_a_reached_gateway_needs_no_local_hdb(gateway, tmp_path):
    """Before the first end of day the HDB directory does not exist and the RDB alone
    has the cells; the guide promises an answer, not a refusal (#3080)."""
    gateway()
    missing = tmp_path / "no-hdb-yet"
    doc = _show(date="2026-09-17", hdb=str(missing))
    assert doc["tiers"] == ["rdb", "hdb"] and doc["reason"] == ""
    assert doc["entities"] == 180 and not missing.exists()


def test_a_gateway_that_was_not_reached_still_needs_a_local_hdb(seeded, tmp_path):
    """With no stack the local HDB is the only tier: its absence is refused by name."""
    error = refused(
        call("uqs_segment_show", segmentation="public_trade_curve", date="2026-09-17",
             hdb=str(tmp_path / "no-hdb-yet"))
    )  # fmt: skip
    assert error == f"no HDB at {tmp_path / 'no-hdb-yet'} - give the HDB directory with --hdb"


def test_an_rdb_without_the_table_leaves_the_hdb_alone(gateway):
    gateway("bare")
    doc = _show(date="2026-09-17")
    assert doc["tiers"] == ["hdb"]
    assert doc["reason"] == "the RDB holds no flow_segment_stats table"
    assert doc["entities"] == 180


def test_the_login_reaches_q_in_a_file_and_never_its_script(monkeypatch, tmp_path):
    sent: dict = {}
    monkeypatch.setattr(segments, "q_interpreter", lambda env=None: Path("/usr/bin/q"))

    def run(cmd, **kw):
        sent["script"] = Path(cmd[1]).read_text()
        login = Path(cmd[1]).parent / "login"
        sent["login"] = (login.read_text(), login.stat().st_mode & 0o777)
        out = 'UQS_SEGMENT {"ok": true, "result": {}}\n'
        return subprocess.CompletedProcess(cmd, 0, stdout=out, stderr="")

    monkeypatch.setattr(segments.subprocess, "run", run)
    segments.run(
        UqsPaths(repo_root=ROOT, torqhome=tmp_path, torqapphome=tmp_path, torqdata=tmp_path,
                 scripts_dir=ROOT / "scripts", orchestrator_dir=tmp_path),
        "1", gateway=data_diff.Endpoint("local", "localhost:1"), login="u:sekret",
    )  # fmt: skip
    assert sent["login"] == ("u:sekret", 0o600)
    assert "sekret" not in sent["script"]
    assert '.qetl.compare.open[`name`address`error!("local";"localhost:1";"")' in sent["script"]


def test_the_text_says_which_tiers_were_read(seeded):
    out = PlainRunner().invoke(
        cli.app, ["segment", "show", "public_trade_curve", "--date", "2026-09-17"]
    )
    assert out.exit_code == 0, out.output
    assert "read from hdb" in out.stdout
    assert f"not every tier was read: {NO_STACK}" in out.stdout
