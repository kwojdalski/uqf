"""Building the queryable surface from what the stack reports.

The catalog is the security boundary: it decides which tables and columns a
caller may name. It used to be two CSVs in this package and is now the
INTERSECTION of two answers from the running stack - `.qcat` on the gateway
for what a desk may see, `meta` on a data tier for what exists.

So the failure that matters is no longer "the file was malformed". It is
**the intersection opening wider than either answer**, in either direction:
a table the database holds that nobody described, or a table `.qcat`
describes that the database does not hold. Both must be refused, and both
are tested here.

Every test builds a catalog from answers it stages itself.
"""

from __future__ import annotations

import pytest

from uqf_frontend import queries
from uqf_frontend.catalog import Catalog, QType, Table
from uqf_frontend.errors import GatewayUnavailable, ValidationFailed
from uqf_frontend.gateway import FakeGateway


def _catalog(described: list[dict], schema: list[dict]) -> Catalog:
    return Catalog(FakeGateway({queries.CATALOG: described, queries.SCHEMA: schema}))


# ------------------------------------------------- the intersection, both ways


def test_an_undescribed_table_with_columns_this_layer_cannot_type_is_ignored():
    """The vendored `quote` has char columns (`mode`, `ex`) and `trade` an int
    `size`. They are on every real rdb, never described, and typing them
    first made /catalog and every /query a 500."""
    cat = _catalog(
        described=[{"table": "fx_quotes", "description": "FX quotes"}],
        schema=[
            {"table": "fx_quotes", "column": "sym", "kind": "s"},
            {"table": "quote", "column": "mode", "kind": "c"},
            {"table": "trade", "column": "size", "kind": "i"},
        ],
    )
    assert set(cat.tables()) == {"fx_quotes"}


def test_a_described_table_with_an_unknown_column_type_is_skipped_not_fatal():
    """#1364: one described table with a `meta` character this layer does not
    know ('e', a real) used to raise for the whole catalog. It is now left out
    - fail closed - with the reason kept and named when it is asked for."""
    cat = _catalog(
        described=[
            {"table": "quote", "description": "vendored quotes"},
            {"table": "trades", "description": "Client fills"},
        ],
        schema=[
            {"table": "quote", "column": "bid", "kind": "e"},
            {"table": "trades", "column": "sym", "kind": "s"},
        ],
    )
    assert set(cat.tables()) == {"trades"}
    assert "quote.bid" in cat.skipped["quote"] and "'e'" in cat.skipped["quote"]
    with pytest.raises(ValidationFailed, match=r"not browsable: quote\.bid"):
        cat.table("quote")


def test_a_table_the_database_has_but_nobody_describes_is_not_browsable():
    """The direction that matters most. A table added to plant_tables.q is
    invisible until somebody says what it is for - so a new table cannot
    become browsable by accident, only by decision."""
    cat = _catalog(
        described=[{"table": "trades", "description": "Client fills"}],
        schema=[
            {"table": "trades", "column": "sym", "kind": "s"},
            {"table": "secret_internal", "column": "sym", "kind": "s"},
        ],
    )
    assert set(cat.tables()) == {"trades"}
    with pytest.raises(ValidationFailed, match="unknown table"):
        cat.table("secret_internal")


def test_a_described_table_the_database_does_not_have_is_not_browsable():
    """The other direction. A typo in `.qcat`, or an entry left behind after
    a table was dropped, exposes nothing rather than half a table."""
    cat = _catalog(
        described=[
            {"table": "trades", "description": "Client fills"},
            {"table": "tradez", "description": "a typo"},
        ],
        schema=[{"table": "trades", "column": "sym", "kind": "s"}],
    )
    assert set(cat.tables()) == {"trades"}


def test_a_hidden_table_is_simply_absent_from_the_described_answer():
    """`.qcat.surface[]` does the hiding, so the frontend never sees a
    hidden table at all - there is no flag here to get wrong."""
    cat = _catalog(
        described=[{"table": "eq_orderbook", "description": "folded"}],
        schema=[
            {"table": "eq_orderbook", "column": "sym", "kind": "s"},
            {"table": "databento_mbp10", "column": "sym", "kind": "s"},
        ],
    )
    assert "databento_mbp10" not in cat.tables()


# ----------------------------------------------------------------- the columns


def test_columns_and_types_come_from_meta():
    cat = _catalog(
        described=[{"table": "trades", "description": "Client fills"}],
        schema=[
            {"table": "trades", "column": "time", "kind": "p"},
            {"table": "trades", "column": "sym", "kind": "s"},
            {"table": "trades", "column": "size", "kind": "f"},
        ],
    )
    assert cat.table("trades").columns == {
        "time": QType.TIMESTAMP,
        "sym": QType.SYMBOL,
        "size": QType.FLOAT,
    }


def test_a_blank_meta_type_is_a_vector_column_and_is_not_filterable():
    """q reports an untyped column - a list per row - with a blank type
    character. It has no scalar comparison, so it must not be filterable."""
    cat = _catalog(
        described=[{"table": "fx_orderbook", "description": "depth"}],
        schema=[
            {"table": "fx_orderbook", "column": "sym", "kind": "s"},
            {"table": "fx_orderbook", "column": "bid_prices", "kind": " "},
        ],
    )
    tbl = cat.table("fx_orderbook")
    assert tbl.columns["bid_prices"] is QType.LIST
    assert tbl.filterable == frozenset({"sym"})


def test_a_populated_vector_column_is_a_list_not_an_error():
    """q reports a nested column as UPPERCASE once the table has rows -
    `fx_orderbook.bid_prices` is "F", not a blank. The blank is only what an EMPTY
    table reports.

    This is the case that matters, and the one an earlier version of this map
    got wrong: it knew the blank and no uppercase, so it worked against the
    table declarations and would have raised on the first populated fx_orderbook -
    taking every table down with it, since one unmappable column makes the
    whole catalog unbuildable.
    """
    cat = _catalog(
        described=[{"table": "fx_orderbook", "description": "depth"}],
        schema=[
            {"table": "fx_orderbook", "column": "sym", "kind": "s"},
            {"table": "fx_orderbook", "column": "bid_prices", "kind": "F"},
            {"table": "fx_orderbook", "column": "notes", "kind": "C"},
        ],
    )
    tbl = cat.table("fx_orderbook")
    assert tbl.columns["bid_prices"] is QType.LIST
    assert tbl.columns["notes"] is QType.LIST
    assert tbl.filterable == frozenset({"sym"})


def test_filterable_is_derived_not_stored():
    """It is exactly "every column whose type is not LIST". Storing it would
    make a second place for it to disagree with the types beside it."""
    tbl = Table(
        name="t",
        columns={"a": QType.SYMBOL, "b": QType.LIST},
        description="d",
    )
    assert tbl.filterable == frozenset({"a"})


# ------------------------------------------------------------ asking the stack


def test_the_stack_is_asked_once_and_the_answer_cached():
    gw = FakeGateway()
    cat = Catalog(gw)
    cat.tables()
    cat.tables()
    cat.table("trades")
    assert len(gw.calls) == 1
    assert len(gw.routed) == 1


def test_a_partial_answer_is_asked_again_not_cached_forever():
    """An rdb asked before it had subscribed held only some described
    tables, and that answer was cached until the API restarted: every other
    table was a 422 (#3185). A partial answer is served, and asked again once
    PARTIAL_RETRY_SECONDS have passed; a complete one is then cached."""
    from uqf_frontend.gateway import FAKE_SCHEMA

    now = [0.0]
    gw = FakeGateway()
    gw._responses[queries.SCHEMA] = [r for r in FAKE_SCHEMA if r["table"] == "position"]
    cat = Catalog(gw, clock=lambda: now[0])
    assert "trades" not in cat.tables()
    gw._responses[queries.SCHEMA] = FAKE_SCHEMA
    now[0] = Catalog.PARTIAL_RETRY_SECONDS - 1
    assert "trades" not in cat.tables(), "not asked again inside the retry"
    now[0] = Catalog.PARTIAL_RETRY_SECONDS
    assert cat.table("trades").name == "trades"
    asked = len(gw.routed)
    now[0] = 10 * Catalog.PARTIAL_RETRY_SECONDS
    cat.tables()
    assert len(gw.routed) == asked, "a complete answer is cached"


def test_a_complete_answer_is_asked_again_after_its_ttl_so_a_live_column_shows():
    """`uqs table apply --experimental` adds a column to a running plant: the cached columns are
    refreshed within COMPLETE_TTL_SECONDS, without restarting the API."""
    now = [0.0]
    gw = FakeGateway()
    cat = Catalog(gw, clock=lambda: now[0])
    cat.tables()
    asked = len(gw.routed)
    now[0] = Catalog.COMPLETE_TTL_SECONDS - 1
    cat.tables()
    assert len(gw.routed) == asked
    now[0] = Catalog.COMPLETE_TTL_SECONDS
    cat.tables()
    assert len(gw.routed) > asked


def test_an_expired_answer_is_kept_when_the_stack_cannot_be_reached():
    """A refresh after the TTL must not turn a stack briefly down into 503s for known tables."""
    import pytest

    from uqf_frontend.errors import GatewayUnavailable

    class Down(Catalog):
        def _build(self):
            raise GatewayUnavailable("stack down")

    now = [0.0]
    gw = FakeGateway()
    cat = Catalog(gw, clock=lambda: now[0])
    known = cat.tables()
    cat.__class__ = Down
    now[0] = Catalog.COMPLETE_TTL_SECONDS
    assert cat.tables() is known, "the cached answer is served"
    now[0] += 1
    assert cat.tables() is known, "and not asked again for a while"
    with pytest.raises(GatewayUnavailable):
        Down(gw, clock=lambda: now[0]).tables()


def test_a_table_only_the_hdb_holds_is_browsable():
    """A table only a bounded worker writes lives in the HDB alone: meta was
    asked of the rdb only, so it was unbrowsable on every tier (FRONT3-6).
    The HDB is asked for what the rdb lacks, and its columns are used."""
    from uqf_frontend.errors import QueryRejected
    from uqf_frontend.gateway import FAKE_CATALOG, FAKE_SCHEMA

    described = FAKE_CATALOG + [{"table": "imported_trades", "description": "imported trades"}]
    hdb = [
        {"table": "imported_trades", "column": "date", "kind": "d"},
        {"table": "imported_trades", "column": "sym", "kind": "s"},
        {"table": "trades", "column": "date", "kind": "d"},
        *[r for r in FAKE_SCHEMA if r["table"] == "trades"],
    ]
    gw = FakeGateway({queries.CATALOG: described, queries.SCHEMA: FAKE_SCHEMA})
    gw.by_tier[(queries.SCHEMA, "hdb")] = hdb
    cat = Catalog(gw)
    assert cat.table("imported_trades").columns == {"date": QType.DATE, "sym": QType.SYMBOL}
    assert "date" not in cat.table("trades").columns, "the rdb's columns win where both hold it"
    assert [t for _, _, t in gw.routed] == [["rdb"], ["hdb"]]

    # An HDB that refuses leaves its tables absent, and the rdb's tables up.
    gw = FakeGateway({queries.CATALOG: described, queries.SCHEMA: FAKE_SCHEMA})
    gw.by_tier[(queries.SCHEMA, "hdb")] = QueryRejected("no hdb")
    tables = Catalog(gw).tables()
    assert "trades" in tables and "imported_trades" not in tables


def test_a_table_no_tier_holds_is_asked_after_a_growing_wait():
    """A described table nothing has published into yet kept the answer
    partial, and the whole catalog was rebuilt every 30 s for as long as the
    API ran (FRONT3-6). Each partial answer in a row doubles the wait."""
    from uqf_frontend.gateway import FAKE_CATALOG

    now = [0.0]
    described = FAKE_CATALOG + [{"table": "imported_trades", "description": "imported trades"}]
    gw = FakeGateway({queries.CATALOG: described})
    cat = Catalog(gw, clock=lambda: now[0])
    for minute in range(60):
        now[0] = minute * 60.0
        cat.tables()
    builds = sum(1 for p, _ in gw.calls if p == queries.CATALOG)
    assert builds <= 8, f"{builds} catalog builds in an hour, where 30 s retries made 60"
    assert cat.retry_seconds() == Catalog.PARTIAL_RETRY_MAX_SECONDS


def test_the_catalog_asks_the_gateway_for_prose_and_a_tier_for_meta():
    """Each question goes to the process that can answer it: `.qcat` is
    loaded on the gateway, and only a data tier has the tables."""
    gw = FakeGateway()
    Catalog(gw).tables()
    assert gw.calls[0][0] == queries.CATALOG
    program, _, tiers = gw.routed[0]
    assert program == queries.SCHEMA
    assert tiers == ["rdb"]


def test_a_silent_stack_raises_rather_than_serving_an_empty_whitelist():
    """An empty catalog would read to a caller as "there is no such table",
    blaming their query for the stack being down. The browse endpoints fail
    the way every other gateway-backed view already fails."""
    gw = FakeGateway()
    gw.raises = GatewayUnavailable("gateway1 is not listening")
    with pytest.raises(GatewayUnavailable):
        Catalog(gw).tables()


def test_a_refresh_that_fails_keeps_serving_the_cached_answer_with_backoff():
    """The 15-minute re-ask must not turn a gateway outage into an error on every request."""
    now = [0.0]
    gw = FakeGateway()
    cat = Catalog(gw, clock=lambda: now[0])
    first = cat.tables()
    gw.raises = GatewayUnavailable("gateway1 is not listening")
    now[0] = Catalog.COMPLETE_TTL_SECONDS
    assert cat.tables() is first
    gw.raises = None
    now[0] += Catalog.PARTIAL_RETRY_SECONDS - 1
    asked = len(gw.routed)
    assert cat.tables() is first and len(gw.routed) == asked, "backed off: not asked again"
    now[0] += 1
    cat.tables()
    assert len(gw.routed) > asked, "asked again once the wait has passed"


def test_a_partial_refresh_keeps_the_tables_it_lacks():
    """A rebuild that finds only some described tables (an rdb mid-restart) must not make the
    tables it lacks vanish: they are kept from the answer before until a complete one comes."""
    from uqf_frontend.gateway import FAKE_SCHEMA

    now = [0.0]
    gw = FakeGateway()
    cat = Catalog(gw, clock=lambda: now[0])
    first = cat.tables()
    assert "trades" in first
    gw._responses[queries.SCHEMA] = [r for r in FAKE_SCHEMA if r["table"] == "position"]
    now[0] = Catalog.COMPLETE_TTL_SECONDS
    assert cat.tables() == first, "the tables it lacks are kept"
    assert cat.table("trades").name == "trades"
    gw._responses[queries.SCHEMA] = FAKE_SCHEMA
    now[0] += Catalog.PARTIAL_RETRY_MAX_SECONDS
    assert "trades" in cat.tables(), "and a complete one follows"


def test_a_refresh_follows_the_catalog_while_a_table_is_absent():
    """One described table that is not held (an HDB-only table, the HDB down) must not freeze the
    answer: a table delisted from .qcat is gone and a live-added column shows (#3684)."""
    now = [0.0]
    gw = _G(
        ["fx_secret", "quote", "later"], {"fx_secret": ["px"], "quote": ["px"], "later": ["px"]}
    )
    cat = Catalog(gw, clock=lambda: now[0])  # ty: ignore[invalid-argument-type]
    assert sorted(cat.tables()) == ["fx_secret", "later", "quote"]
    gw.described = ["quote", "later"]
    gw.cols = {"quote": ["px", "venue"]}  # `later` is not held
    now[0] = Catalog.COMPLETE_TTL_SECONDS
    assert sorted(cat.tables()) == ["later", "quote"]
    assert list(cat.table("quote").columns) == ["px", "venue"]
    with pytest.raises(ValidationFailed):
        cat.table("fx_secret")


class _G:
    """A gateway answering from `described` (table names) and `cols` (table -> column names)."""

    def __init__(self, described, cols):
        self.described, self.cols = described, cols

    def call(self, proc, *a):
        return [{"table": t, "description": t} for t in self.described]

    def route(self, proc, a, tiers):
        if tiers != ["rdb"]:
            return []
        return [{"table": t, "column": c, "kind": "f"} for t, cs in self.cols.items() for c in cs]


def test_an_unknown_table_is_refused_listing_the_ones_that_are_known():
    cat = _catalog(
        described=[{"table": "trades", "description": "Client fills"}],
        schema=[{"table": "trades", "column": "sym", "kind": "s"}],
    )
    with pytest.raises(ValidationFailed, match="queryable tables are: trades"):
        cat.table("nope")


# ------------------------------------------------------------------- decimals


def test_a_float_gets_five_places_by_default():
    tbl = Table(name="t", columns={"px": QType.FLOAT}, description="d")
    assert tbl.decimals_for("px") == 5


def test_an_instant_gets_three_places_by_default():
    tbl = Table(name="t", columns={"time": QType.TIMESTAMP}, description="d")
    assert tbl.decimals_for("time") == 3


def test_a_symbol_has_no_decimals():
    tbl = Table(name="t", columns={"sym": QType.SYMBOL}, description="d")
    assert tbl.decimals_for("sym") is None


def test_a_vector_column_has_no_decimals():
    tbl = Table(name="t", columns={"bids": QType.LIST}, description="d")
    assert tbl.decimals_for("bids") is None


def test_an_unknown_column_has_no_decimals():
    tbl = Table(name="t", columns={"px": QType.FLOAT}, description="d")
    assert tbl.decimals_for("absent") is None


def test_a_table_wide_setting_applies_to_its_numeric_columns():
    tbl = Table(
        name="t",
        columns={"px": QType.FLOAT, "sym": QType.SYMBOL},
        description="d",
        decimals=2,
    )
    assert tbl.decimals_for("px") == 2
    assert tbl.decimals_for("sym") is None


def test_a_column_setting_beats_its_table():
    tbl = Table(
        name="t",
        columns={"px": QType.FLOAT, "size": QType.FLOAT},
        description="d",
        decimals=2,
        column_decimals={"size": 0},
    )
    assert tbl.decimals_for("px") == 2
    assert tbl.decimals_for("size") == 0


def test_a_restarting_rdb_does_not_hide_held_tables_while_another_was_never_published():
    now = [0.0]
    gw = _G(["quote", "trade", "never"], {"quote": ["px"], "trade": ["px"]})
    cat = Catalog(gw, clock=lambda: now[0])  # ty: ignore[invalid-argument-type]
    assert sorted(cat.tables()) == ["quote", "trade"]
    gw.cols = {"quote": ["px"]}  # the rdb restarted and has not subscribed trade yet
    now[0] = Catalog.PARTIAL_RETRY_SECONDS
    assert sorted(cat.tables()) == ["quote", "trade"]


def test_a_kept_table_takes_its_description_from_the_current_qcat_and_the_answer_is_sorted():
    now = [0.0]
    gw = _G(["zeta", "alpha", "never"], {"zeta": ["px"], "alpha": ["px"]})
    cat = Catalog(gw, clock=lambda: now[0])  # ty: ignore[invalid-argument-type]
    assert list(cat.tables()) == ["alpha", "zeta"]
    gw.cols = {"alpha": ["px"]}
    gw.call = lambda proc, *a: [  # ty: ignore[invalid-assignment]
        {"table": t, "description": "new " + t} for t in ("zeta", "alpha", "never")
    ]
    now[0] = Catalog.PARTIAL_RETRY_SECONDS
    got = cat.tables()
    assert list(got) == ["alpha", "zeta"] and got["zeta"].description == "new zeta"
