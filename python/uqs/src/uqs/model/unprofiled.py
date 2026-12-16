"""Standing processes no profile reaches, and why each is deliberate.

Apart from model/profiles.py because it is data that grows by one entry per
job: `uqs job new --unprofiled REASON` appends to it, and profiles.py sat at
the package's 400-line module budget, so the first exemption scaffolded
failed `test_no_module_is_still_oversized` on a file the author never touched
(#2462). Nothing but the scaffold, `uqs job remove` and the profile tests
reads it.
"""

from __future__ import annotations

#: Standing processes no profile reaches, and why each is deliberate.
#:
#: The same shape as a connector's `produces` and the catalog's hidden list: an
#: exemption carries its reason, so "nobody got round to it" cannot pass as
#: "deliberately not in a set". A process that is in neither a profile nor
#: here fails `test_every_standing_process_is_reachable`.
#:
#: Backfills are not here and do not need to be: they are bounded, hold no
#: plant connection and belong to no standing set.
UNPROFILED: dict[str, str] = {
    "demo_deals_feed1": (
        "on demand: the streaming twin of deals_backfill1 over the demo_deals source, the "
        "example pair `uqs job check demo_deals` verifies - `uqs start demo_deals_feed1`, "
        "never with the stack"
    ),
    "kafka_flow1": (
        "a live external feed - its rows come from a Kafka consumer (the q feed "
        "kafka_feed1, or `uqs connector start kafka`), so it is started with that or not at all"
    ),
    "kafka_feed1": (
        "a live external feed - it consumes a Kafka topic with KX's kfk library "
        "(UQF_KFK_HOME, UQF_KAFKA_BROKERS), so it is started on demand, never with the stack"
    ),
    "exec_bars1": (
        "on demand: it bars the executions tape, which the fx and crypto chains "
        "both publish, so it belongs to neither profile - `uqs start exec_bars1` "
        "alongside whichever is running"
    ),
    "order_quality1": (
        "on demand: it reads `order_outcomes`, which order_outcomes1 derives from "
        "the `orders` fxordersfeed1 publishes in the fx and default sets, and the "
        "two need two plant slots where fx has 1 plant slot free - "
        "`uqs start order_quality1` once something else is stopped, or on its own "
        "with fxordersfeed1 and order_outcomes1"
    ),
    "order_outcomes1": (
        "on demand: it normalizes the `orders` fxordersfeed1 publishes into the "
        "order-outcome contract for order_quality1, which cannot join fx beside it "
        "(fx has 1 plant slot free) - `uqs start order_outcomes1` alongside "
        "order_quality1"
    ),
    "book_liquidity_1m1": (
        "on demand: it reads `market_data`, which marketdata1 publishes in the fx and "
        "default sets; fx has 1 plant slot free, which it, fxmarkout1 and fxmarkoutwide1 "
        "cannot all take, so none holds it - `uqs start book_liquidity_1m1` alongside "
        "a market_data feed"
    ),
    "booklevelsmock1": (
        "on demand: a synthetic LP book feed, INSTEAD of a site's gateway that publishes "
        "book_levels, never beside it - `uqs start booklevelsmock1` with marketdata1"
    ),
    "tap1": (
        "a diagnostic subscriber chosen at runtime: which table it taps is an "
        "argument, so there is no standing set it belongs to"
    ),
    "alert_sink1": (
        "an outbound sink that needs a webhook URL (UQF_SOURCE_CRED_ALERT_SINK) "
        "and refuses to run without one, so it starts only when asked"
    ),
    "fxmarkout1": (
        "on demand: it needs an executions and a market_data source a site "
        "wires in, and fx has 1 plant slot free, which it, fxmarkoutwide1 and "
        "book_liquidity_1m1 cannot all take"
    ),
    "eq_markout1": "on demand: it needs live equity fills, which no feed here publishes",
    "fxmarkoutwide1": (
        "on demand: the wide layout of fx_markout1, started with it when a site "
        "wants both layouts - fx has 1 plant slot free, which it and fxmarkout1 "
        "cannot both take"
    ),
    "reference_price1": (
        "reference prices are computed on demand from the market stream; no "
        "desk workflow starts it by default"
    ),
    "flow_segment_live1": (
        "on demand: it assigns each public trade a flow segment as its markouts "
        "arrive, from the stored model - started by hand next to "
        "crypto_trade_markout1, never with the stack"
    ),
    "flow_segment_stats1": (
        "on demand: it rolls flow_segment_live's complete rows into interval "
        "statistics - started by hand next to flow_segment_live1, never with "
        "the stack"
    ),
    "exec_benchmark_trades1": (
        "on demand: it buffers the books around every public print until the reversion's "
        "horizon has passed - started by hand next to the recorder, never with the stack"
    ),
    "exec_benchmark_fills1": (
        "on demand: it buffers the books around every fill until the reversion's horizon "
        "has passed - started by hand next to the recorder, never with the stack"
    ),
    "vol_measure1": (
        "on demand: it buffers an hour of every book market_data carries to publish "
        "the volatility measures over the last 30 seconds, 5 minutes and hour - started "
        "by hand, never with the stack"
    ),
    "vol_measure_trades1": (
        "on demand: it buffers an hour of crypto_public_trades to publish the trade "
        "volatility measures - started by hand, never with the stack"
    ),
    "dropcopy_decoder1": ("needs a drop-copy producer; started with the producer"),
    "dropcopy_synth1": (
        "a synthetic producer for the drop-copy demo and tests; started with "
        "dropcopy_decoder1 when wanted"
    ),
    "dropcopy_file_feed1": (
        "tails a drop-copy log file when UQF_DROPCOPY_FILE names one; started "
        "with dropcopy_decoder1 when wanted"
    ),
    "order_lifecycle1": (
        "a child-order lifecycle needs the drop-copy decoder beside it; started "
        "with dropcopy_decoder1 when wanted"
    ),
    "order_latency_events1": (
        "per-report order latency needs the drop-copy decoder beside it; started "
        "with dropcopy_decoder1 when wanted"
    ),
    "order_latency_orders1": (
        "per-order latency needs order_lifecycle1 beside it; started with "
        "order_lifecycle1 when wanted"
    ),
}
