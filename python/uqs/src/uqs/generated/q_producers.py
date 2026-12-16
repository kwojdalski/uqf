"""q facts uqs reads, generated from the q tree - DO NOT EDIT.

Written by scripts/generate/q_facts.py, which loads src/ under KDB-X and
reads each value (#818). A hook runs it with --check, so a change to any of
these in q fails the commit until this file is regenerated.
"""

#: table -> the jobs that write it, reactions included - .qetl.dag.producers (#1862)
DAG_PRODUCERS: dict[str, tuple[str, ...]] = {
    "arbitrage": ("arbitrage",),
    "book_levels": ("book_levels_mock",),
    "book_liquidity_1m": (
        "book_liquidity_1m",
        "hdb_book_liquidity_1m_backfill",
    ),
    "client_flow": ("kafka_flow",),
    "config_change": (
        "cross_arbitrage",
        "fx_positions",
        "superbook",
    ),
    "cross_arbitrage": ("cross_arbitrage",),
    "crypto_book": ("crypto_mock",),
    "crypto_book_1s": (
        "crypto_book_1s",
        "hdb_crypto_book_backfill",
    ),
    "crypto_markout": (
        "crypto_markout",
        "hdb_crypto_markout_backfill",
    ),
    "crypto_public_trades": ("crypto_mock",),
    "crypto_trade_markout": (
        "crypto_trade_markout",
        "hdb_crypto_trade_markout_backfill",
    ),
    "crypto_trades": ("crypto_mock",),
    "deal_positions": ("demo_deals~rebuild_positions",),
    "demo_deals": (
        "demo_deals_backfill",
        "demo_deals_feed",
    ),
    "duckdb_deals": ("duckdb_deals_backfill",),
    "eq_markout": (
        "eq_markout",
        "hdb_eq_markout_backfill",
    ),
    "event_tape": ("demo_events_backfill",),
    "exec_bar": (
        "exec_bars",
        "hdb_exec_bars_backfill",
    ),
    "exec_benchmark": (
        "exec_benchmark_fills",
        "exec_benchmark_trades",
        "hdb_exec_benchmark_fills_backfill",
        "hdb_exec_benchmark_trades_backfill",
    ),
    "exec_benchmark_fit": ("hdb_exec_benchmark_fit_backfill",),
    "executions": (
        "eq_fills_backfill",
        "executions",
        "hdb_executions_rebuild_backfill",
    ),
    "flow_segment": ("hdb_flow_segment_backfill",),
    "flow_segment_drift": ("flow_segment_live",),
    "flow_segment_live": ("flow_segment_live",),
    "flow_segment_stats": (
        "flow_segment_stats",
        "hdb_flow_segment_stats_backfill",
    ),
    "fx_limit_breach": ("fx_positions",),
    "fx_markout": (
        "fx_markout",
        "hdb_fx_markouts_backfill",
    ),
    "fx_markout_wide": (
        "fx_markout_wide",
        "hdb_fx_markout_wide_backfill",
    ),
    "fx_orderbook": ("fx_orderbook_feed",),
    "fx_position": ("fx_positions",),
    "fx_position_open": ("fx_positions",),
    "imported_trades": ("upstream_trades_backfill",),
    "kafka_dead_letter": (
        "dropcopy_decoder",
        "kafka_flow",
    ),
    "kafka_message": (
        "dropcopy_file_feed",
        "dropcopy_synth",
        "kafka_feed",
    ),
    "last_value": ("last_value",),
    "market_data": (
        "hdb_market_data_rebuild_backfill",
        "market_data",
    ),
    "mkt_orderbook": ("vectorize",),
    "order_events": (
        "dropcopy_decoder",
        "hdb_order_events_backfill",
    ),
    "order_latency": (
        "hdb_order_latency_events_backfill",
        "hdb_order_latency_orders_backfill",
        "order_latency_events",
        "order_latency_orders",
    ),
    "order_lifecycle": (
        "hdb_order_lifecycle_backfill",
        "order_lifecycle",
    ),
    "order_open": ("order_lifecycle",),
    "order_outcomes": ("order_outcomes",),
    "order_quality": (
        "hdb_order_quality_backfill",
        "order_quality",
    ),
    "orders": ("fx_orders_feed",),
    "position": ("posbook",),
    "position_open": ("posbook",),
    "quote": ("fx_feed",),
    "reference_price": (
        "hdb_reference_price_backfill",
        "reference_price",
    ),
    "superbook": ("superbook",),
    "trades": ("fx_trades_feed",),
    "trades_copy": ("hdb_transfer_backfill",),
    "vol_fit": ("hdb_vol_fit_backfill",),
    "vol_measure": (
        "hdb_vol_measure_backfill",
        "hdb_vol_measure_trades_backfill",
        "vol_measure",
        "vol_measure_trades",
    ),
    "wide_orderbook": ("wide_orderbook_feed",),
}
