"""HTTP surface behaviour, including the transient/fatal distinction the UI
has to be able to make.
"""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from uqf_frontend import ops
from uqf_frontend.app import create_app
from uqf_frontend.config import Settings
from uqf_frontend.errors import (
    GatewayLoginUnusable,
    GatewayReloading,
    GatewayUnavailable,
    QueryRejected,
    QueryTimedOut,
)


def test_health_reports_up(client):
    body = client.get("/health").json()
    assert body == {
        "ok": True,
        "gateway": "up",
        "detail": None,
        "poll_seconds": 5,
        "request_timeout_seconds": Settings().request_timeout,
        "activity_level": "actions",
    }


def test_health_refuses_a_process_that_is_not_a_gateway(gw):
    """Connected to the wrong process is worse than not connected: it looks
    fine. Every routed query goes through .gw.*, which an RDB does not
    have, so answering `up` here sends the caller to debug their query.
    """
    gw._responses[ops.IDENTITY] = [{"procname": "rdb1", "proctype": "rdb"}]
    body = TestClient(create_app(gateway=gw)).get("/health").json()
    assert body["ok"] is False
    assert body["gateway"] == "wrong_process"
    assert "rdb" in body["detail"] and "UQF_FRONTEND_STACK_ROOT" in body["detail"]


def test_health_accepts_a_process_that_cannot_name_its_type(gw):
    """`unknown` is .proc.proctype being absent, which every non-TorQ q
    process reports. Refusing on it would fail deployments we simply cannot
    interrogate - the refusal is for POSITIVE evidence of the wrong type.
    """
    gw._responses[ops.IDENTITY] = [{"procname": "unknown", "proctype": "unknown"}]
    body = TestClient(create_app(gateway=gw)).get("/health").json()
    assert (body["ok"], body["gateway"]) == (True, "up")


def test_health_reports_reloading_as_ok_because_it_is_transient(gw):
    """An EOD reload is a known state, not a failure. ok stays True so a
    dashboard does not light up red every evening.
    """
    gw.raises = GatewayReloading("eod reload in progress")
    c = TestClient(create_app(gateway=gw))
    body = c.get("/health").json()
    assert body["ok"] is True
    assert body["gateway"] == "reloading"


def test_health_reports_unreachable_as_not_ok(gw):
    gw.raises = GatewayUnavailable("connection refused")
    c = TestClient(create_app(gateway=gw))
    body = c.get("/health").json()
    assert body["ok"] is False
    assert body["gateway"] == "unreachable"


@pytest.mark.parametrize(
    ("raised", "state"),
    [
        (QueryRejected("the gateway rejected the query: access"), "refused"),
        (QueryTimedOut("timeout"), "unreachable"),
        # Reached, and the login was refused: a GatewayUnavailable subclass,
        # which the unreachable branch caught first (FRONT4-5).
        (GatewayLoginUnusable("gateway at localhost:6057 refused the login"), "refused"),
    ],
)
def test_health_answers_200_whatever_the_gateway_says(gw, raised, state):
    """A refused or timed-out probe leaked as a non-transient 400/504, and
    the browser stops polling a resource that fails non-transiently - so it
    never learned the gateway came right (#3185). It is an answer about the
    gateway, so it is a 200 that says what is wrong."""
    gw.raises = raised
    r = TestClient(create_app(gateway=gw)).get("/health")
    assert r.status_code == 200, r.text
    assert (r.json()["ok"], r.json()["gateway"]) == (False, state)
    assert str(raised) in r.json()["detail"]


def test_catalog_lists_tables_and_marks_vector_columns_unfilterable(client):
    body = client.get("/catalog").json()
    tables = {t["name"]: t for t in body["tables"]}
    assert "trades" in tables and "fx_orderbook" in tables
    assert "in" in body["operators"]

    fx_orderbook = {c["name"]: c for c in tables["fx_orderbook"]["columns"]}
    assert fx_orderbook["sym"]["filterable"] is True
    assert fx_orderbook["bid_prices"]["filterable"] is False
    assert fx_orderbook["bid_prices"]["type"] == "list"


def test_catalog_serves_the_operators_each_column_takes(client):
    """FRONTPY3-7: the server refuses a range on a guid, and /catalog served
    one operator list for every column, so the Desk offered `lt` on run_id
    and the server answered 422."""
    tables = {t["name"]: t for t in client.get("/catalog").json()["tables"]}
    coverage = {c["name"]: c for c in tables["etl_coverage"]["columns"]}
    assert coverage["run_id"]["operators"] == ["eq", "in", "ne"]
    fx_orderbook = {c["name"]: c for c in tables["fx_orderbook"]["columns"]}
    assert fx_orderbook["sym"]["operators"] == ["eq", "ge", "gt", "in", "le", "lt", "ne"]
    assert fx_orderbook["bid_prices"]["operators"] == []


def test_catalog_serves_the_servers_row_cap(gw):
    """The Desk bounds its row limit by the cap the server applies, which
    UQF_FRONTEND_MAX_ROWS configures - never a copy of the default (#3186)."""
    app = create_app(gateway=gw, settings=Settings(max_rows=50_000))
    assert TestClient(app).get("/catalog").json()["max_rows"] == 50_000


def test_catalog_publishes_the_decimal_places_each_column_is_shown_with(client):
    """The UI formats what it renders; it must not carry its own idea of how
    many places a rate has, because that would be a second copy of a fact the
    catalog already holds - and this catalog is where a column's type lives.
    """
    tables = {t["name"]: t for t in client.get("/catalog").json()["tables"]}
    trades = {c["name"]: c for c in tables["trades"]["columns"]}
    assert trades["price"]["decimals"] == 5
    assert trades["time"]["decimals"] == 3
    # A symbol and a vector get nothing rather than zero: there is no
    # decimal point to place in either.
    assert trades["sym"]["decimals"] is None
    fx_orderbook = {c["name"]: c for c in tables["fx_orderbook"]["columns"]}
    assert fx_orderbook["bid_prices"]["decimals"] is None


def test_query_returns_rows_from_the_gateway(gw):
    gw._responses[__import__("uqf_frontend.queries", fromlist=["BROWSE"]).BROWSE] = [
        {"sym": "EURUSD", "price": 1.085}
    ]
    c = TestClient(create_app(gateway=gw))
    body = c.post("/query", json={"table": "trades", "filters": [], "limit": 10}).json()
    assert body["row_count"] == 1
    assert body["rows"][0]["sym"] == "EURUSD"
    assert body["table"] == "trades"


def test_limit_is_capped_by_server_max_rows(gw):
    c = TestClient(create_app(gateway=gw, settings=Settings(max_rows=50)))
    c.post("/query", json={"table": "trades", "filters": [], "limit": 999_999})
    # the cap, and one row past it that says whether more exist (#2220)
    assert gw.last_args[-1] == 51, "the server cap must win over the caller's limit"


def test_caller_limit_is_respected_when_below_the_cap(gw):
    c = TestClient(create_app(gateway=gw, settings=Settings(max_rows=50)))
    c.post("/query", json={"table": "trades", "filters": [], "limit": 7})
    assert gw.last_args[-1] == 8


def _query_n_rows(gw, n: int, *, max_rows: int, limit: int) -> dict:
    from uqf_frontend import queries

    gw._responses[queries.BROWSE] = [{"sym": "EURUSD"}] * n
    c = TestClient(create_app(gateway=gw, settings=Settings(max_rows=max_rows)))
    return c.post("/query", json={"table": "trades", "filters": [], "limit": limit}).json()


def test_a_cut_made_by_the_gateway_policy_is_reported_as_truncated(gw):
    """#1255: the policy's maxrows (10000) under the frontend's cap (50000)
    cuts a 20000-row request to 10000. Comparing against the frontend's
    own cap alone, that read as a complete result. And it is the policy's
    cut, not max_rows' - the charts already said so (FRONTPY-18), /query
    named the server's 50000 cap that never came into it."""
    gw.policy_maxrows = 10_000
    body = _query_n_rows(gw, 10_001, max_rows=50_000, limit=20_000)
    assert (body["row_count"], body["truncated"], body["cut_by"]) == (10_000, True, "policy")


def test_a_cut_made_by_the_frontend_cap_is_reported_as_truncated(gw):
    body = _query_n_rows(gw, 60, max_rows=50, limit=999)
    assert (body["row_count"], body["truncated"], body["cut_by"]) == (50, True, "max_rows")


def test_a_cut_made_by_the_callers_own_limit_is_truncated_too(gw):
    """#2220: `truncated` means more rows existed, whatever cut them - on
    /query as on every other route. Which bound did is `cut_by`; the Desk
    used to work the limit's half out for itself from row_count."""
    gw.policy_maxrows = 10_000
    body = _query_n_rows(gw, 8, max_rows=50, limit=7)
    assert (body["row_count"], body["truncated"], body["cut_by"]) == (7, True, "limit")


@pytest.mark.parametrize("stored, limit, cut_by", [(0, 7, "window"), (8, 7, "limit")])
def test_a_read_the_policys_window_cut_says_so_and_from_when(gw, stored, limit, cut_by):
    """With no `time` filter a read covers only the policy's last maxrange: 0 rows of a table
    whose rows are older was answered as a complete result."""
    gw.browsed_since = "2026-12-25T18:00:00.000000000Z"
    body = _query_n_rows(gw, stored, max_rows=50, limit=limit)
    assert (body["truncated"], body["cut_by"]) == (True, cut_by)
    assert body["window_from"] == gw.browsed_since


def test_a_result_that_exactly_fills_the_callers_limit_is_not_truncated(gw):
    """Seven rows asked for, seven exist: the row past the limit is not
    there, so nothing was cut."""
    body = _query_n_rows(gw, 7, max_rows=50, limit=7)
    assert (body["row_count"], body["truncated"], body["cut_by"]) == (7, False, None)


def test_a_result_under_the_policy_cap_is_not_truncated(gw):
    gw.policy_maxrows = 10_000
    body = _query_n_rows(gw, 9_999, max_rows=50_000, limit=20_000)
    assert (body["truncated"], body["cut_by"]) == (False, None)


@pytest.mark.parametrize(
    ("exc", "status", "transient"),
    [
        (GatewayReloading("eod"), 503, True),
        (GatewayUnavailable("refused"), 503, True),
        (QueryTimedOut("timeout"), 504, True),
        (QueryRejected("type error"), 400, False),
    ],
)
def test_gateway_failures_map_to_status_and_transient_flag(gw, exc, status, transient):
    gw.raises = exc
    c = TestClient(create_app(gateway=gw))
    resp = c.post("/query", json={"table": "trades", "filters": []})
    assert resp.status_code == status
    assert resp.json()["transient"] is transient
    assert resp.json()["error"] == type(exc).__name__


def test_limit_must_be_positive(client):
    assert client.post("/query", json={"table": "trades", "limit": 0}).status_code == 422


@pytest.mark.parametrize("limit", [True, "7", 7.0])
def test_a_limit_that_is_not_a_json_integer_is_refused(client, gw, limit):
    """FRONTPY3-10: lax validation read `true` as one row and `"7"` as seven."""
    resp = client.post("/query", json={"table": "trades", "limit": limit})
    assert resp.status_code == 422, resp.text
    assert "limit" in resp.json()["detail"]
    assert gw.routed == []


def test_too_many_filters_is_refused(client, gw):
    filters = [{"column": "sym", "op": "eq", "value": "EURUSD"} for _ in range(17)]
    assert client.post("/query", json={"table": "trades", "filters": filters}).status_code == 422
    assert gw.calls == []


# --- B1: tier routing and coverage ----------------------------------------


def test_tier_defaults_to_both(client, gw):
    client.post("/query", json={"table": "trades", "filters": []})
    assert gw.last_tiers == ["rdb", "hdb"]


@pytest.mark.parametrize(
    ("tier", "expected"),
    [("rdb", ["rdb"]), ("hdb", ["hdb"]), ("both", ["rdb", "hdb"])],
)
def test_tier_maps_to_gateway_servertypes(client, gw, tier, expected):
    client.post("/query", json={"table": "trades", "filters": [], "tier": tier})
    assert gw.last_tiers == expected


def test_unknown_tier_is_refused(client, gw):
    resp = client.post("/query", json={"table": "trades", "filters": [], "tier": "everything"})
    assert resp.status_code == 422
    assert gw.routed == []


def test_response_echoes_the_tier_that_served_it(client):
    body = client.post("/query", json={"table": "trades", "filters": [], "tier": "hdb"}).json()
    assert body["tier"] == "hdb"


def _iv(start_day, end_day):
    import datetime as dt

    return {
        "range_from": dt.datetime(2026, 9, start_day),
        "range_to": dt.datetime(2026, 9, end_day),
    }


def _cov(rows, covered=None, gaps=()):
    """A gateway whose tiers hold `rows`, and whose .qetl.coverage answers
    `covered` (default: the rows as they are) and `gaps`.

    The arithmetic is q's - src/etl/core/intervals.q, tested in
    tests/q/test_materialisation.q - so these tests stage its answers and
    check the frontend asks for them and reports them, nothing more.
    """
    from uqf_frontend import queries
    from uqf_frontend.gateway import FakeGateway

    return FakeGateway(
        {
            queries.COVERAGE: rows,
            queries.READY_CLAIMS: rows,
            queries.COMPOSE: rows if covered is None else covered,
            queries.GAPS: list(gaps),
        }
    )


def _cov_args(gw):
    """The arguments of the last coverage read: a gateway CALL since #1081,
    the ledger being a file gateway1 reads rather than a table on a tier."""
    from uqf_frontend import queries

    return [args for program, args in gw.calls if program == queries.COVERAGE][-1]


def test_coverage_refuses_a_nul_in_a_symbol_parameter(client_for):
    """FE-1: a 422, not a q 'badmsg' answered as a transient 503."""
    gw = _cov([], covered=[])
    for key in ("dataset", "slice", "source_version"):
        params = {"dataset": "trades", "slice": "", "source_version": "v1", key: "a\x00b"}
        assert client_for(gw).get("/coverage", params=params).status_code == 422, key
    assert gw.calls == []


def test_coverage_reports_what_q_composed(client_for):
    """The routed rows go to .qetl.coverage.compose on the gateway, and what
    it answers is what /coverage reports - no second merge in Python."""
    from uqf_frontend import queries

    rows = [_iv(13, 14), _iv(14, 15)]
    gw = _cov(rows, covered=[_iv(13, 15)])
    body = (
        client_for(gw)
        .get("/coverage", params={"dataset": "trades", "slice": "", "source_version": "v1"})
        .json()
    )
    assert [program for program, _ in gw.calls] == [queries.COVERAGE, queries.COMPOSE]
    assert gw.calls[-1] == (queries.COMPOSE, (rows,))
    assert gw.routed == [], "the ledger is read on the gateway, never routed to a tier"
    assert body["covered"] == [
        {
            "range_from": "2026-09-13T00:00:00.000000000Z",
            "range_to": "2026-09-15T00:00:00.000000000Z",
        }
    ]
    assert body["complete"] is False, "no range was requested, so nothing is complete"


def _stamps(*ns: int):
    """Timestamps as kola hands them over: a polars datetime[ns] column."""
    import polars as pl

    return pl.Series(list(ns), dtype=pl.Int64).cast(pl.Datetime("ns"))


def test_a_covered_interval_keeps_its_nanoseconds(client_for):
    """#1371: kola hands coverage bounds over as datetime[ns], and `_iso` made
    each a Python datetime - so `.z.p`-stamped claims 765 ns apart read as
    range_from == range_to, a non-empty interval shown as an empty one."""
    import polars as pl

    base = 1_791_972_000_000_000_000  # 2026-10-14T10:00:00Z
    composed = pl.DataFrame({"range_from": _stamps(base + 1234), "range_to": _stamps(base + 1999)})
    body = (
        client_for(_cov([], covered=composed))
        .get("/coverage", params={"dataset": "trades", "slice": "", "source_version": "v1"})
        .json()
    )
    assert body["covered"] == [
        {
            "range_from": "2026-10-14T10:00:00.000001234Z",
            "range_to": "2026-10-14T10:00:00.000001999Z",
        }
    ]


def test_a_requested_range_reaches_q_and_comes_back_to_the_nanosecond(client_for):
    """#1371: a bound the coverage view shows - nine digits - is the one the
    gaps are worked out for, rather than refused as finer than a microsecond,
    and is echoed back as it was sent."""
    import polars as pl

    from uqf_frontend import queries

    gw = _cov([])
    body = (
        client_for(gw)
        .get(
            "/coverage",
            params={
                "dataset": "trades",
                "slice": "",
                "source_version": "v1",
                "range_from": "2026-10-14T10:00:00.000001234Z",
                "range_to": "2026-10-14T12:00:00.000001999+02:00",
            },
        )
        .json()
    )
    assert body["requested"] == {
        "range_from": "2026-10-14T10:00:00.000001234Z",
        "range_to": "2026-10-14T10:00:00.000001999Z",
    }
    program, (start, end, _) = gw.calls[-1]
    assert program == queries.GAPS
    base = 1_791_972_000_000_000_000
    assert [start.cast(pl.Int64).item(), end.cast(pl.Int64).item()] == [base + 1234, base + 1999]


def test_coverage_reports_gaps_for_a_requested_range(client_for):
    import datetime as dt

    from uqf_frontend import queries

    rows = [_iv(13, 14)]
    gw = _cov(rows, gaps=[_iv(14, 15)])
    body = (
        client_for(gw)
        .get(
            "/coverage",
            params={
                "dataset": "trades",
                "slice": "",
                "source_version": "v1",
                "range_from": "2026-09-13T00:00:00Z",
                "range_to": "2026-09-15T00:00:00Z",
            },
        )
        .json()
    )
    assert body["complete"] is False
    assert len(body["gaps"]) == 1
    assert body["gaps"][0]["range_from"].startswith("2026-09-14")
    program, (start, end, raw) = gw.calls[-1]
    assert (program, raw) == (queries.GAPS, rows)
    # One-item timestamp vectors, the form kola carries nanoseconds in (#1371).
    assert [start.item(), end.item()] == [
        dt.datetime(2026, 9, 13, tzinfo=dt.UTC),
        dt.datetime(2026, 9, 15, tzinfo=dt.UTC),
    ]


def test_an_empty_requested_range_is_refused_before_q(client_for):
    """q's require_interval would refuse it too, but as a gateway error; the
    caller's mistake is a 422 naming it."""
    from uqf_frontend import queries

    gw = _cov([])
    resp = client_for(gw).get(
        "/coverage",
        params={
            "dataset": "trades",
            "slice": "",
            "source_version": "v1",
            "range_from": "2026-09-14T00:00:00Z",
            "range_to": "2026-09-14T00:00:00Z",
        },
    )
    assert resp.status_code == 422
    assert "forward-going" in resp.json()["detail"]
    assert queries.GAPS not in [program for program, _ in gw.calls]


def test_coverage_filters_on_source_version(client_for):
    """The version is passed to q, not applied afterwards in Python."""
    gw = _cov([])
    client_for(gw).get(
        "/coverage", params={"dataset": "trades", "slice": "", "source_version": "v7"}
    )
    args = _cov_args(gw)
    assert args[:3] == ("trades", "", "v7")


def test_coverage_passes_an_as_of_to_q(client_for):
    """A coverage row is true until superseded, so the read needs an
    as-of.

    Asserted as the LAST argument rather than by exact tuple, because the
    value is a timestamp taken at request time. What matters is that one is
    sent at all: without it the q program would report withdrawn claims as
    current, and would do so silently.
    """
    import datetime as dt

    gw = _cov([])
    client_for(gw).get(
        "/coverage", params={"dataset": "trades", "slice": "", "source_version": "v7"}
    )
    args = _cov_args(gw)
    assert len(args) == 4, f"expected (dataset, slice, version, as_of), got {args}"
    assert isinstance(args[-1], dt.datetime)
    assert args[-1].tzinfo is not None, "the as-of must be timezone-aware, not naive"


def test_query_is_refused_when_required_coverage_has_gaps(client_for):
    gw = _cov([_iv(13, 14)], gaps=[_iv(14, 16)])
    resp = client_for(gw).post(
        "/query",
        json={
            "table": "trades",
            "filters": [],
            "require_coverage": {
                "dataset": "trades",
                "slice": "",
                "source_version": "v1",
                "range_from": "2026-09-13T00:00:00Z",
                "range_to": "2026-09-16T00:00:00Z",
            },
        },
    )
    assert resp.status_code == 409
    assert "missing" in resp.json()["detail"]
    assert "2026-09-14" in resp.json()["detail"], "the caller must be told which range is missing"


def test_query_proceeds_when_required_coverage_is_complete(client_for):
    from uqf_frontend import queries

    gw = _cov([_iv(13, 16)])
    gw._responses[queries.BROWSE] = [{"sym": "EURUSD"}]
    resp = client_for(gw).post(
        "/query",
        json={
            "table": "trades",
            "filters": [],
            "require_coverage": {
                "dataset": "trades",
                "slice": "",
                "source_version": "v1",
                "range_from": "2026-09-13T00:00:00Z",
                "range_to": "2026-09-16T00:00:00Z",
            },
        },
    )
    assert resp.status_code == 200
    assert resp.json()["row_count"] == 1


def test_coverage_precheck_runs_before_the_select(client_for):
    """Order matters: a refused query must not have touched the table."""
    gw = _cov([], gaps=[_iv(13, 14)])
    client_for(gw).post(
        "/query",
        json={
            "table": "trades",
            "filters": [],
            "require_coverage": {
                "dataset": "trades",
                "slice": "",
                "source_version": "v1",
                "range_from": "2026-09-13T00:00:00Z",
                "range_to": "2026-09-14T00:00:00Z",
            },
        },
    )
    from uqf_frontend import queries

    programs = [p for p, _, _ in gw.routed]
    assert queries.BROWSE not in programs


def test_coverage_requires_a_slice(client):
    """#185, the HTTP half.

    A coverage read that names a dataset but not a slice aggregates
    across every slice, so a range published for EURUSD alone reports as
    covered for every symbol. Omitting it is a 422 naming the field, not a
    plausible answer - the same reasoning that makes source_version required.
    """
    resp = client.get("/coverage", params={"dataset": "trades", "source_version": "v1"})
    assert resp.status_code == 422
    assert any(d["loc"][-1] == "slice" for d in resp.json()["errors"])


@pytest.mark.parametrize("empty", ["dataset", "source_version"])
def test_coverage_refuses_an_empty_dataset_or_release(client, empty):
    """/query's require_coverage holds both to min_length=1; GET /coverage
    read "" and answered it as nothing covered (FRONTPY-19)."""
    params = {"dataset": "trades", "slice": "", "source_version": "v1", empty: ""}
    resp = client.get("/coverage", params=params)
    assert resp.status_code == 422, resp.text
    assert any(d["loc"][-1] == empty for d in resp.json()["errors"])


@pytest.mark.parametrize("given", ["", "EURUSD"])
def test_coverage_refuses_the_slice_by_its_old_name(client, given):
    """`?partition=` is refused naming `slice`, not reported as a missing
    `slice` and not read as one (#2261)."""
    resp = client.get(
        "/coverage", params={"dataset": "trades", "partition": given, "source_version": "v1"}
    )
    assert resp.status_code == 422
    assert "`partition` is now `slice`" in resp.json()["detail"]


def test_the_coverage_precheck_refuses_the_slice_by_its_old_name(client):
    resp = client.post(
        "/query",
        json={"table": "trades", "require_coverage": {**_COVERAGE, "partition": ""}},
    )
    assert resp.status_code == 422
    assert "`partition` is now `slice`" in resp.json()["detail"]


def test_the_empty_slice_is_the_sentinel_not_a_wildcard(client_for):
    """ "" is a VALUE, and it reaches q as one.

    It must not be dropped or turned into a match-anything filter on the way:
    q maps it to the null symbol, which is .qetl.coverage's "no slice dimension"
    sentinel and matches only rows recorded under it.
    """
    gw = _cov([])
    client_for(gw).get(
        "/coverage", params={"dataset": "trades", "slice": "", "source_version": "v1"}
    )
    args = _cov_args(gw)
    assert args[1] == "", "the sentinel is passed through, not elided"


def test_a_named_slice_reaches_q(client_for):
    gw = _cov([])
    client_for(gw).get(
        "/coverage", params={"dataset": "trades", "slice": "EURUSD", "source_version": "v1"}
    )
    args = _cov_args(gw)
    assert args[:3] == ("trades", "EURUSD", "v1")


def test_the_coverage_precheck_carries_its_slice(client_for):
    """The /query pre-check reads coverage too, so it needs the dimension for
    the same reason - otherwise a query could be admitted on the strength of
    a different slice's coverage."""
    from uqf_frontend import queries

    gw = _cov([_iv(13, 16)])
    gw._responses[queries.BROWSE] = [{"sym": "EURUSD"}]
    client_for(gw).post(
        "/query",
        json={
            "table": "trades",
            "filters": [],
            "require_coverage": {
                "dataset": "trades",
                "slice": "EURUSD",
                "source_version": "v1",
                "range_from": "2026-09-13T00:00:00Z",
                "range_to": "2026-09-16T00:00:00Z",
            },
        },
    )
    cov_args = _cov_args(gw)
    assert cov_args[1] == "EURUSD"


def test_the_coverage_precheck_requires_a_slice(client):
    """A body omitting it is refused by the model, not defaulted."""
    resp = client.post(
        "/query",
        json={
            "table": "trades",
            "filters": [],
            "require_coverage": {
                "dataset": "trades",
                "source_version": "v1",
                "range_from": "2026-09-13T00:00:00Z",
                "range_to": "2026-09-16T00:00:00Z",
            },
        },
    )
    assert resp.status_code == 422


def test_coverage_requires_a_source_version(client):
    resp = client.get("/coverage", params={"dataset": "trades"})
    assert resp.status_code == 422


def test_coverage_rejects_a_naive_requested_range(client_for):
    gw = _cov([])
    resp = client_for(gw).get(
        "/coverage",
        params={
            "dataset": "trades",
            "slice": "",
            "source_version": "v1",
            "range_from": "2026-09-13T00:00:00",
            "range_to": "2026-09-14T00:00:00",
        },
    )
    assert resp.status_code == 422
    assert "needs an explicit timezone offset" in resp.text


def test_query_is_refused_when_coverage_is_written_but_not_loaded(client_for):
    """#1094: a backfill stages coverage as it appends, before the HDB has
    finished and reloaded the date. The ledger says written; the readiness
    watermark says not yet - and /query refuses rather than return a short
    result under require_coverage, naming the reason."""
    from uqf_frontend import queries
    from uqf_frontend.gateway import FakeGateway

    written, loaded = [_iv(13, 16)], [_iv(13, 14)]

    class Gateway(FakeGateway):
        def call(self, program, *args):
            if program == queries.GAPS:
                self.calls.append((program, args))
                return [] if args[2] is written else [_iv(14, 16)]
            return super().call(program, *args)

    gw = Gateway({queries.COVERAGE: written, queries.READY_CLAIMS: loaded})
    gw._responses[queries.COMPOSE] = written
    resp = client_for(gw).post(
        "/query",
        json={
            "table": "trades",
            "filters": [],
            "require_coverage": {
                "dataset": "trades",
                "slice": "",
                "source_version": "v1",
                "range_from": "2026-09-13T00:00:00Z",
                "range_to": "2026-09-16T00:00:00Z",
            },
        },
    )
    assert resp.status_code == 409
    assert "not yet loaded by the HDB" in resp.json()["detail"]
    assert queries.READY_CLAIMS in [program for program, _ in gw.calls]
    assert queries.BROWSE not in [program for program, *_ in gw.routed], "nothing was queried"


# -------------------------------------------- request bodies held to their models (#1361)

_COVERAGE = {
    "dataset": "trades",
    "slice": "",
    "source_version": "v1",
    "range_from": "2026-09-11T00:00:00Z",
    "range_to": "2026-09-12T00:00:00Z",
}


@pytest.mark.parametrize(
    ("body", "loc"),
    [
        # `filters` renamed: every query used to come back unfiltered.
        ({"table": "trades", "filter": [{"column": "sym", "op": "eq", "value": "X"}]}, ("filter",)),
        # `require_coverage` renamed: the completeness check was silently dropped.
        ({"table": "trades", "requireCoverage": _COVERAGE}, ("requireCoverage",)),
        (
            {"table": "trades", "filters": [{"column": "sym", "op": "eq", "val": "X"}]},
            ("filters", 0, "val"),
        ),
        (
            {"table": "trades", "require_coverage": {**_COVERAGE, "partitions": "EURUSD"}},
            ("require_coverage", "partitions"),
        ),
    ],
)
def test_a_query_with_an_unknown_key_is_refused_rather_than_read_without_it(gw, body, loc):
    c = TestClient(create_app(gateway=gw))
    resp = c.post("/query", json=body)
    assert resp.status_code == 422, resp.text
    extra = [e for e in resp.json()["errors"] if e["type"] == "extra_forbidden"]
    assert [tuple(e["loc"]) for e in extra] == [("body", *loc)]
    assert gw.routed == [], "nothing reached the gateway"


def test_a_vector_column_is_wired_item_by_item():
    """A book's level vectors went to JSON as polars gave them: a timestamp
    item stopped at the microsecond with no zone, an infinity became null
    (#3185). Each item now goes as its scalar would."""
    import polars as pl

    from uqf_frontend.routes.common import _wire

    ns = 1_767_225_600_000_001_234  # 2026-01-01T00:00:00.000001234Z
    frame = pl.DataFrame(
        {
            "times": pl.Series([[ns], [], None]).cast(pl.List(pl.Datetime("ns"))),
            "prices": pl.Series([[1.1, float("inf")], [], None]),
            "spans": pl.Series([[1234], [], None]).cast(pl.List(pl.Duration("ns"))),
        }
    )
    assert _wire(frame) == [
        {"times": ["2026-01-01T00:00:00.000001234Z"], "prices": [1.1, "inf"], "spans": [1234]},
        {"times": [], "prices": [], "spans": []},
        {"times": None, "prices": None, "spans": None},
    ]


def test_an_integral_vector_wires_its_infinities_as_inf():
    """kola hands a long vector's 0W and -0W over as the extremes of the type: they reached the
    browser as 9223372036854775807, where a scalar column's go as inf."""
    import polars as pl

    from uqf_frontend.routes.common import _wire

    frame = pl.DataFrame(
        {
            "vj": pl.Series([[2**63 - 1, -(2**63 - 1), None, 5]], dtype=pl.List(pl.Int64)),
            "vi": pl.Series([[2**31 - 1, -(2**31 - 1), None, 5]], dtype=pl.List(pl.Int32)),
        }
    )
    assert _wire(frame) == [
        {"vj": ["inf", "-inf", None, 5], "vi": ["inf", "-inf", None, 5]},
    ]


def test_a_byte_vector_has_no_infinity():
    """0xff in a byte list is 255, not the type's maximum read as 0W."""
    import polars as pl

    from uqf_frontend.routes.common import _wire

    frame = pl.DataFrame({"b": pl.Series([[1, 255], [2, 3]], dtype=pl.List(pl.UInt8))})
    assert _wire(frame) == [{"b": [1, 255]}, {"b": [2, 3]}]


@pytest.mark.parametrize("bound", ["1677-01-01T00:00:00Z", "0001-01-01T00:00:00+14:00"])
def test_a_coverage_bound_q_cannot_hold_is_named_as_the_bound(client, bound):
    """It was refused as "column 'range_from' is a timestamp" - a column the
    request never named (#3185)."""
    r = client.get(
        "/coverage",
        params={
            "dataset": "trades",
            "slice": "",
            "source_version": "v1",
            "range_from": bound,
            "range_to": "2026-01-01T00:00:00Z",
        },
    )
    assert r.status_code == 422, r.text
    assert r.json()["detail"].startswith("range_from: ")
    assert "column" not in r.json()["detail"]


def test_the_blank_slice_is_not_described_as_the_whole_dataset():
    """The blank slice is the no-slice-dimension slice: it matches only claims
    recorded with no slice. The API described it as "the whole dataset",
    which a sliced dataset's caller read as every slice (#3185)."""
    from uqf_frontend.models.query import CoverageRequirement

    said = " ".join(CoverageRequirement.model_json_schema()["description"].split())
    assert "whole dataset" not in said
    assert 'It is NOT "every slice"' in said


def test_health_tells_its_detail_only_to_a_caller_granted_the_process_view(tmp_path, gw):
    """The detail names the gateway's host:port and its login's variables: a caller a
    closed policy refuses everything gets the state alone, as /openapi.json refuses it."""
    gw.raises = GatewayUnavailable("gateway at localhost:1 is not reachable (set ..._PASSWORD)")
    policy = tmp_path / "policy.csv"
    policy.write_text("p, admins, *, *\n")
    r = TestClient(create_app(gateway=gw, settings=Settings(policy_file=policy))).get("/health")
    assert r.status_code == 200, r.text
    assert (r.json()["gateway"], r.json()["detail"]) == ("unreachable", None)
    policy.write_text("p, *, fleet, read\n")
    r = TestClient(create_app(gateway=gw, settings=Settings(policy_file=policy))).get("/health")
    assert "localhost:1" in r.json()["detail"]


def test_a_scoped_read_gets_the_gateways_error_detail_only_with_the_process_view(tmp_path, gw):
    """/catalog names the same host:port and login variables /health holds back."""
    gw.raises = GatewayUnavailable("gateway at localhost:1 is not reachable (set ..._PASSWORD)")
    policy = tmp_path / "policy.csv"
    policy.write_text("p, *, desk, read\n")
    c = TestClient(create_app(gateway=gw, settings=Settings(policy_file=policy)))
    r = c.get("/catalog")
    assert r.status_code == 503, r.text
    assert "localhost" not in r.json()["detail"]
    policy.write_text("p, *, desk, read\np, *, fleet, read\n")
    assert "localhost:1" in c.get("/catalog").json()["detail"]
