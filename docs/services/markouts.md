# Execution quality (markouts)

How good was each fill? A markout compares a fill's price with the market mid a
short time after it. If you bought and the mid then rose, the fill was good.

This page covers real crypto fills and equity fills, scored over the canonical
`executions` and `market_data` like the [normalized FX markouts](fx-markout.md).

## `crypto_markout1`

`crypto_markout1` (`src/etl/streaming/crypto_markout.q`) subscribes to the
canonical `executions` and `market_data` and scores the crypto fills among them
(a BASE-QUOTE symbol such as `BTC-USDT`; the FX fills in the same table are not
routable by the crypto domain and are dropped). It never reads
`crypto_sim_fills`: simulated and real execution are kept apart. Like
`fxmarkout1`, it is a horizon job over the [markout
core](../architecture/markout-contract.md): it queues each fill and, once a
second, scores the ones whose 10s horizon has passed and whose books have caught
up. The result is `crypto_markout`, in the contract's long layout: a row per
fill, horizon (1s and 10s) and component (`total`, and `execution` for the move
from the fill to the reference at the fill).

- **The reference is the best mid across venues.** At `source_time + horizon`,
  each venue's latest top of book counts unless it is more than five seconds old
  (`.qf.mkt.reference_max_age`). The highest bid and lowest ask over the venues
  left give the mid. A venue that went quiet does not set the price. `posbook1`
  marks crypto positions with the same function.
- **A crossed reference is flagged.** `crossed_ref` is 1b on a row whose
  reference was crossed - best bid above best ask - at the fill or at the
  horizon, which a `quote_group` can produce because the best bid and ask are
  taken independently across its routes (a single crossed book sets it too). The
  row is still priced and its status unchanged: a caveat, not a disposition. The
  fill's reference is the book strictly before it, never one stamped at the
  fill's own nanosecond.
- **Three measures without the spread (#3135, #3136, #3137).** `markout_mid` is
  the move from the mid at the fill to the horizon's mid, `markout_spread` the
  `total` move in half-spreads at the fill (-1 is exactly the half-spread paid),
  and `markout_vol` the move over the volatility of the mid before the fill -
  null unless the job's spec sets `vol_lookback`. `measure_status` says why one
  is null: `no_spread` for a zero or crossed spread, `thin_vol` for a lookback
  with too few priced returns. See the
  [contract](../architecture/markout-contract.md#core-columns).
- **Basis points, and the fee.**
  `markout_bps = side x 10000 x (ref - price) / price`, positive when the market
  moved in your favour. `fee_quote` is the fill's fee in the quote currency (a
  fee in the base currency is valued at the fill price; one in any third
  currency is null, not free), `fee_bps` that as a share of notional, and
  `markout_net_bps` the markout less it, on the `total` row.
- **Both clocks are the venue's.** cryptorust's fills recorder sends the venue's
  own time for each fill (`crypto_trades.source_time`, from the exchange's trade
  time). The `executions` normalizer keeps it, on the `venue` clock, where there
  is one, and falls back to the plant's receipt `time` on the `receipt` clock
  where there is not (a row recorded before the column, or by a recorder that
  predates it). The core scores a fill only against books on its own clock, so a
  receipt-clock fill is a `clock_mismatch` row naming why, with no bps, instead
  of a figure that mixes two clocks.
- **USDT is declared worth 1 USD.** Amounts are reported in USD (the
  configuration snapshot's `report_ccy`, #1999), through a fixed rate the spec
  declares and every row marks (`rate_source` is `fixed`). A site with a
  USDT-USD book declares it in the spec instead.

A fill with no live book at a horizon keeps its row, with a null `ref_t1` and
`markout_bps` and the status `unavailable`.

The bounded twin, `hdb_crypto_markout_backfill1`, scores the HDB's `executions`
and `market_data` with the same transform and writes the same table under the
key `(venue, sym, fill_id, horizon, kind, step)`, replacing what the live job
wrote for the window: the fills it never saw. For a fill delivered once, on time
and with its books in order, the live row and the refilled row are the same row;
[Where live and a refill differ](fx-markout.md#where-live-and-a-refill-differ)
lists the rest, which every horizon job shares.

It does not start with the stack. `uqs start --profile crypto` starts it with
`cryptomock1`, `executions1` and `marketdata1`; next to cryptorust's real
recorders, start it on its own.

## `crypto_trade_markout1`

`crypto_trade_markout1` (`src/etl/streaming/crypto_trade_markout.q`) is
`crypto_markout1` over the market's own flow instead of our fills. It subscribes
to `crypto_public_trades` - every trade a venue printed, with its aggressor -
and `market_data`, and scores each trade at the crypto spec's horizons (1s and
10s) against the best mid across venues, publishing the long layout onto
`crypto_trade_markout`. The spec, core and domain are `crypto_markout1`'s;
`src/etl/transforms/crypto_trade_markout_outputs.q` only reshapes a trade into
the execution the core takes.

What differs from a fill:

- **The side is the aggressor.** `side` is +1 when a buy lifted the offer and -1
  when a sell hit the bid, so a positive `markout_bps` means the market moved
  the way the aggressor leaned - the figure flow segmentation reads.
- **No fee.** `fee_quote` and `fee_bps` are 0, so `markout_net_bps` equals
  `markout_bps` on the `total` row.
- **A trade with no reported aggressor is not signed.** The venue says `unknown`
  as `side` 0, and the trade is never given a direction. Its rows exist - one
  per horizon and component, like any trade's - but carry `side` 0, status
  `unknown_side` and a null move, amount and bps. A row with no reference to
  price keeps its own status (`unavailable`, `clock_mismatch`), so an unsigned
  trade never reads as priced when it was not. The references (`ref_t0`,
  `ref_t1`) stay, because the mid at the trade is true whatever the aggressor
  was. A trade delivered more than once is scored as its last delivery, signed
  or not: one key, one set of rows.
- **Only trades with a venue time are scored.** The books are on the venue's
  clock, and a trade without a `source_time` could only be a `clock_mismatch`
  row; it stays in `crypto_public_trades` and out of this dataset.
- **The id is a string.** `fill_id` is the trade's own id, and (`venue`,
  `fill_id`, `horizon`, `kind`, `step`) is the key.

Nothing here reaches `executions` or `crypto_markout`: mixing everyone's trades
into our fills would make every figure about our execution a figure about the
market.

`hdb_crypto_trade_markout_backfill1` is the bounded twin: it scores a window of
the HDB's `crypto_public_trades` and `market_data` with the same transform and
writes the same table, replacing what the live job wrote, so the trades
`crypto_trade_markout1` never saw are marked out too. Under clean delivery the
live and the refilled row for one trade are identical
(`tests/q/test_crypto_trade_markout.q`); a trade is `(venue; sym; trade_id)`,
since a venue numbers its public trades per symbol.

### Crossing and grouping quotes (both crypto datasets)

`crypto_markout` and `crypto_trade_markout` price a pair against its own books
unless the crypto spec says otherwise (#3052). Two optional keys, shared by both
datasets because they share the spec and the domain
(`src/etl/transforms/crypto_markout.q`); a spec without them is exactly the
single-pair behaviour above, and the shipped spec's `config_id` is unchanged.

- **A synthetic cross per venue.** `cross_quote` maps a venue to its stable
  quote (`binance_spot`: `USDT`, `coinbase_spot`: `USD`) and `cross_listed` to
  the symbols that venue lists. A BASE-QUOTE fill whose quote is not the venue's
  stable is priced from BASE-Q and QUOTE-Q on the venue's own Q: ETH-BTC on
  `binance_spot` is ETH-USDT chained with BTC-USDT inverted, ETH-USD over
  BTC-USD on `coinbase_spot`. A leg the venue lists the other way round
  (`USDT-ETH` for ETH-USDT) is inverted; a leg it lists neither way is
  `no_route`, never a fallback to a different pair. The resolver is called per
  (symbol, venue) because the route depends on where the fill was dealt, and it
  reads the spec's listing, never which books exist. The legs' books are the
  market's, best across venues, as any pair's are; the venue chooses only which
  quote they are in.
- **One reference across stable quotes.** `quote_group` (`USDT`, `USD`, `USDC`)
  makes a fill quoted in any of them reference every BASE-Q book of the group as
  one instrument. Each is converted through the report currency first, by the
  spec's own `rates`: a live `QUOTE-REPORT` book (`USDT` from source `x`'s
  `USDT-USD`, say) read at the reference's own instant, or a declared fixed rate
  (`USDC` worth 0.99 USD, say). A group quote that is neither the report
  currency nor in `rates` is refused when the spec is validated: the equivalence
  is never assumed to be 1. The best bid and ask are then taken across the
  group, and the reference stays in the fill's own quote currency, so `move` and
  the money are what they were. A member with no book does not set the price,
  but the horizon is priced over the members that priced the execution: one of
  them gone quiet at the horizon, or a member that quotes while its conversion
  rate is missing, leaves the row `unavailable` rather than moving the reference
  ([markout contract](../architecture/markout-contract.md#resolver-contract),
  #3144). Live, readiness waits for ANY ONE member: the job declares each
  member's pair (with the rate legs of its quote) as an alternative (`any_of`,
  #3572), so a member that never quotes does not hold the fill. The price is
  that the fill is scored on the books held once the first member has answered:
  a slower member's book still in flight is not in the row, where the bounded
  twin, which sees every book, would use it. A fill no member answers is held
  until `expire_after`, then scored on what is held and recorded in `expired`.

Both are exercised by `tests/q/test_crypto_markout_routes.q` and section 9 of
the notebook `scripts/examples/notebooks/04_markouts.qnb`. The keys are set in
`.qpipe.transform.crypto_markout_outputs.job_spec`, the one spec both datasets
and their twins read: one edit, and a new configuration snapshot.

## `eq_markout1`

`eq_markout1` (`src/etl/streaming/eq_markout.q`) is the same job over the equity
domain (`src/etl/transforms/eq_domain.q`, #1981). It scores the fills of the
equity venues among the canonical `executions` (`XNAS`, named once in
`.qetl.venue`, `src/etl/core/venue_market.q`, which says which market every
venue is, #2650) against the equity venues' books in `market_data`, and
publishes `eq_markout` in the contract's long layout: a row per fill, horizon
(5s, 30s and 1min) and component (`total`, and `execution`). The FX and crypto
fills of the same table are not kept: the equity domain prices any symbol, so
the venue is what tells a fill's dataset.

- **The reference is the mid of the venue's book.** At `source_time + horizon`
  the latest top of book counts unless it is more than a minute old (`max_age`).
  A minute, not the five seconds FX and crypto use: an equity touch can sit
  unchanged for far longer than a currency pair's, and a limit tighter than the
  quiet periods would turn them into holes.
- **Basis points.** `markout_bps = 10000 x move / price`, positive when the
  market moved in your favour. The fill's commission is not netted: no rule for
  turning a per-share or per-order fee into a share of notional is declared yet.
- **A horizon past the close is read at the close (#3573).** The spec's sessions
  are the US regular session (09:30 to 16:00 New York, as UTC instants, daylight
  time included; 13:00 on the day after Thanksgiving, Christmas Eve and 3 July)
  for every NYSE trading day of 2026 to 2028, and by the same rule outside it. A
  horizon that falls after its session's close, or on it, is scored on the last
  book at or before the close (the `max_age` limit applies as at any instant),
  never on the next open's book: the move to that is an overnight gap, not
  execution quality. This is the equity domain's `cap` hook, one function
  (`.qpipe.transform.eq_markout_outputs.cap`) that the bounded twin's frame and
  the live job's readiness (`closes`) both call, so they agree. It is a change
  of value: before it, the rows across the close were `unavailable` with a null
  move. A fill outside every session, or across a halt, is still `unavailable`.
  Worked in `tests/q/test_hdb_eq_markout_backfill.q`: a META sell ten seconds
  before the close is priced at 5s, 30s and 1min, the last two on the 20:59:54
  book. Only a domain with a session calendar caps: FX and crypto are 24h and
  nothing changes for them. Live, a capped fill is ready once the close and the
  lateness have passed, on the books held, without waiting for a book at or
  after the close (none is stamped there); `expire_after` still gives up on a
  fill no rule makes ready, such as one whose symbol has no book. The twin's
  window readiness (`complete_through`) is unchanged: the last window of a
  session waits until books after it exist, a delay, not a different value. The
  calendar skips NYSE holidays, has no extended hours and is data in the spec,
  so a site with another declares its own. A site's own calendar is used exactly
  as declared, for every date: the NYSE rule extends only the shipped one, so a
  fill after the last session a site declared is `unavailable`, like any other
  fill outside every session.
- **Both clocks are the venue's.** cryptorust's fills recorder sends the venue's
  own time for each fill (`crypto_trades.source_time`, from the exchange's trade
  time). The `executions` normalizer keeps it, on the `venue` clock, where there
  is one, and falls back to the plant's receipt `time` on the `receipt` clock
  where there is not (a row recorded before the column, or by a recorder that
  predates it). The core scores a fill only against books on its own clock, so a
  receipt-clock fill is a `clock_mismatch` row naming why, with no bps, instead
  of a figure that mixes two clocks.
- **USDT is declared worth 1 USD.** Amounts are reported in USD (the
  configuration snapshot's `report_ccy`, #1999), through a fixed rate the spec
  declares and every row marks (`rate_source` is `fixed`). A site with a
  USDT-USD book declares it in the spec instead.

A fill with no live book at a horizon keeps its row, with a null `ref_t1` and
`markout_bps` and the status `unavailable`.

The bounded twin, `hdb_crypto_markout_backfill1`, scores the HDB's `executions`
and `market_data` with the same transform and writes the same table under the
key `(venue, sym, fill_id, horizon, kind, step)`, replacing what the live job
wrote for the window: the fills it never saw. For a fill delivered once, on time
and with its books in order, the live row and the refilled row are the same row;
[Where live and a refill differ](fx-markout.md#where-live-and-a-refill-differ)
lists the rest, which every horizon job shares.

It does not start with the stack. `uqs start --profile crypto` starts it with
`cryptomock1`, `executions1` and `marketdata1`; next to cryptorust's real
recorders, start it on its own.

## `crypto_trade_markout1`

`crypto_trade_markout1` (`src/etl/streaming/crypto_trade_markout.q`) is
`crypto_markout1` over the market's own flow instead of our fills. It subscribes
to `crypto_public_trades` - every trade a venue printed, with its aggressor -
and `market_data`, and scores each trade at the crypto spec's horizons (1s and
10s) against the best mid across venues, publishing the long layout onto
`crypto_trade_markout`. The spec, core and domain are `crypto_markout1`'s;
`src/etl/transforms/crypto_trade_markout_outputs.q` only reshapes a trade into
the execution the core takes.

What differs from a fill:

- **The side is the aggressor.** `side` is +1 when a buy lifted the offer and -1
  when a sell hit the bid, so a positive `markout_bps` means the market moved
  the way the aggressor leaned - the figure flow segmentation reads.
- **No fee.** `fee_quote` and `fee_bps` are 0, so `markout_net_bps` equals
  `markout_bps` on the `total` row.
- **A trade with no reported aggressor is not signed.** The venue says `unknown`
  as `side` 0, and the trade is never given a direction. Its rows exist - one
  per horizon and component, like any trade's - but carry `side` 0, status
  `unknown_side` and a null move, amount and bps. A row with no reference to
  price keeps its own status (`unavailable`, `clock_mismatch`), so an unsigned
  trade never reads as priced when it was not. The references (`ref_t0`,
  `ref_t1`) stay, because the mid at the trade is true whatever the aggressor
  was. A trade delivered more than once is scored as its last delivery, signed
  or not: one key, one set of rows.
- **Only trades with a venue time are scored.** The books are on the venue's
  clock, and a trade without a `source_time` could only be a `clock_mismatch`
  row; it stays in `crypto_public_trades` and out of this dataset.
- **The id is a string.** `fill_id` is the trade's own id, and (`venue`,
  `fill_id`, `horizon`, `kind`, `step`) is the key.

Nothing here reaches `executions` or `crypto_markout`: mixing everyone's trades
into our fills would make every figure about our execution a figure about the
market.

`hdb_crypto_trade_markout_backfill1` is the bounded twin: it scores a window of
the HDB's `crypto_public_trades` and `market_data` with the same transform and
writes the same table, replacing what the live job wrote, so the trades
`crypto_trade_markout1` never saw are marked out too. Under clean delivery the
live and the refilled row for one trade are identical
(`tests/q/test_crypto_trade_markout.q`); a trade is `(venue; sym; trade_id)`,
since a venue numbers its public trades per symbol.

### Crossing and grouping quotes (both crypto datasets)

`crypto_markout` and `crypto_trade_markout` price a pair against its own books
unless the crypto spec says otherwise (#3052). Two optional keys, shared by both
datasets because they share the spec and the domain
(`src/etl/transforms/crypto_markout.q`); a spec without them is exactly the
single-pair behaviour above, and the shipped spec's `config_id` is unchanged.

- **A synthetic cross per venue.** `cross_quote` maps a venue to its stable
  quote (`binance_spot`: `USDT`, `coinbase_spot`: `USD`) and `cross_listed` to
  the symbols that venue lists. A BASE-QUOTE fill whose quote is not the venue's
  stable is priced from BASE-Q and QUOTE-Q on the venue's own Q: ETH-BTC on
  `binance_spot` is ETH-USDT chained with BTC-USDT inverted, ETH-USD over
  BTC-USD on `coinbase_spot`. A leg the venue lists the other way round
  (`USDT-ETH` for ETH-USDT) is inverted; a leg it lists neither way is
  `no_route`, never a fallback to a different pair. The resolver is called per
  (symbol, venue) because the route depends on where the fill was dealt, and it
  reads the spec's listing, never which books exist. The legs' books are the
  market's, best across venues, as any pair's are; the venue chooses only which
  quote they are in.
- **One reference across stable quotes.** `quote_group` (`USDT`, `USD`, `USDC`)
  makes a fill quoted in any of them reference every BASE-Q book of the group as
  one instrument. Each is converted through the report currency first, by the
  spec's own `rates`: a live `QUOTE-REPORT` book (`USDT` from source `x`'s
  `USDT-USD`, say) read at the reference's own instant, or a declared fixed rate
  (`USDC` worth 0.99 USD, say). A group quote that is neither the report
  currency nor in `rates` is refused when the spec is validated: the equivalence
  is never assumed to be 1. The best bid and ask are then taken across the
  group, and the reference stays in the fill's own quote currency, so `move` and
  the money are what they were. A member with no book does not set the price,
  but the horizon is priced over the members that priced the execution: one of
  them gone quiet at the horizon, or a member that quotes while its conversion
  rate is missing, leaves the row `unavailable` rather than moving the reference
  ([markout contract](../architecture/markout-contract.md#resolver-contract),
  #3144). Live, readiness waits for ANY ONE member: the job declares each
  member's pair (with the rate legs of its quote) as an alternative (`any_of`,
  #3572), so a member that never quotes does not hold the fill. The price is
  that the fill is scored on the books held once the first member has answered:
  a slower member's book still in flight is not in the row, where the bounded
  twin, which sees every book, would use it. A fill no member answers is held
  until `expire_after`, then scored on what is held and recorded in `expired`.

Both are exercised by `tests/q/test_crypto_markout_routes.q` and section 9 of
the notebook `scripts/examples/notebooks/04_markouts.qnb`. The keys are set in
`.qpipe.transform.crypto_markout_outputs.job_spec`, the one spec both datasets
and their twins read: one edit, and a new configuration snapshot.

## `eq_markout1`

`eq_markout1` (`src/etl/streaming/eq_markout.q`) is the same job over the equity
domain (`src/etl/transforms/eq_domain.q`, #1981). It scores the fills of the
equity venues among the canonical `executions` (`XNAS`, named once in
`.qetl.venue`, `src/etl/core/venue_market.q`, which says which market every
venue is, #2650) against the equity venues' books in `market_data`, and
publishes `eq_markout` in the contract's long layout: a row per fill, horizon
(5s, 30s and 1min) and component (`total`, and `execution`). The FX and crypto
fills of the same table are not kept: the equity domain prices any symbol, so
the venue is what tells a fill's dataset.

- **The reference is the mid of the venue's book.** At `source_time + horizon`
  the latest top of book counts unless it is more than a minute old (`max_age`).
  A minute, not the five seconds FX and crypto use: an equity touch can sit
  unchanged for far longer than a currency pair's, and a limit tighter than the
  quiet periods would turn them into holes.
- **Basis points.** `markout_bps = 10000 x move / price`, positive when the
  market moved in your favour. The fill's commission is not netted: no rule for
  turning a per-share or per-order fee into a share of notional is declared yet.
- **The session close is a boundary, not a gap.** The spec's sessions are the US
  regular session (09:30 to 16:00 New York, as UTC instants, daylight time
  included; 13:00 on the day after Thanksgiving, Christmas Eve and 3 July) for
  every NYSE trading day of 2026 to 2028, and by the same rule outside it. A
  `[open, close)` interval: a pair whose horizon crosses the close, or lands
  exactly on it, is `unavailable` with a null move, whatever book the next
  session has already published; so is a fill outside every session. Worked by
  hand in `src/etl/transforms/eq_markout_outputs.q` and
  `tests/q/test_hdb_eq_markout_backfill.q`: a META sell ten seconds before the
  close is priced at 5s and unavailable at 30s and 1min. The calendar skips NYSE
  holidays, has no extended hours and is data in the spec, so a site with
  another declares its own, used exactly as declared: only the shipped calendar
  is extended past its years. Live readiness does not read the calendar: a fill
  whose furthest horizon falls after the close waits for books that come only at
  the next open, so it is published at `expire_after`, on the books held, and
  recorded in `expired`. Its rows are the twin's (`tests/q/test_eq_markout.q`);
  only their time and the `expired` entry differ (#3170).
- **Both clocks are the venue's.** The Databento bundle's books are on the
  `venue` clock and so are the fills `eq_fills_backfill1` declares; a fill on
  the `receipt` clock is a `clock_mismatch` row, as for crypto.
- **Prices in USD.** The instruments are USD quoted (`eq_domain`'s default,
  overridable per instrument), so no rate is read.

`eq_markout1` does not start with the stack, and is in no profile. Equity books
reach `market_data` from the Databento bundle's `databento1`, but no live feed
in this tree publishes equity fills onto `executions`: `eq_fills_backfill1`
lands a drop's fills in the HDB. `hdb_eq_markout_backfill1` is the bounded twin
and, until a live fills feed exists, the job that does the work. It scores the
HDB's equity-venue `executions` against its `market_data` with the same
transform and writes the same table under the key
`(venue, sym, fill_id, horizon, kind, step)`, so under clean delivery a live row
and a refilled one are the same row (`tests/q/test_eq_markout.q`). The window is
ready only once the equity books have landed past its end plus the furthest
horizon, and the equity fills past its end (`complete_through`): the fills
arrive by their own road, so books alone do not vouch for them. The equity venue
list is part of the spec's reference (`eq_venues_best_top`), so it is part of
every row's `config_id`.

```
uqs job backfill hdb_eq_markout_backfill --source-version v1 --from 2026-02-25 --to 2026-02-26
```
