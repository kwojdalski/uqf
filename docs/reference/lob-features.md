# Order-book features

Thirty features of a recorded order book over a window of time: spread, depth,
imbalance, shape and impact, order flow, and book quality. Each is a pure
function `lob_<name>[w;p]` in `.qf.mkt` (`src/market_data/lob*.q`), registered
in `.qf.mkt.lob_measures` and called through one dispatcher,
`.qf.mkt.lob_measure[name;w;p]`. The `lob` sidecar publishes them to one long
table, `lob_measure`, live and re-derived from the HDB.

![market_data books reach lob_measure through one transform, applied by the live rolling job lob_measure1 and by its HDB twin hdb_lob_measure_backfill1: ladder_of gives each book's ladder kind, lob_book cuts each window with its opening book, lob_series computes a state feature per book once and lob_reduce reduces it per window, and lob_measure computes a flow or window feature](../diagrams/lob-features.svg)

## The contract

  | Argument | Is                                                                                                                                                                                                                                            |
  | ---      | ---                                                                                                                                                                                                                                           |
  | `w`      | one instrument's books from one venue, ordered by `time`, as `.qf.mkt.lob_book` builds them: the touch (`time mid bid ask bid_size ask_size`), the four ladders, and `ladder`, each book's ladder kind. The first row may be the opening book |
  | `p`      | a dictionary or `(::)`, laid over the feature's defaults. Every feature takes `start` and `end` (the window's bounds; null means the first and last book) and `max_age` (default `.qf.mkt.reference_max_age`, 5 seconds)                      |
  | returns  | one float in the unit the registry declares; null when the window cannot support it                                                                                                                                                           |

A structural mistake throws, naming it: a missing column, an unknown feature or
param, a param of the wrong type or out of range. The `@eg` of every feature
runs against `.qf.demo.lob_window` (four books, ten seconds):

```q
q).qf.mkt.lob_measure[`spread_bps;.qf.demo.lob_window`additive;.qf.demo.lob_span]
2.25
```

`.qf.mkt.lob_book[x;tcol;start;end]` makes `w` from `market_data` rows that
already carry `ladder`: the newest book at or before `start`, then every book in
`(start, end]`.

## Ladder kinds

A book's ladder is one of two kinds, and `market_data` rows cannot say which:

  | Kind          | A level is                                   | Size Q is dealt                                                              | Depth                  |
  | ---           | ---                                          | ---                                                                          | ---                    |
  | `additive`    | a slice (an exchange book)                   | across the levels best first, at their size-weighted average                 | the sum of the sizes   |
  | `full_amount` | a price for its whole size (an FX LP ladder) | at the first level whose size is at least Q; if none, the side cannot fill Q | the largest size       |

One sweep, `.qf.mkt.lob_sweep`, prices both. Depth and imbalance read each
level's marginal size (`.qf.mkt.lob_marginal`): its own size when additive, and
on a full-amount ladder how far it raises the largest size before it. An absent
or unusable level is zero size.

The kind is a fact of the source, declared in `src/etl/core/venue_market.q`:
`.qetl.venue.ladder_sources` by source, and `.qetl.venue.ladder_markets` for a
market whose sources are all one kind (crypto is `additive`). A source's own
entry wins. To add an LP ladder:

```q
.qetl.venue.ladder_sources,:(enlist `LP_A)!enlist `full_amount
```

`.qetl.venue.ladder_of` refuses a source neither declares, rather than price it
as additive. The live job and the backfill differ here, on purpose:

- **Live**, the source's books are dropped and every other source is published.
  It is logged once:
  `book dropped - its source declares no ladder kind in .qetl.venue.ladder_sources`.
- **The backfill** refuses the whole window, whose range stays uncovered:
  `venue: no ladder kind declared for venue LP_A - declare it additive or full_amount in .qetl.venue.ladder_sources`.
  Declare the source and run the same command again. A window written without
  that source's rows would be recorded as covered, and never filled.

## Time weighting

- **Opening book.** The newest book at or before `start` describes the window
  until the next book arrives.
- **Time in force** (`.qf.mkt.lob_durations`). Each book counts from the later
  of its own time and `start` to the earliest of the next book's time, `end`,
  and its own time plus `max_age`. So the last book counts to `end`, and a book
  older than `max_age` stops counting.
- **Reduction** (`.qf.mkt.lob_agg`). A state feature has a value per book,
  reduced by `agg`: `twa` weighs each book by its time in force; `mean`, `min`,
  `max` and `p95` weigh every book in force equally; `last` is the book in force
  at `end`.
- **Cover** (`.qf.mkt.lob_cover`). The share of the window with a two-sided book
  no older than `max_age`. It is published as `two_sided_coverage`.
- **Thin windows** (`.qf.mkt.lob_thin`). A feature is null when fewer books are
  in force than its `min_obs`, or cover is below its `min_cover`. State and flow
  features need one book (`ofi_beta` two) and half cover. `mid_return_bps`,
  `unfillable_share` and `top_lifetime_s` need one book and no cover. The
  quality features are never null for thin cover.

A state feature's value per book does not depend on the window, so
`.qf.mkt.lob_series` computes it once over the longest window and
`.qf.mkt.lob_reduce` reduces it under each shorter window's start.

## The features

Agg is the default: `twa` for a state feature, which also takes `last`, `mean`,
`min`, `max` and `p95`; `none` for a flow or window feature, which is one number
per window. Params are beyond `start`, `end`, `max_age` and `agg`. VWAP(Q) is
`lob_sweep`'s price of the whole Q, null when the side cannot fill it.

  | Feature                 | Measures                                                                           | Unit           | Agg         | Params (defaults)                                 |
  | ---                     | ---                                                                                | ---            | ---         | ---                                               |
  | `spread_bps`            | quoted spread, 1e4·(ask−bid)/mid; null when crossed                                | `bps`          | `twa`       |                                                   |
  | `sweep_spread_bps`      | round trip of a clip, 1e4·(VWAP_ask(size)−VWAP_bid(size))/mid; null when crossed   | `bps`          | `twa`       | `size` 1e6                                        |
  | `sweep_cost_bps`        | one way from the mid, buy 1e4·(VWAP_ask(size)−mid)/mid                             | `bps`          | `twa`       | `size` 1e6, `direction` buy                       |
  | `microprice_offset_bps` | 1e4·(microprice−mid)/mid, positive when the bid queue is larger                    | `bps`          | `twa`       |                                                   |
  | `mid_last`              | the mid in force at `end`                                                          | `price`        | `last` only |                                                   |
  | `mid_return_bps`        | 1e4·ln(mid at end / mid at start)                                                  | `bps`          | `none`      |                                                   |
  | `depth_size`            | size of the best `levels` levels                                                   | `size`         | `twa`       | `levels` 5, `book_side` both                      |
  | `depth_within_bps`      | size within `bps` of the mid                                                       | `size`         | `twa`       | `bps` 10, `book_side` both                        |
  | `levels_quoted`         | usable levels                                                                      | `count`        | `twa`       | `book_side` both                                  |
  | `unfillable_share`      | share of fresh-book time a side (both: either) cannot fill `size`                  | `share`        | `none`      | `size` 1e6, `book_side` both                      |
  | `size_at_cost`          | largest Q whose `sweep_cost_bps` is at most `bps`, solved on the ladder            | `size`         | `twa`       | `bps` 2, `direction` buy                          |
  | `obi_l1`                | (Vb0−Va0)/(Vb0+Va0) at the touch                                                   | `ratio`        | `twa`       |                                                   |
  | `obi`                   | the same over the best `levels` levels                                             | `ratio`        | `twa`       | `levels` 5                                        |
  | `obi_decay`             | the same with level i weighed e^(−decay·i)                                         | `ratio`        | `twa`       | `levels` 10, `decay` 0.5                          |
  | `obi_within_bps`        | imbalance of the depth within `bps` of the mid                                     | `ratio`        | `twa`       | `bps` 10                                          |
  | `slope_bps`             | 1e4·\|P0−P_last\|/(mid·Σsize) over one side's best `levels` levels                 | `bps_per_size` | `twa`       | `levels` 5 (at least 2), `book_side` bid (or ask) |
  | `slope_asymmetry`       | ln(slope_bid/slope_ask), positive when the bid is thinner                          | `ratio`        | `twa`       | `levels` 5                                        |
  | `book_lambda`           | cost of `size` from the touch per unit size, buy 1e4·(VWAP_ask(size)−ask)/ask/size | `bps_per_size` | `twa`       | `size` 1e6, `direction` buy                       |
  | `impact_convexity`      | (cost(size2)/cost(size1))/(size2/size1), costs from the touch; 1 is linear         | `ratio`        | `twa`       | `size1` 1e6, `size2` 1e7, `direction` buy         |
  | `ofi_sum`               | Cont-Kukanov-Stoikov order flow imbalance, summed over the window's transitions    | `size`         | `none`      | `levels` 1                                        |
  | `ofi_norm`              | `ofi_sum` over the time-weighted depth of the same levels, both sides              | `ratio`        | `none`      | `levels` 1                                        |
  | `ofi_beta`              | OLS slope of the mid's move (bps) on the OFI of each `step` interval               | `bps_per_size` | `none`      | `levels` 1, `step` 1s                             |
  | `top_change_rate`       | transitions that change the best price or size, per second                         | `rate_per_s`   | `none`      |                                                   |
  | `top_lifetime_s`        | time between changes of a side's best price, both sides pooled                     | `seconds`      | `none`      | `stat` median (or mean)                           |
  | `crossed_share`         | share of the window the book is crossed (bid above ask)                            | `share`        | `none`      |                                                   |
  | `locked_share`          | share of the window the book is locked (bid equals ask)                            | `share`        | `none`      |                                                   |
  | `one_sided_share`       | share of the window a side has no usable level                                     | `share`        | `none`      | `book_side` either (or bid, ask)                  |
  | `two_sided_coverage`    | share of the window with a fresh two-sided book: the cover                         | `share`        | `none`      |                                                   |
  | `stale_share`           | share of the window the book in force is older than `max_age`                      | `share`        | `none`      |                                                   |
  | `max_gap_s`             | longest time in the window with no book arriving                                   | `seconds`      | `none`      |                                                   |

`direction` is buy (the ask) or sell (the bid); `book_side` is bid, ask or both
unless stated. A transition is a book arriving in `(start, end]`, compared with
the book before it. Rates and lifetimes measure the source's snapshot cadence as
much as the market, so compare a venue with itself over time. Each function's
qDoc has the exact formula and its edge cases.

## Adding a feature

Write `lob_<name>[w;p]` in `.qf.mkt`, and for a state feature its value per
book, `lob_<name>_series[w;q]`, then register it next to them, as `spread_bps`
is:

```q
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`spread_bps;`state;`time`bid`ask`mid;()!();1;0.5;`bps)
```

`kind` is `state`, `flow` or `window`; `needs` names columns of
`.qf.mkt.lob_columns`; `unit` is one of `.qf.mkt.lob_units`. A state feature may
add `agg` and `aggs`. A state feature's body is `.qf.mkt.lob_state[name;w;p]`.
Any other feature calls `.qf.mkt.lob_params[name;w;p]` first, returns null when
`.qf.mkt.lob_thin` says the window is thin, and ends with `.qf.mkt.lob_finish`.
Registering again replaces the row.

## The sidecar

`sidecars/lob/` holds two jobs that apply one transform, so the backfill
publishes the rows the live job would have:

  | Job (process)                                            | Reads                                                                               | Cadence                                                  |
  | ---                                                      | ---                                                                                 | ---                                                      |
  | `lob_measure` (`lob_measure1`)                           | `market_data`, rolling on `source_time`, look-back 5 seconds                        | 30s and 5m windows every 30s; the 1h window every 5m     |
  | `hdb_lob_measure_backfill` (`hdb_lob_measure_backfill1`) | the HDB's `market_data` for one aligned hour, plus the hour and 5 seconds before it | every 30s point of the hour, the same windows            |

The look-back is the rolling kind's `lookback` ([pipeline
declarations](pipeline-declarations.md)): it offers each window the books older
than it, so `lob_book` finds the opening book. Lateness is 10 seconds.

### Install and run

```bash
uqs job install sidecars/lob --dry-run      # the plan; a real install needs an instance
uqs start lob_measure1                      # on demand: it buffers an hour of books
uqs job backfill hdb_lob_measure_backfill --source-version v1 --from 2026-09-17T10:00 --to 2026-09-17T11:00
```

Installing into an instance is in [sidecar
bundles](../guides/sidecar-bundles.md). The backfill window must be whole
aligned hours.

### The `lob_measure` table

One row per `sym`, `venue` (the `market_data` venue), `window`, `as_of`,
`measure`, `variant` and `agg`, the backfill's key. `val` is the feature,
`cover` the window's cover and `n_books` the books in force. A value with no
support has no row, never a null.

### The default specs

`.qpipe.transform.lob_measure.spec_rows` in `sidecars/lob/hdb_lob_book.q`
declares 45 (measure; variant; agg) rows covering all 30 features. `variant`
labels the params that differ from the feature's defaults, null when none do:

  | Variant    | Params                       |
  | ---------- | ---------------------------- |
  | `l1`       | `levels` 1                   |
  | `l10`      | `levels` 10                  |
  | `bps5`     | `bps` 5                      |
  | `bps25`    | `bps` 25                     |
  | `q5m`      | `size` 5e6                   |
  | `sell`     | `direction` sell             |
  | `q5m_sell` | `size` 5e6, `direction` sell |
  | `ask`      | `book_side` ask              |

A new variant is a new row. A row's own `max_age` is the one its value and its
`cover` are computed at. It may be shorter than the job's 5 seconds
(`.qpipe.transform.lob_measure.max_age`), never longer: the books before a
window are kept only that far back, so a longer one is refused at load.
