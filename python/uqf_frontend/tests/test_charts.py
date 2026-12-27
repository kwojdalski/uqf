"""Prepared charts (#2044): each one against a fixture answer, and the rules
every one of them keeps.

The fixtures are shaped as kola hands q's answers over - a timestamp as a
polars Datetime("ns", "UTC"), a timespan as a Duration("ns"), a book level
vector as a List(Float64) - so a chart is tested on what it will be given.
"""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import socket
from collections.abc import Sequence
from pathlib import Path

import polars as pl
import pytest
from fastapi.testclient import TestClient

from uqf_frontend import activity, charts, ops, queries, status
from uqf_frontend.app import create_app
from uqf_frontend.config import Settings
from uqf_frontend.fleet import FakeFleet
from uqf_frontend.gateway import Browsed, FakeGateway

#: The tables the charts read, described and typed as a stack would answer -
#: each a projection of the columns the charts use (src/etl/plant_tables.q).
CATALOG = [
    {"table": t, "description": f"{t} for the charts"}
    for t in ("fx_markout", "crypto_markout", "market_data", "executions", "trades")
]
SCHEMA = [
    {"table": table, "column": column, "kind": kind}
    for table, columns in {
        "fx_markout": "time:p source_time:p sym:s venue:s horizon:n kind:s pips:f",
        "crypto_markout": "time:p source_time:p sym:s venue:s horizon:n kind:s markout_bps:f",
        "market_data": "time:p sym:s venue:s bid_prices:F ask_prices:F bid:f ask:f",
        "executions": "time:p sym:s venue:s side:j price:f",
        "trades": "time:p sym:s side:j price:f",
    }.items()
    for column, kind in (pair.split(":") for pair in columns.split())
]


def write_status_file(directory, instance: str, **fields) -> None:
    """A status file as .qetl.status.write_status writes one (src/etl/core/status.q)."""
    payload = {
        "worker": instance, "instance_id": instance, "state": "completed",
        "source_version": "v1", "range_from": "", "range_to": "", "cursor": "",
        "rows_published": 1, "rows_fetched": 1, "windows_completed": 1,
        "reactions_owed": 0, "error": "",
        "updated_at": "2026-11-03T18:00:00.000000000",
        "pid": os.getpid(), "host": socket.gethostname().lower(), "pid_space": "", "proc_start": "",
        "run_id": f"file-{instance}", "mode": "run", "clipped_to": "", "deadline": "",
        **fields,
    }  # fmt: skip
    assert set(payload) == set(status.FIELDS)
    path = directory / f"{status.FILENAME_PREFIX}{instance}{status.FILENAME_SUFFIX}"
    path.write_text(json.dumps(payload))


#: `covered` of a run whose every claim stands (scripts/torqcode/gateway/runs.q).
STANDS = "946684800000000000/4102444800000000000"


class RunsGateway(FakeGateway):
    """A FakeGateway serving run ledger rows `ledger`, and one for each status file; the coverage
    of all of them stands unless a row, or `covered` for the files' runs, says otherwise."""

    def __init__(self, ledger: Sequence[dict] = (), covered: str = STANDS) -> None:
        super().__init__()
        self.ledger, self.covered = ledger, covered

    def call(self, program, *args):
        found = super().call(program, *args)
        if program != queries.WORKER_RUNS:
            return found
        given = [{"covered": STANDS, **run} for run in self.ledger]
        said = {run["run_id"] for run in given}
        files = Path(os.environ["UQF_STATUS_DIR"]).glob(f"{status.FILENAME_PREFIX}*")
        ids = {json.loads(f.read_text())["run_id"] for f in files} - said
        return given + [
            {"run_id": i, "worker": "", "status": "completed", "range_from": None,
             "range_to": None, "covered": self.covered}
            for i in sorted(ids)
        ]  # fmt: skip


class TableGateway(FakeGateway):
    """A FakeGateway whose browse answers by table, as the gateway does."""

    def __init__(self, tables: dict[str, pl.DataFrame]) -> None:
        super().__init__({queries.CATALOG: CATALOG, queries.SCHEMA: SCHEMA})
        self.tables = tables

    def browse(self, table, columns, operators, values, limit, tiers) -> Browsed:
        super().browse(table, columns, operators, values, limit, tiers)
        rows = self.tables.get(table, pl.DataFrame())
        cap = limit if self.policy_maxrows is None else min(limit, self.policy_maxrows)
        return Browsed(rows=rows.head(cap), cap=cap, since=self.browsed_since)


def client(
    gw: FakeGateway | None = None, fleet=None, max_rows: int = 5000, stack_root=None
) -> TestClient:
    return TestClient(
        create_app(
            gateway=gw or TableGateway({}),
            settings=Settings(max_rows=max_rows, stack_root=stack_root),
            fleet=fleet or FakeFleet(),
        )
    )


def stamps(start: str, count: int, step_ms: int) -> pl.Series:
    base = dt.datetime.fromisoformat(start)
    return pl.Series(
        "time", [base + dt.timedelta(milliseconds=step_ms * i) for i in range(count)]
    ).cast(pl.Datetime("ns", "UTC"))


def markout_fixture() -> pl.DataFrame:
    """Two venues, three horizons, two fills each - and one component row
    (kind execution) the gateway would not return under the kind filter, plus
    a null and an infinite markout that must not move a mean."""
    rows: list[tuple[str, int, float | None]] = []
    for venue, base in (("LP1", 1.0), ("LP2", -2.0)):
        for seconds in (1, 5, 30):
            for fill in (0, 1):
                rows.append((venue, seconds, base * seconds + fill))
    rows += [("LP1", 1, None), ("LP1", 5, math.inf)]
    return pl.DataFrame(
        {
            "time": stamps("2026-11-03T10:00:00+00:00", len(rows), 1000),
            "source_time": stamps("2026-11-03T10:00:00+00:00", len(rows), 1000),
            "sym": ["EURUSD"] * len(rows),
            "venue": [r[0] for r in rows],
            "horizon": pl.Series([r[1] * 10**9 for r in rows]).cast(pl.Duration("ns")),
            "kind": ["total"] * len(rows),
            "pips": [r[2] for r in rows],
        }
    )


# ------------------------------------------------------------- the registry


def test_the_list_carries_each_charts_schema_and_point_limit():
    body = client().get("/charts").json()
    by_name = {c["name"]: c for c in body["charts"]}
    assert set(by_name) == set(charts.CHARTS)
    markout = by_name["markout_curve"]
    assert markout["point_limit"] == charts.CHARTS["markout_curve"].max_points
    assert markout["params"]["properties"]["dataset"]["enum"] == ["fx_markout", "crypto_markout"]
    assert markout["params"]["additionalProperties"] is False
    assert by_name["mid_spread_fills"]["params"]["required"] == ["sym"]


def test_an_unknown_chart_is_refused_by_name():
    r = client().post("/charts/nope", json={})
    assert r.status_code == 404
    assert r.json()["error"] == "ChartNotFound"
    assert "unknown chart 'nope'" in r.json()["detail"]


@pytest.mark.parametrize(
    ("body", "expected"),
    [
        ({"dataset": "positions"}, "dataset"),
        ({"surprise": 1}, "surprise"),
        ({"tier": "disk"}, "tier"),
    ],
)
def test_a_body_outside_the_schema_is_refused_before_any_read(body, expected):
    gw = TableGateway({"fx_markout": markout_fixture()})
    r = client(gw).post("/charts/markout_curve", json=body)
    assert r.status_code == 422, r.text
    assert expected in r.json()["detail"]
    assert [p for p, _, _ in gw.routed if p == queries.BROWSE] == []


def test_no_parameter_reaches_query_text():
    """Every read is .uqf.browse with the caller's values as arguments, and a
    hostile symbol arrives as a symbol argument, not as q."""
    gw = TableGateway({"fx_markout": markout_fixture()})
    hostile = '`EURUSD;system "rm -rf /"'
    r = client(gw).post("/charts/markout_curve", json={"sym": hostile})
    assert r.status_code == 200, r.text
    browsed = [(p, a) for p, a, _ in gw.routed if p not in (queries.SCHEMA,)]
    assert browsed == [
        (
            queries.BROWSE,
            ("fx_markout", ["kind", "sym"], ["eq", "eq"], ["total", hostile], 5001),
        )
    ]


@pytest.mark.parametrize("dataset", ["fx_markout", "crypto_markout"])
def test_a_markout_window_is_on_the_fills_own_time_not_the_rows(dataset):
    """A markout row's `time` is its fill plus its horizon, so a window on it
    would shift every point by its horizon; the window is on `source_time`."""
    frame = markout_fixture().with_columns(markout_bps=pl.col("pips"))
    gw = TableGateway({dataset: frame})
    body = {
        "dataset": dataset,
        "range_from": "2026-11-03T10:00:00+00:00",
        "range_to": "2026-11-03T11:00:00+00:00",
    }
    r = client(gw).post("/charts/markout_curve", json=body)
    assert r.status_code == 200, r.text
    browsed = [a for p, a, _ in gw.routed if p == queries.BROWSE]
    windows = [
        {
            f"{c} {o}": str(v.to_list()[0])[:16]
            for c, o, v in zip(columns, operators, values, strict=True)
            if c in ("time", "source_time")
        }
        for _, columns, operators, values, _ in browsed
    ]
    fills = {"source_time ge": "2026-11-03 10:00", "source_time lt": "2026-11-03 11:00"}
    assert windows == [
        # time >= source_time loses nothing
        {**fills, "time ge": "2026-11-03 10:00", "time lt": "2026-11-03 11:00"},
        # the rows whose horizon ends past range_to, in a read of their own
        {**fills, "time ge": "2026-11-03 11:00", "time lt": "2026-11-03 12:00"},
    ]


class WindowedGateway(TableGateway):
    """Applies a browse's `time` and `source_time` bounds, and refuses a `time` window past a
    day, as the gateway's query policy does."""

    def browse(self, table, columns, operators, values, limit, tiers) -> Browsed:
        read = super().browse(table, columns, operators, values, limit, tiers)
        rows, bounds = read.rows, {}
        for c, o, v in zip(columns, operators, values, strict=True):
            if c not in ("time", "source_time"):
                continue
            at = v.to_list()[0].replace(tzinfo=dt.UTC)
            rows = rows.filter(pl.col(c) >= at if o == "ge" else pl.col(c) < at)
            bounds[c, o] = at
        span = bounds["time", "lt"] - bounds["time", "ge"]
        assert span <= dt.timedelta(days=1), f"the policy refuses {span}"
        return Browsed(rows=rows, cap=read.cap)


def test_a_whole_day_of_fills_draws_with_the_horizons_that_end_after_it():
    """The chart asked for the day plus an hour, which a one-day policy refused. The fill at
    23:59:50 has its 30 s row stamped the next day: it is on the curve, once."""
    fill = dt.datetime(2026, 11, 3, 23, 59, 50, tzinfo=dt.UTC)
    horizons = [dt.timedelta(seconds=n) for n in (1, 30)]
    frame = pl.DataFrame(
        {
            "time": [fill + h for h in horizons],
            "source_time": [fill, fill],
            "sym": ["EURUSD"] * 2,
            "venue": ["LP1"] * 2,
            "horizon": horizons,
            "kind": ["total"] * 2,
            "pips": [1.0, 2.0],
        }
    )
    body = {"range_from": "2026-11-03T00:00:00Z", "range_to": "2026-11-04T00:00:00Z"}
    r = client(WindowedGateway({"fx_markout": frame})).post("/charts/markout_curve", json=body)
    assert r.status_code == 200, r.text
    (curve,) = r.json()["figure"]["data"]
    assert (curve["x"], curve["y"], curve["customdata"]) == ([1.0, 30.0], [1.0, 2.0], [1, 1])


def test_yesterday_from_the_hdb_says_its_last_horizons_are_in_todays_rows():
    """The hdb holds yesterday's partition; a fill at 23:59:50 has rows stamped today."""
    today = dt.datetime.now(dt.UTC).date()
    body = {"range_from": f"{today - dt.timedelta(1)}T00:00:00Z", "range_to": f"{today}T00:00:00Z"}
    notes = {
        tier: client(TableGateway({"fx_markout": markout_fixture()}))
        .post("/charts/markout_curve", json={**body, "tier": tier})
        .json()["notes"]
        for tier in ("hdb", "both")
    }
    assert [("tier both" in " ".join(n)) for n in notes.values()] == [True, False], notes


def test_a_window_of_old_fills_is_read_by_its_own_time_bounds_not_the_policys_span():
    """#3589: the gateway windows a read on `time`; a window of fills older than the
    policy's span now carries `time` bounds, so it is read where the fills are."""
    gw = TableGateway({"fx_markout": markout_fixture().head(0)})
    body = {"range_from": "2020-01-01T00:00:00+00:00", "range_to": "2020-01-02T00:00:00+00:00"}
    r = client(gw).post("/charts/markout_curve", json=body)
    assert r.status_code == 200, r.text
    assert r.json()["notes"] == ["no markout rows in this window"]
    _, columns, operators, _, _ = [a for p, a, _ in gw.routed if p == queries.BROWSE][0]
    assert ("time", "ge") in zip(columns, operators, strict=True)


@pytest.mark.parametrize(
    ("chart", "body"),
    [
        ("markout_curve", {}),
        ("markout_curve", {"range_to": "2026-11-03T11:00:00+00:00"}),
        ("mid_spread_fills", {"sym": "EURUSD"}),
    ],
)
def test_a_chart_given_no_start_says_which_rows_its_read_left_out(chart, body):
    """With no start the gateway reads the policy's span back from the end (#3589) and says
    where that began: the curve carried a note only for an end with no start, and the mid
    and spread chart none at all."""
    tables = {"fx_markout": markout_fixture(), "market_data": book_fixture(10)}
    tables["executions"] = fills_fixture()
    gw = TableGateway(tables)
    whole = client(gw).post(f"/charts/{chart}", json=body).json()
    assert whole["notes"] == [], "nothing older is stored"
    gw.browsed_since = "2026-11-02T11:00:00.000000000Z"
    cut = client(gw).post(f"/charts/{chart}", json=body).json()
    assert cut["truncated"] is False, "no row cap was reached"
    assert any(
        "read from 2026-11-02T11:00:00.000000000Z on" in n and "give From" in n
        for n in cut["notes"]
    ), cut["notes"]


def test_a_bad_timestamp_is_refused_by_the_catalogs_coercion():
    gw = TableGateway({"fx_markout": markout_fixture()})
    r = client(gw).post("/charts/markout_curve", json={"range_from": "2026-11-03 10:00"})
    assert r.status_code == 422
    assert "timezone" in r.json()["detail"]


def test_drawing_a_chart_is_a_read_not_an_audited_action():
    assert not activity.is_audited("POST", "/charts/markout_curve")
    assert not activity.is_audited("POST", "/charts/{name}")


# ------------------------------------------------------------ markout curve


def test_markout_curve_averages_each_venue_per_horizon():
    gw = TableGateway({"fx_markout": markout_fixture()})
    body = client(gw).post("/charts/markout_curve", json={"sym": "EURUSD"}).json()
    traces = {t["name"]: t for t in body["figure"]["data"]}
    assert set(traces) == {"LP1", "LP2"}
    assert traces["LP1"]["x"] == [1.0, 5.0, 30.0]
    # the null and the infinity are left out of the mean, never read as 0
    assert traces["LP1"]["y"] == [1.5, 5.5, 30.5]
    assert traces["LP2"]["y"] == [-1.5, -9.5, -59.5]
    assert traces["LP1"]["customdata"] == [2, 2, 2]
    assert body["points"] == 6
    assert (body["truncated"], body["downsampled"]) == (False, False)
    assert body["point_limit"] == 600
    assert "pips" in body["figure"]["layout"]["yaxis"]["title"]["text"]


def test_crypto_markout_reads_its_own_measure_in_bps():
    frame = markout_fixture().rename({"pips": "markout_bps"})
    gw = TableGateway({"crypto_markout": frame})
    body = client(gw).post("/charts/markout_curve", json={"dataset": "crypto_markout"}).json()
    assert {t["name"] for t in body["figure"]["data"]} == {"LP1", "LP2"}
    assert "bps" in body["figure"]["layout"]["yaxis"]["title"]["text"]


def test_a_read_cut_at_the_row_cap_says_so():
    gw = TableGateway({"fx_markout": markout_fixture()})
    body = client(gw, max_rows=5).post("/charts/markout_curve", json={}).json()
    assert body["truncated"] is True
    assert "row cap (5 rows)" in body["notes"][0]


def test_a_table_of_exactly_the_row_cap_is_not_called_cut():
    """The read asked for `max_rows` rows and called any full answer cut, so
    a table of exactly that many rows was flagged truncated. One row past the
    cap is asked for, as /query asks (#2220, #3185)."""
    frame = markout_fixture()
    gw = TableGateway({"fx_markout": frame})
    body = client(gw, max_rows=frame.height).post("/charts/markout_curve", json={}).json()
    assert body["truncated"] is False, body["notes"]
    assert gw.routed[-1][1][4] == frame.height + 1, "one row past the cap"


def test_a_policy_cap_below_the_row_cap_is_still_called_cut():
    """And called cut by the policy, at its row count: it was reported cut
    "at the row cap (5,000 rows)" - max_rows, which it never reached
    (FRONTPY-18)."""
    gw = TableGateway({"fx_markout": markout_fixture()})
    gw.policy_maxrows = 4
    body = client(gw).post("/charts/markout_curve", json={}).json()
    assert body["truncated"] is True
    assert body["notes"] == ["fx_markout read cut at the query policy's row limit (4 rows)"]


def test_a_read_past_the_row_cap_names_the_row_cap():
    frame = markout_fixture()
    gw = TableGateway({"fx_markout": frame})
    body = client(gw, max_rows=frame.height - 1).post("/charts/markout_curve", json={}).json()
    assert body["truncated"] is True
    assert body["notes"][0] == f"fx_markout read cut at the row cap ({frame.height - 1:,} rows)"


# --------------------------------------------------------- backfill coverage


def _unbootstrapped_root(factory) -> Path:
    """A stack root uqs accepts with no setenv.sh: the checkout's own may
    record a status directory (#2038), which would outrank UQF_STATUS_DIR."""
    root = factory.mktemp("stack")
    (root / "src" / "etl").mkdir(parents=True)
    (root / "python" / "uqs").mkdir(parents=True)
    return root


def test_coverage_heatmap_marks_each_workers_days_by_state(tmp_path, tmp_path_factory, monkeypatch):
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    write_status_file(
        tmp_path, "fx1", worker="fxmarkout1", state="completed",
        range_from="2026-11-01T00:00:00.000000000", range_to="2026-11-03T00:00:00.000000000",
    )  # fmt: skip
    write_status_file(
        tmp_path, "cr1", worker="cryptomarkout1", state="failed", error="boom",
        range_from="2026-11-02T00:00:00.000000000", range_to="2026-11-02T12:00:00.000000000",
    )  # fmt: skip
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 4, "end": "2026-11-03"}).json()
    heat = body["figure"]["data"][0]
    assert heat["type"] == "heatmap"
    assert heat["x"] == ["2026-10-31", "2026-11-01", "2026-11-02", "2026-11-03"]
    assert heat["y"] == ["cryptomarkout1", "fxmarkout1"]
    # range_to is exclusive: a window ending at midnight leaves that day out
    assert heat["text"] == [
        ["not covered", "not covered", "failed", "not covered"],
        ["not covered", "completed", "completed", "not covered"],
    ]
    assert body["points"] == 8


def test_coverage_draws_the_last_run_of_a_day_not_the_worst(
    tmp_path, tmp_path_factory, monkeypatch
):
    """Each run leaves its own status file, so a failure and the re-run that
    later succeeded are both on disk. The chart says it shows each worker's
    last run per day: the day is green, not red forever (#3344)."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    window = {"range_from": "2026-11-02T00:00:00.000000000",
              "range_to": "2026-11-03T00:00:00.000000000"}  # fmt: skip
    write_status_file(
        tmp_path, "fx1", worker="fxmarkout1", state="failed", error="boom",
        updated_at="2026-11-02T18:00:00.000000000", **window,
    )  # fmt: skip
    write_status_file(
        tmp_path, "fx2", worker="fxmarkout1", state="completed",
        updated_at="2026-11-03T09:00:00.000000000", **window,
    )  # fmt: skip
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 2, "end": "2026-11-03"}).json()
    assert body["figure"]["data"][0]["text"] == [["completed", "not covered"]]


@pytest.mark.parametrize(
    ("older", "cell"), [("failed", "partly covered"), ("completed", "completed")]
)
def test_coverage_draws_a_clipped_rerun_over_an_older_run(
    tmp_path, tmp_path_factory, monkeypatch, older, cell
):
    """A re-run clipped mid-day does not let an older failure show through it, red
    forever (#3344) - but an older run that covered the whole day still takes it."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    write_status_file(
        tmp_path, "fx1", worker="fxmarkout1", state=older, error="boom",
        range_from="2026-11-02T00:00:00.000000000", range_to="2026-11-03T00:00:00.000000000",
        updated_at="2026-11-02T18:00:00.000000000",
    )  # fmt: skip
    write_status_file(
        tmp_path, "fx2", worker="fxmarkout1", state="completed",
        range_from="2026-11-02T00:00:00.000000000", range_to="2026-11-02T12:00:00.000000000",
        updated_at="2026-11-04T09:00:00.000000000",
    )  # fmt: skip
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 1, "end": "2026-11-02"}).json()
    assert body["figure"]["data"][0]["text"] == [[cell]]


def test_coverage_never_draws_a_dry_run_as_covered(tmp_path, tmp_path_factory, monkeypatch):
    """A dry run writes nothing, and its `completed` was a green cell for data
    never published (FRONTPY-9). It is left out, and the notes say so."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    write_status_file(
        tmp_path, "dr1", worker="fxmarkout1", state="completed", mode="dry_run",
        range_from="2026-11-01T00:00:00.000000000", range_to="2026-11-03T00:00:00.000000000",
    )  # fmt: skip
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 4, "end": "2026-11-03"}).json()
    assert body["figure"]["data"][0]["y"] == []
    assert any("dry run" in n for n in body["notes"])


def test_coverage_draws_a_clipped_run_only_to_where_it_covered(
    tmp_path, tmp_path_factory, monkeypatch
):
    """The source was not complete after clipped_to, so the run's range past it
    holds no data: it is not drawn as covered (#3317)."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    write_status_file(
        tmp_path, "fx1", worker="fxmarkout1", state="completed",
        range_from="2026-11-01T00:00:00.000000000", range_to="2026-11-04T00:00:00.000000000",
        clipped_to="2026-11-02T00:00:00.000000000",
    )  # fmt: skip
    write_status_file(
        tmp_path, "cr1", worker="cryptomarkout1", state="idle",
        range_from="2026-11-01T00:00:00.000000000", range_to="2026-11-04T00:00:00.000000000",
        clipped_to="2026-11-01T00:00:00.000000000",
    )  # fmt: skip
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 4, "end": "2026-11-03"}).json()
    heat = body["figure"]["data"][0]
    assert heat["y"] == ["fxmarkout1"]
    assert heat["text"] == [["not covered", "completed", "not covered", "not covered"]]


def test_coverage_does_not_draw_a_day_a_run_covered_only_part_of_as_completed(
    tmp_path, tmp_path_factory, monkeypatch
):
    """The run was clipped at 13:00 on the 5th: 13:00-24:00 holds no data, so the
    day is partly covered, not green (#3519). A day a later run covers whole
    still takes that run's state, and a failed run is shown over any day."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    write_status_file(
        tmp_path, "fx1", worker="fxmarkout1", state="completed",
        range_from="2026-11-03T00:00:00.000000000", range_to="2026-11-08T00:00:00.000000000",
        clipped_to="2026-11-05T13:00:00.000000000",
    )  # fmt: skip
    write_status_file(
        tmp_path, "cr1", worker="cryptomarkout1", state="completed",
        range_from="2026-11-04T00:00:00.000000000", range_to="2026-11-05T12:00:00.000000000",
    )  # fmt: skip
    write_status_file(
        tmp_path, "cr2", worker="cryptomarkout1", state="completed",
        range_from="2026-11-05T00:00:00.000000000", range_to="2026-11-06T00:00:00.000000000",
        updated_at="2026-11-09T00:00:00.000000000",
    )  # fmt: skip
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 5, "end": "2026-11-06"}).json()
    heat = body["figure"]["data"][0]
    assert heat["y"] == ["cryptomarkout1", "fxmarkout1"]
    assert heat["text"] == [
        ["not covered", "not covered", "completed", "completed", "not covered"],
        ["not covered", "completed", "completed", "partly covered", "not covered"],
    ]


def test_coverage_leaves_out_workers_past_the_point_limit(tmp_path, tmp_path_factory, monkeypatch):
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    for i in range(50):
        write_status_file(
            tmp_path, f"w{i}", worker=f"worker{i:02d}",
            range_from="2026-11-01T00:00:00", range_to="2026-11-02T00:00:00",
        )  # fmt: skip
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 92}).json()
    assert body["points"] <= body["point_limit"]
    assert body["truncated"] is True
    assert "worker(s) left out" in body["notes"][-1]


@pytest.mark.parametrize(
    ("body", "said"),
    [
        ({"end": "2026-02-30"}, "not a date"),
        ({"end": "2026-13-01"}, "not a date"),
        ({"end": "0001-01-01", "days": 2}, "before the first day"),
        ({"end": "0001-01-13", "days": 14}, "before the first day"),
    ],
)
def test_coverage_refuses_an_end_that_is_no_date_before_any_read(
    body, said, tmp_path, tmp_path_factory, monkeypatch
):
    """An end the pattern lets through but no calendar has (#2078) is a 422
    on `end`, not a 500 - and no status file is read first."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    reads: list[object] = []
    monkeypatch.setattr(status, "read_dir", lambda *a: reads.append(a) or ([], []))
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    r = TestClient(c.app, raise_server_exceptions=False).post(
        "/charts/backfill_coverage", json=body
    )
    assert r.status_code == 422, r.text
    assert r.json()["detail"].startswith("chart 'backfill_coverage': end: ")
    assert said in r.json()["detail"]
    assert reads == []


def test_coverage_draws_the_earliest_end_its_days_fit(tmp_path, tmp_path_factory, monkeypatch):
    """The bound is exact: the window may start on the first day there is."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    c = client(RunsGateway(), stack_root=_unbootstrapped_root(tmp_path_factory))
    r = c.post("/charts/backfill_coverage", json={"end": "0001-01-14", "days": 14})
    assert r.status_code == 200, r.text
    assert r.json()["figure"]["layout"]["title"]["text"].endswith("0001-01-01 to 0001-01-14")


def test_coverage_without_a_status_directory_is_refused():
    r = client().post("/charts/backfill_coverage", json={})
    assert r.status_code == 422
    assert "UQF_FRONTEND_STACK_ROOT" in r.json()["detail"]


# ---------------------------------------------------- mid and spread with fills


def book_fixture(count: int) -> pl.DataFrame:
    bids = [[1.1000 + i * 1e-5, 1.0999] for i in range(count)]
    asks = [[1.1002 + i * 1e-5, 1.1003] for i in range(count)]
    bids[3] = []  # an empty side: no price, so a gap
    return pl.DataFrame(
        {
            "time": stamps("2026-11-03T10:00:00+00:00", count, 100),
            "sym": ["EURUSD"] * count,
            "venue": ["UQFDEPTH"] * count,
            "bid_prices": pl.Series(bids, dtype=pl.List(pl.Float64)),
            "ask_prices": pl.Series(asks, dtype=pl.List(pl.Float64)),
        }
    ).pipe(with_flat)


def with_flat(book: pl.DataFrame) -> pl.DataFrame:
    """`bid` and `ask` as q writes them for a well-formed book: each ladder's
    level 0, null for an empty side (.qetl.plant.with_flat)."""
    return book.with_columns(
        pl.col("bid_prices").list.first().alias("bid"),
        pl.col("ask_prices").list.first().alias("ask"),
    )


def fills_fixture() -> pl.DataFrame:
    return pl.DataFrame(
        {
            "time": stamps("2026-11-03T10:00:00.050+00:00", 3, 200),
            "sym": ["EURUSD"] * 3,
            "venue": ["LP1", "LP2", "LP1"],
            "side": [1, -1, 1],
            "price": [1.1001, 1.1000, 1.1003],
        }
    )


def test_mid_and_spread_are_drawn_with_fills_by_side():
    gw = TableGateway({"market_data": book_fixture(10), "executions": fills_fixture()})
    body = client(gw).post("/charts/mid_spread_fills", json={"sym": "EURUSD"}).json()
    traces = {t["name"]: t for t in body["figure"]["data"]}
    assert set(traces) == {"mid · UQFDEPTH", "spread · UQFDEPTH", "buy fills", "sell fills"}
    mid = traces["mid · UQFDEPTH"]
    assert mid["x"][0] == "2026-11-03 10:00:00.000000"
    assert mid["y"][0] == pytest.approx(1.1001)
    assert mid["y"][3] is None  # the empty bid side is a gap, not 0
    assert traces["spread · UQFDEPTH"]["y"][0] == pytest.approx(0.0002)
    assert traces["spread · UQFDEPTH"]["yaxis"] == "y2"
    assert traces["buy fills"]["y"] == [1.1001, 1.1003]
    assert traces["sell fills"]["x"] == ["2026-11-03 10:00:00.250000"]
    assert body["points"] == 10 + 10 + 3
    assert body["downsampled"] is False
    # both reads are the symbol's, through the catalog
    reads = [a[:4] for p, a, _ in gw.routed if p == queries.BROWSE]
    assert reads == [
        ("market_data", ["sym"], ["eq"], ["EURUSD"]),
        ("executions", ["sym"], ["eq"], ["EURUSD"]),
    ]


def test_a_long_book_is_reduced_to_the_point_limit_and_says_so():
    gw = TableGateway({"market_data": book_fixture(4000), "trades": fills_fixture().drop("venue")})
    body = (
        client(gw)
        .post("/charts/mid_spread_fills", json={"sym": "EURUSD", "fills": "trades"})
        .json()
    )
    assert body["downsampled"] is True
    assert body["points"] <= body["point_limit"]
    mid = next(t for t in body["figure"]["data"] if t["name"] == "mid · UQFDEPTH")
    assert len(mid["x"]) == body["point_limit"] // 3
    assert mid["y"][0] == pytest.approx(1.1001)  # the ends are kept
    assert None in mid["y"]  # and so is the gap


def test_a_level_q_refuses_to_price_is_a_gap_not_a_mid():
    """A ladder keeps a level .qf.mkt.level_ok refuses - a zero size, a zero
    price - and q writes the flat bid null for it. The chart read the ladder
    and drew a mid of (0 + ask) / 2 that nobody quoted (FRONTPY-16); it reads
    the flat top q priced."""
    book = (
        book_fixture(4)
        .head(3)
        .with_columns(
            pl.Series("bid_prices", [[1.10], [0.0], [1.10]], dtype=pl.List(pl.Float64)),
            pl.Series("bid", [1.10, None, None], dtype=pl.Float64),  # row 3: size 0
            pl.Series("ask", [1.12, 1.12, 1.12], dtype=pl.Float64),
        )
    )
    gw = TableGateway({"market_data": book})
    body = client(gw).post("/charts/mid_spread_fills", json={"sym": "EURUSD"}).json()
    traces = {t["name"]: t for t in body["figure"]["data"]}
    assert traces["mid · UQFDEPTH"]["y"] == [pytest.approx(1.11), None, None]
    assert traces["spread · UQFDEPTH"]["y"] == [pytest.approx(0.02), None, None]


def two_venue_book(count: int) -> pl.DataFrame:
    """Two venues' books for one sym, interleaved in time as market_data
    holds them: one row replaces the book for (sym, venue) (#2077)."""
    src = ["binance", "okx"] * (count // 2)
    return pl.DataFrame(
        {
            "time": stamps("2026-11-03T10:00:00+00:00", count, 100),
            "sym": ["BTCUSDT"] * count,
            "venue": src,
            "bid_prices": pl.Series(
                [[100.0] if s == "binance" else [110.0] for s in src], dtype=pl.List(pl.Float64)
            ),
            "ask_prices": pl.Series(
                [[100.2] if s == "binance" else [110.4] for s in src], dtype=pl.List(pl.Float64)
            ),
        }
    ).pipe(with_flat)


def test_each_source_is_its_own_mid_and_spread_never_one_line_through_both():
    fills = fills_fixture().with_columns(
        pl.lit("BTCUSDT").alias("sym"), pl.Series("price", [100.1, 110.2, 100.15])
    )
    gw = TableGateway({"market_data": two_venue_book(6), "executions": fills})
    body = client(gw).post("/charts/mid_spread_fills", json={"sym": "BTCUSDT"}).json()
    traces = {t["name"]: t for t in body["figure"]["data"]}
    assert set(traces) == {
        "mid · binance", "spread · binance", "mid · okx", "spread · okx",
        "buy fills", "sell fills",
    }  # fmt: skip
    assert traces["mid · binance"]["y"] == pytest.approx([100.1] * 3)
    assert traces["mid · okx"]["y"] == pytest.approx([110.2] * 3)
    assert traces["spread · binance"]["y"] == pytest.approx([0.2] * 3)
    assert traces["spread · okx"]["y"] == pytest.approx([0.4] * 3)
    assert traces["mid · okx"]["x"][0] == "2026-11-03 10:00:00.100000"
    assert traces["spread · okx"]["yaxis"] == "y2"
    # the fills are still overlaid on the mid panel, by side
    assert traces["buy fills"]["y"] == [100.1, 100.15]
    assert traces["sell fills"]["y"] == [110.2]
    assert traces["buy fills"]["yaxis"] == "y"
    assert body["points"] == 4 * 3 + 3


def test_a_long_two_venue_book_is_reduced_per_source_inside_the_limit():
    gw = TableGateway({"market_data": two_venue_book(8000)})
    body = client(gw).post("/charts/mid_spread_fills", json={"sym": "BTCUSDT"}).json()
    assert body["downsampled"] is True
    assert body["points"] <= body["point_limit"]
    by = {t["name"]: t for t in body["figure"]["data"]}
    each = body["point_limit"] // 3 // 2
    for venue, mid in (("binance", 100.1), ("okx", 110.2)):
        assert len(by[f"mid · {venue}"]["y"]) == each
        assert by[f"mid · {venue}"]["y"] == pytest.approx([mid] * each)  # no zig-zag survives


def test_a_source_param_reads_that_source_alone():
    gw = TableGateway({"market_data": two_venue_book(6).filter(pl.col("venue") == "okx")})
    body = (
        client(gw).post("/charts/mid_spread_fills", json={"sym": "BTCUSDT", "venue": "okx"}).json()
    )
    assert {t["name"] for t in body["figure"]["data"]} == {"mid · okx", "spread · okx"}
    reads = [a[:4] for p, a, _ in gw.routed if p == queries.BROWSE]
    assert reads[0] == ("market_data", ["sym", "venue"], ["eq", "eq"], ["BTCUSDT", "okx"])


# ----------------------------------------------------------------- ops latency


def usage(rows):
    return pl.DataFrame(
        rows,
        schema={"time": pl.Datetime("ns"), "timer": pl.Int64, "status": pl.String},
        orient="row",
    )


def test_latency_is_drawn_per_process_from_completed_queries():
    t = dt.datetime(2026, 11, 3, 10)
    fleet = FakeFleet(
        {
            # timer is in microseconds, as TorQ's logusage.q writes it
            "rdb1": usage([(t, 2_000, "c"), (t, 4_000, "c"), (t, 0, "b")]),
            "hdb1": usage([(t, 30_000, "c"), (t, None, "e")]),
            "gw1": RuntimeError("connection refused"),
        }
    )
    body = client(fleet=fleet).post("/charts/ops_latency", json={"limit": 10}).json()
    boxes = {t["name"]: t for t in body["figure"]["data"]}
    assert set(boxes) == {"rdb1", "hdb1"}
    assert sorted(boxes["rdb1"]["y"]) == [2.0, 4.0]  # ms; the `b` row is not a duration
    assert boxes["hdb1"]["y"] == [30.0]
    assert body["points"] == 3
    assert any("gw1 unreachable" in n for n in body["notes"])
    # One past the limit, so a log of exactly `limit` reads as whole (FRONT4-7)
    assert {(program, args) for _, program, args in fleet.calls} == {(ops.USAGE, (11,))}


def test_latency_reads_the_usage_timer_as_microseconds():
    # logusage.q logs `long$.001*endp-startp: a timespan a thousand times
    # shorter, whose nanosecond count is the elapsed time in microseconds.
    # On KDB-X `long$.001*0D00:00:01 is 1000000, so a 1 s query is 1000 ms.
    t = dt.datetime(2026, 11, 3, 10)
    fleet = FakeFleet({"rdb1": usage([(t, 1_000_000, "c")])})
    body = client(fleet=fleet).post("/charts/ops_latency", json={"limit": 10}).json()
    assert body["figure"]["data"][0]["y"] == [1000.0]


def test_latency_says_when_a_process_log_was_cut():
    t = dt.datetime(2026, 11, 3, 10)
    fleet = FakeFleet({"rdb1": usage([(t, 1_000_000, "c")] * 4)})
    body = client(fleet=fleet).post("/charts/ops_latency", json={"limit": 3}).json()
    assert body["truncated"] is True
    assert body["points"] == 3
    assert "newest 3 queries read from rdb1" in body["notes"][-1]


def test_latency_does_not_call_a_log_that_fits_exactly_cut():
    """FRONT4-7: a log of exactly `limit` queries is whole, as /ops/usage
    already says (#2220); the chart drew it as cut."""
    t = dt.datetime(2026, 11, 3, 10)
    fleet = FakeFleet({"rdb1": usage([(t, 1_000_000, "c")] * 3)})
    body = client(fleet=fleet).post("/charts/ops_latency", json={"limit": 3}).json()
    assert body["truncated"] is False
    assert body["points"] == 3
    assert not any("newest" in n for n in body["notes"])


@pytest.mark.parametrize(
    ("name", "body"),
    [
        ("ops_latency", {"limit": True}),
        ("ops_latency", {"limit": "7"}),
        ("backfill_coverage", {"days": True}),
        ("backfill_coverage", {"days": "7"}),
    ],
)
def test_a_count_that_is_not_a_json_integer_is_refused(name, body):
    """FRONTPY3-10: `true` was read as one row (or day) and `"7"` as seven."""
    r = client().post(f"/charts/{name}", json=body)
    assert r.status_code == 422, r.text
    assert r.json()["detail"].startswith(f"chart {name!r}: {next(iter(body))}: ")


def _thinned_latency(n: int, slowest_us: int) -> dict:
    """rdb1 with n completed queries of 1..n ms, the last replaced by a slow
    one, beside a one-query rdb2 - so rdb1's share of the 5000-point cap is
    2500 and it is thinned (#2076)."""
    t = dt.datetime(2026, 11, 3, 10)
    rows = [(t, 1_000 * i, "c") for i in range(1, n + 1)]
    rows[-1] = (t, slowest_us, "c")
    fleet = FakeFleet({"rdb1": usage(rows), "rdb2": usage([(t, 1_000, "c")])})
    return client(fleet=fleet).post("/charts/ops_latency", json={"limit": 5000}).json()


def test_latency_thinning_keeps_the_slowest_query():
    # sorted(ms)[::2] dropped index 4999, so the box topped out at 4.999 ms.
    body = _thinned_latency(5000, 10_000_000)  # a 10 s query, in microseconds
    box = next(b for b in body["figure"]["data"] if b["name"] == "rdb1")
    assert body["downsampled"] is True
    assert max(box["y"]) == 10_000.0


def test_latency_thinning_keeps_the_fastest_query_and_the_cap():
    body = _thinned_latency(5000, 10_000_000)
    box = next(b for b in body["figure"]["data"] if b["name"] == "rdb1")
    assert min(box["y"]) == 1.0
    assert len(box["y"]) <= 2500
    assert body["points"] <= body["point_limit"]
    # evenly spaced ranks: the median of the thinned sample stays the median
    kept = sorted(box["y"])
    assert kept[len(kept) // 2] == pytest.approx(2500.0, abs=2.0)


@pytest.mark.parametrize("cap", [1, 2, 3, 10])
def test_latency_thin_keeps_both_ends_under_any_share(cap):
    ms = [float(i) for i in range(1, 101)]
    kept = charts._latency_thin(ms, cap)
    assert len(kept) <= cap
    assert max(kept) == 100.0
    if cap >= 2:
        assert min(kept) == 1.0


def test_latency_leaves_a_sample_within_its_share_alone():
    assert charts._latency_thin([3.0, 1.0, 2.0], 3) == [3.0, 1.0, 2.0]
    body = _thinned_latency(2500, 10_000_000)
    box = next(b for b in body["figure"]["data"] if b["name"] == "rdb1")
    assert body["downsampled"] is False
    assert len(box["y"]) == 2500


# ------------------------------------------------------------- downsampling


def test_lttb_keeps_the_ends_and_the_extremes():
    xs = list(range(1000))
    ys = [0.0] * 1000
    ys[400], ys[700] = 9.0, -9.0
    kept = charts.lttb(xs, ys, 20)
    assert len(kept) == 20
    assert kept[0] == 0 and kept[-1] == 999
    assert 400 in kept and 700 in kept
    assert kept == sorted(kept)


def test_reduce_leaves_a_short_series_alone_and_keeps_gaps_in_a_long_one():
    assert charts.reduce([1, 2, 3], [1.0, None, 3.0], 10) == ([0, 1, 2], False)
    ys: list[float | None] = [None if 100 <= i < 110 else float(i % 7) for i in range(500)]
    kept, cut = charts.reduce(list(range(500)), ys, 50)
    assert cut is True
    assert len(kept) <= 50
    assert 100 in kept  # the gap's first point, so the line breaks there


def test_coverage_keeps_a_completed_day_after_the_worker_runs_another_range(
    tmp_path, tmp_path_factory, monkeypatch
):
    """#3516: a status file is one per process and each run overwrites it, so
    the earlier run's days were drawn "not covered". The run ledger keeps every
    run, and the gateway serves it."""
    import datetime as dt

    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    write_status_file(  # the worker's LAST run, the one file it has
        tmp_path, "w1", worker="deals_bf", state="completed", run_id="",
        range_from="2026-01-01T00:00:00.000000000", range_to="2026-01-20T00:00:00.000000000",
        updated_at="2026-12-03T10:00:00.000000000",
    )  # fmt: skip

    def run(status, start, end, **more):
        stamp = lambda d: dt.datetime.fromisoformat(d)  # noqa: E731
        return {
            "run_id": "00000000-0000-0000-0000-000000000001", "worker": "deals_bf",
            "status": status, "range_from": stamp(start), "range_to": stamp(end),
            "started_at": stamp(start), "ended_at": stamp(end),
            "windows_planned": 2, "windows_completed": 2, "windows_failed": 0, **more,
        }  # fmt: skip

    ledger = [
        run("completed", "2026-11-01", "2026-11-03"),
        run("failed", "2026-11-03", "2026-11-04", windows_completed=0, windows_failed=1),
        run("completed", "2026-11-04", "2026-11-06", windows_completed=1),  # clipped: not drawn
    ]
    gw = RunsGateway(ledger)
    c = client(gw, stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 6, "end": "2026-11-06"}).json()
    assert body["figure"]["data"][0]["text"] == [
        ["completed", "completed", "failed", "not covered", "not covered", "not covered"]
    ]
    assert (queries.WORKER_RUNS, ("",)) in gw.calls


def _ledger_run(status, start, end, run_id="00000000-0000-0000-0000-000000000002", **more):
    stamp = lambda d: dt.datetime.fromisoformat(d)  # noqa: E731
    return {
        "run_id": run_id, "worker": "deals_bf", "status": status,
        "range_from": stamp(start), "range_to": stamp(end), "started_at": stamp(start),
        "ended_at": stamp(end), "windows_planned": 1, "windows_completed": 1,
        "windows_failed": 0, "dates": "", "clipped_to": None, **more,
    }  # fmt: skip


def test_coverage_draws_a_ledger_run_only_to_its_clip_and_over_its_own_days(
    tmp_path, tmp_path_factory, monkeypatch
):
    """Once a run's status file is overwritten, the ledger's facts say what it covered: a
    clipped run is not drawn past its clip, a -dates run not on the days between its days."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    ledger = [
        _ledger_run("completed", "2026-11-01", "2026-11-04", clipped_to=dt.datetime(2026, 11, 2)),
        _ledger_run("completed", "2026-11-04", "2026-11-07", dates="2026.11.04 2026.11.06",
                    run_id="00000000-0000-0000-0000-000000000003"),
    ]  # fmt: skip
    c = client(
        RunsGateway(ledger),
        stack_root=_unbootstrapped_root(tmp_path_factory),
    )
    body = c.post("/charts/backfill_coverage", json={"days": 6, "end": "2026-11-06"}).json()
    assert body["figure"]["data"][0]["text"] == [
        ["completed", "not covered", "not covered", "completed", "not covered", "completed"]
    ]


def test_coverage_draws_a_status_files_dated_run_and_live_edge_clip_only_where_it_covered(
    tmp_path, tmp_path_factory, monkeypatch
):
    """A -dates run's status file is drawn over its days alone (the ledger names them), and a
    run clipped at today's start is not drawn over today: the clip is the live edge, so the
    run is not `uncovered`, but today holds no data yet (#3519)."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    rid = "00000000-0000-0000-0000-000000000004"
    write_status_file(
        tmp_path, "w1", worker="deals_bf", state="completed", run_id=rid,
        range_from="2026-11-01T00:00:00.000000000", range_to="2026-11-04T00:00:00.000000000",
    )  # fmt: skip
    write_status_file(
        tmp_path, "w2", worker="live_bf", state="completed",
        range_from="2026-11-04T00:00:00.000000000", range_to="2026-11-07T00:00:00.000000000",
        clipped_to="2026-11-06T00:00:00.000000000", updated_at="2026-11-06T00:05:00.000000000",
    )  # fmt: skip
    ledger = [
        _ledger_run(
            "completed", "2026-11-01", "2026-11-04", run_id=rid, dates="2026.11.01 2026.11.03"
        )
    ]
    c = client(
        RunsGateway(ledger),
        stack_root=_unbootstrapped_root(tmp_path_factory),
    )
    body = c.post("/charts/backfill_coverage", json={"days": 6, "end": "2026-11-06"}).json()
    heat = body["figure"]["data"][0]
    assert heat["y"] == ["deals_bf", "live_bf"]
    assert heat["text"] == [
        ["completed", "not covered", "completed", "not covered", "not covered", "not covered"],
        ["not covered", "not covered", "not covered", "completed", "completed", "not covered"],
    ]


def test_consecutive_named_plant_days_are_one_span():
    """New York 17:00: plant day 11-02 is [11-01 22:00, 11-02 22:00). Split per plant day, no piece
    held a whole UTC day, so 11-02 read partly covered for a run over 11-02 and 11-03."""
    got = charts.coverage_runs.spans(
        "2026-11-01T22:00:00Z", "2026-11-03T22:00:00Z", "2026.11.02 2026.11.03"
    )
    assert got == [("2026-11-01T22:00:00.000000000Z", "2026-11-03T22:00:00.000000000Z")]
    assert charts._wholly_covers(*got[0], dt.date(2026, 11, 2))
    gap = charts.coverage_runs.spans(
        "2026-11-01T22:00:00Z", "2026-11-04T22:00:00Z", "2026.11.02 2026.11.04"
    )
    assert len(gap) == 2


def test_coverage_says_when_the_run_ledger_cannot_be_read(tmp_path, tmp_path_factory, monkeypatch):
    from uqf_frontend.errors import GatewayUnavailable

    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    write_status_file(
        tmp_path, "w1", worker="deals_bf", state="completed",
        range_from="2026-11-01T00:00:00.000000000", range_to="2026-11-03T00:00:00.000000000",
    )  # fmt: skip
    gw = FakeGateway()
    gw.raises = GatewayUnavailable("gateway down")
    c = client(gw, stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 3, "end": "2026-11-03"}).json()
    assert body["figure"]["data"][0]["text"] == [["unknown", "unknown", "not covered"]]
    assert any(
        "run ledger could not be read:" in n and "gateway down" not in n for n in body["notes"]
    )


def test_nanosecond_at_midnight_changes_coverage():
    day = dt.date(2026, 1, 1)
    start = "2026-01-01T00:00:00.000000001Z"
    end = "2026-01-02T00:00:00.000000001Z"
    assert charts._covered_days(start, end) == (day, day + dt.timedelta(days=1))
    assert not charts._wholly_covers(start, end, day)
    assert charts._covered_days(start, start) is None


def test_lttb_keeps_peak_after_epoch_shift():
    base = 1700000000000000000
    assert charts.lttb(range(base, base + 5), [0, 0, 10, 0, 0], 3) == [0, 2, 4]


def test_lttb_includes_penultimate_sample_in_last_bucket():
    assert charts.lttb(range(505), [0] * 503 + [100, 0], 500)[-2:] == [503, 504]


def test_epoch_coordinates_keep_both_occurrences_of_local_hour():
    times = pl.Series("time", [dt.datetime(2026, 10, 25, h, 30, tzinfo=dt.UTC) for h in (0, 1)])
    a, b = charts._nanos(times.dt.convert_time_zone("Europe/London").to_frame(), "time")
    assert b - a == 3600 * 10**9


def test_latency_over_capacity_keeps_slowest_and_reports_truncation():
    frame = pl.DataFrame({"process": ["a", "b", "c"], "timer": [1, 3, 2], "status": ["c"] * 3})
    built = charts._latency_build(charts.Read({"usage": frame}), charts.LatencyParams(), 2)
    assert built.points == 2 and built.truncated
    assert {t.name for t in built.figure.data} == {"b", "c"}
    assert "1 process" in built.notes[0]


def test_ledger_nanoseconds_reach_the_coverage_chart():
    start = 1767225600000000000
    end = start + 86400 * 10**9 + 1
    frame = pl.DataFrame(
        {
            "worker": ["fx"],
            "run_id": ["one"],
            "status": ["completed"],
            "range_from": [start],
            "range_to": [end],
            "started_at": [start],
            "ended_at": [end],
        }
    ).with_columns(pl.col(pl.Int64).cast(pl.Datetime("ns", "UTC")))
    rows, notes = charts.coverage_runs.ledger_rows(FakeGateway({queries.WORKER_RUNS: frame}), [])
    assert not notes
    assert rows[0]["range_to"] == "2026-01-02T00:00:00.000000001Z"


def _ledger(statuses: list[str], **extra) -> pl.DataFrame:
    start = 1767225600000000000
    n = len(statuses)
    return pl.DataFrame(
        {
            "worker": ["fx"] * n,
            "run_id": [f"r{i}" for i in range(n)],
            "status": statuses,
            "range_from": [start] * n,
            "range_to": [start + 86400 * 10**9] * n,
            "started_at": [start] * n,
            "ended_at": [start] * n,
            "covered": [STANDS] * n,
            **extra,
        }
    ).with_columns(pl.col(pl.Int64).cast(pl.Datetime("ns", "UTC")))


def test_ledger_runs_ending_partial_idle_or_stopped_are_drawn():
    """FE-3: only completed, failed and running were; the rest vanished."""
    frame = _ledger(["partial", "idle", "stopped", "weird"])
    rows, _ = charts.coverage_runs.ledger_rows(FakeGateway({queries.WORKER_RUNS: frame}), [])
    assert [r["state"] for r in rows] == ["failed", "idle", "stopped"]


def test_a_dry_run_status_file_does_not_hide_the_real_run_of_its_range(tmp_path):
    """FE-2: the dry run is not drawn, so the ledger's real run must be."""
    frame = _ledger(["completed"])
    start, end = "2026-01-01T00:00:00.000000000", "2026-01-02T00:00:00.000000000"
    for mode in ("dry_run", "run"):
        write_status_file(tmp_path, "fx1", worker="fx", mode=mode, range_from=start, range_to=end)
        statuses, _ = status.read_dir(tmp_path)
        rows, _ = charts.coverage_runs.ledger_rows(
            FakeGateway({queries.WORKER_RUNS: frame}), statuses
        )
        assert len(rows) == (1 if mode == "dry_run" else 0), mode


def test_a_markout_window_ending_in_the_last_hour_of_datetime_is_not_a_500():
    """F1: range_to plus the one-hour reach overflowed datetime."""
    body = {"range_to": "9999-12-31T23:30:00+00:00"}
    r = client(TableGateway({"fx_markout": markout_fixture()})).post(
        "/charts/markout_curve", json=body
    )
    assert r.status_code == 422 and "past what q can hold" in r.text, r.text  # said, not a 500


@pytest.mark.parametrize("n", [1, 2, 3])
def test_reduce_to_a_few_points_keeps_the_last_one(n):
    """F6: with gaps the union of gap and chosen points was cut from the end, losing the last."""
    ys: list[float | None] = [1.0, None, 2.0, None, 3.0, None, 4.0]
    kept, cut = charts.reduce(list(range(7)), ys, n)
    assert cut and len(kept) <= n and kept[-1] == (6 if n > 1 else kept[0])


@pytest.mark.parametrize(
    ("range_to", "status", "bounds"),
    [
        # hour 24 with a fraction is no instant: the chart refuses it as every route does
        ("2026-01-01T24:00:00.5Z", 422, None),
        # a range_to in q's last hour: the hour after it would pass q's range, so it is not
        # read, rather than refused naming a value the caller never sent
        ("2262-04-11T23:00:00Z", 200, ["source_time", "source_time", "time", "time"]),
    ],
)
def test_the_markout_reach_is_added_with_the_api_instant_parser(range_to, status, bounds):
    gw = TableGateway({"fx_markout": markout_fixture().head(0)})
    body = {"range_from": "2262-04-11T00:00:00Z", "range_to": range_to}
    if status == 422:
        body["range_from"] = "2026-01-01T00:00:00Z"
    r = client(gw).post("/charts/markout_curve", json=body)
    assert r.status_code == status, r.text
    if bounds:
        ((_, columns, _, _, _),) = [a for p, a, _ in gw.routed if p == queries.BROWSE]
        assert [c for c in columns if c in ("time", "source_time")] == bounds


def test_the_chart_list_offers_only_what_the_caller_may_draw(tmp_path):
    """A chart needs the view whose data it reads (#2476): one the caller is not
    granted is not offered, and each says whether it is drawn in the local workspace
    only, so the browser need not learn either from a refusal."""
    policy = tmp_path / "policy.csv"
    policy.write_text("p, *, charts, read\np, *, backfills, read\n")
    c = TestClient(create_app(gateway=TableGateway({}), settings=Settings(policy_file=policy)))
    listed = c.get("/charts").json()["charts"]
    assert [(ch["name"], ch["local_only"]) for ch in listed] == [("backfill_coverage", True)]


def _coverage_cells(runs: Sequence[tuple[str, ...]], days: int, end: str) -> list[list[str]]:
    cols = ("worker", "state", "range_from", "range_to", "updated_at")
    rows = [
        dict(zip(cols, ("w", r[3] if len(r) > 3 else "completed", *r[:3]), strict=True))
        for r in runs
    ]
    frame = pl.DataFrame(rows, schema=dict.fromkeys(cols, pl.String))
    built = charts._coverage_build(
        charts.Read({"status": frame}, notes=[]), charts.CoverageParams(days=days, end=end), 4000
    )
    return [list(r) for r in built.figure.data[0].text]


def test_coverage_a_day_split_between_completed_runs_is_covered():
    z = "T00:00:00.000000000Z"
    halves = [
        ("2026-12-10" + z, "2026-12-10T13:00:00.000000000Z", "2026-12-10T14:00:00.000000000Z"),
        ("2026-12-10T13:00:00.000000000Z", "2026-12-11" + z, "2026-12-11T02:00:00.000000000Z"),
    ]
    assert _coverage_cells(halves, 1, "2026-12-10") == [["completed"]]
    # a plant day that starts at 22:00 UTC: each daily run holds parts of two UTC days
    rolls = [
        (
            f"2026-12-{d - 1:02d}T22:00:00.000000000Z",
            f"2026-12-{d:02d}T22:00:00.000000000Z",
            f"2026-12-{d:02d}T23:00:00.000000000Z",
        )
        for d in range(5, 12)
    ]
    assert _coverage_cells(rolls, 3, "2026-12-10") == [["completed"] * 3]
    # a gap leaves the day partly covered
    assert _coverage_cells(halves[:1], 1, "2026-12-10") == [["partly covered"]]


def test_coverage_an_older_run_does_not_cover_hours_a_newer_failed_or_running_run_took():
    t = "T%s:00:00.000000000Z"
    day = lambda h: "2026-12-10" + t % h  # noqa: E731
    first = (day("00"), day("13"), "2026-12-11" + t % "05")
    second = (day("13"), "2026-12-11" + t % "00")
    older = (*second, "2026-12-11" + t % "01")
    for state in ("failed", "running"):
        rerun = (*second, "2026-12-11" + t % "03", state)
        assert _coverage_cells([first, rerun, older], 1, "2026-12-10") == [["partly covered"]]
    # an older failed run inside two completed halves leaves the day covered
    inside = (day("09"), day("10"), "2026-12-11" + t % "01", "failed")
    halves = [first, (*second, "2026-12-11" + t % "04"), inside]
    assert _coverage_cells(halves, 1, "2026-12-10") == [["completed"]]


@pytest.mark.parametrize(
    ("covered", "cells", "noted"),
    [
        (STANDS, ["completed"] * 3, False),
        ("1793491200000000000/1793577600000000000 "
         "1793664000000000000/1793750400000000000",
         ["completed", "no longer covered", "completed"], False),
        ("", ["no longer covered"] * 3, False),
        ("?", ["unknown"] * 3, True),
        (None, ["unknown"] * 3, True),  # a gateway of an older release does not say
    ],
)  # fmt: skip
def test_a_completed_day_is_drawn_so_only_while_its_coverage_stands(
    tmp_path, tmp_path_factory, monkeypatch, covered, cells, noted
):
    """A day whose rows and claims a clean, a replay, a seed or retention took stayed green."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    span = {"range_from": "2026-11-01T00:00:00.000000000",
            "range_to": "2026-11-04T00:00:00.000000000"}  # fmt: skip
    write_status_file(tmp_path, "w1", worker="file_bf", **span)
    write_status_file(tmp_path, "w2", worker="stopped_bf", state="failed", **span)
    ledger = [_ledger_run("completed", "2026-11-01", "2026-11-04", covered=covered)]
    gw = RunsGateway(ledger, covered=covered)
    c = client(gw, stack_root=_unbootstrapped_root(tmp_path_factory))
    body = c.post("/charts/backfill_coverage", json={"days": 3, "end": "2026-11-03"}).json()
    heat = body["figure"]["data"][0]
    # the ledger's run and the file's alike; a run that did not finish claims nothing either way
    assert dict(zip(heat["y"], heat["text"], strict=True)) == {
        "deals_bf": cells, "file_bf": cells, "stopped_bf": ["failed"] * 3,
    }  # fmt: skip
    assert heat["zmax"] == len(charts._CELL_COLOURS) - 1
    assert any("could not be read" in n for n in body["notes"]) == noted
