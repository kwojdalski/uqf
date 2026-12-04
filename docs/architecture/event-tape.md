# Order/trade event tape

**Status:** contract decided 2026-09-16 (#46) and implemented: the shape in
`src/etl/sources/demo_events.q`, the features in
`src/market_data/microstructure_tape.q`. FX has no round-lot convention, so the
odd-lot size is an argument the caller passes rather than a venue constant
(#360).

## Why this exists

`quotes` in this library is periodic book **snapshots**. Features that need
every event - signed flow, arrival rates, cancel-to-trade - were blocked on a
per-event tape, and adding one was a bigger scope decision than adding a
function. This is that decision.

## Which tape this is

There are two different things people call an event tape, and they unblock
different features. This one is the **market microstructure tape**:

  |                   | market microstructure tape (this one)                                                           | OMS order-lifecycle tape (not this)                            |
  | ---               | ---                                                                                             | ---                                                            |
  | whose events      | every participant's, as the venue publishes them                                                | only our own orders                                            |
  | actions           | add / cancel / trade                                                                            | new / ack / fill / cancel / reject                             |
  | `side` on a trade | the **aggressor's** side                                                                        | our side                                                       |
  | unblocks          | flow toxicity: signed flow, VPIN, arrival rate, large-trade and odd-lot ratios, cancel-to-trade | execution quality: fill rate, hit ratio, order-to-fill latency |

The features are all in the left column: they need `action`, an aggressor `side`
and a per-event `size`.

This tree has no OMS tape. Much of execution quality works without it:
`hit_ratio_by` and `fill_ratio` read a `requests` table, and
`markout_at_horizons` reads `trades`.

## Shape

<!-- q-example: run -->
```q
event_tape:([] time:`timestamp$();  sym:`symbol$();   action:`symbol$();
               side:`long$();       size:`float$();   price:`float$();
               order_id:`long$();   pip_factor:`long$())
```

A deliberate **superset of `trades`** (`time`,`sym`,`side`,`size`,
`pip_factor`), so a tape filtered to the `` `trade `` action is trade-shaped and
the existing markout family keeps working on it. Two divergences, both
deliberate:

- **`price`, not `trade_price`.** An add or a cancel has a price and is not a
  trade; calling the column `trade_price` on an add event would be a name that
  lies. A caller feeding `markout_at_horizons` renames on the way in --- one
  `xcol`, at the boundary, where the meaning actually changes.
- **`action` is a symbol**, `` `add`cancel`trade ``, not the catalogue's
  shorthand `{A,C,T}`. A single character is an **atom** in q, so a `"A"` column
  is a char vector whose elements do not compare against a one-element string ---
  a trap this repository has hit repeatedly (`scripts/gates/policy/q_traps.py`).
  Symbols cost nothing, grep cleanly, and cannot silently fail to match.

### Columns, and two easy to mistake

  | column       | meaning                                                                                                                                                                                                                                                                                                                     |
  | ---          | ---                                                                                                                                                                                                                                                                                                                         |
  | `time`       | when the venue published the event. **Sorted ascending** — see the contract below                                                                                                                                                                                                                                           |
  | `sym`        | the instrument                                                                                                                                                                                                                                                                                                              |
  | `action`     | `` `add `` (order posted), `` `cancel `` (order pulled), `` `trade `` (execution)                                                                                                                                                                                                                                           |
  | `side`       | **`1` buy, `-1` sell**, matching the convention used throughout this library. On a `` `trade `` this is the **aggressor's** side — the side that crossed the spread — not the resting order's. That is what makes signed flow mean "buying pressure" rather than "one of the two parties was a buyer, which is always true" |
  | `size`       | the event's own quantity, **unsigned**. Sign lives in `side`, so a caller multiplies. Storing a signed size would make `sum size` meaningless                                                                                                                                                                               |
  | `price`      | the price the event happened at                                                                                                                                                                                                                                                                                             |
  | `order_id`   | links an `` `add `` to its later `` `cancel `` or `` `trade ``. Not needed by the counting ratios, needed by anything about order lifetime                                                                                                                                                                                  |
  | `pip_factor` | carried from `trades` so pip conversions work unchanged                                                                                                                                                                                                                                                                     |

### Sortedness contract

**The tape must be sorted ascending by `time`**, and functions over it say so
rather than sorting defensively. A rolling-window function over an unsorted tape
returns a plausible wrong number rather than an error (the defect
`cross_book_at` and `markout_at_horizons` guard against by **rejecting**
unsorted input), and sorting inside each function would cost O(n log n) per call
on a tape sorted by construction.

So: the ingesting worker publishes in event order, and a function given an
unsorted tape **throws**. `.qf.mkt.require_tape` is that check.

## What it unblocks

All implemented in `src/market_data/microstructure_tape.q`:
`cancel_to_trade_ratio`, `signed_trade_flow` (cumulative delta, and what `vpin`
builds on), `trade_arrival_rate`, `large_trade_ratio`, `odd_lot_trade_ratio` and
`odd_lot_imbalance` (the odd-lot size is a `threshold` argument), and `vpin`
(volume-bucketed signed flow).

The features that pool volume - `signed_trade_flow`, `cumulative_trade_flow`,
`volume_buckets`, `vpin`, `large_trade_threshold` (and the ratios over it) and
`odd_lot_imbalance` - refuse a tape whose trades span more than one sym: summing
one instrument's buys against another's sells nets two notionals, so opposite
flow cancelled. Select one sym, or call them per sym.

**`order_count_imbalance` is NOT unblocked by this.** It needs resting-order
**counts per level** (`bid_ct_NN` / `ask_ct_NN`) alongside `bid_sizes` and
`ask_sizes` in `quotes` - a snapshot-schema change, not an event-tape one. It is
an open `decision`-labelled issue, as is the other candidate that turns on
whether the concept means anything in FX.

## Ingestion

`demo_events` is a registered source under the fetch-validation contract
(`src/etl/sources/demo_events.q`). That declaration **is** the ingestion
contract: it is validated at registration, its fixture is checked against it on
every commit, and `.qetl.source.fetch_window` windows it identically to a live
source.

A worker over it is a declaration: `.qetl.job.bounded.define` stamps the
contract's names into the worker's namespace, so a worker file is its transform,
an optional check and one `define` call
(`src/etl/workers/demo_events_backfill.q`). The shell is generic because nearly
all of a bounded worker was framework glue. See
[`../guides/new-pipeline.md`](../guides/new-pipeline.md).

The source is **synthetic**: every column is one any venue's tape would carry,
and the fixture's values are invented. Nothing about a real venue's schema or a
bank's data is recoverable from it.
