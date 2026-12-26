# Flow segmentation: grouping trades by how they behave

Group flow by how it behaves - above all by its markout curve, the move of the
price at each horizon after a trade - so behavioural patterns can be found and
tracked. The worked version, with its claims checked, is notebook 9
([`09_flow_segmentation.qnb`](../../scripts/examples/notebooks/09_flow_segmentation.qnb));
this page is the design, how to run it and how to read it back. The live jobs'
parameters and the arithmetic are documented in their source headers.

## A segmentation is declared, from registered parts

The framework builds a segmentation the way it builds a markout's reference
([`reference_variant.q`](../../src/etl/core/reference_variant.q)): from parts
that are registered by name, and content-addressed. A **segmentation** names one
of each, with the statistics that go with it:

  | Part     | What it is                                                                  | Registered first entries                                                                     |
  | ---      | ---                                                                         | ---                                                                                          |
  | entity   | who is segmented: key columns, and whether it is made of many trades        | `trade` (venue, sym, fill_id), `venue`, `sym`                                                |
  | feature  | a pure function over an entity's trades, declaring the columns it reads     | `markout_curve`, `size`, `aggressor`, `time_of_day`, `venue`, `sym`, `burstiness`            |
  | window   | how many of an entity's trades count, and how much                          | `single`, `trailing[span]`, `exp_decay[halflife]`                                            |
  | model    | a rule from features to a segment                                           | `tiers[column, edges, softness]`, `kmeans[k, seed, max_silhouette]`                          |
  | label    | the name a segment earns                                                    | `curve_shape[noise_below, retain_min, revert_max]`, `named[names]`                           |

A part is given as its name (its defaults) or as
`` `name`params!(name; params) ``. The shipped declaration, `public_trade_curve`
([`src/etl/core/segmentations/public_trade_curve.q`](../../src/etl/core/segmentations/public_trade_curve.q)):

```q
.qetl.segment.define[`public_trade_curve;`entity`features`window`model`label`input`weights`fit_span`min_fit!(
    `trade;
    `markout_curve`size`aggressor`time_of_day`venue`sym;
    `single;
    `name`params!(`kmeans;`k`seed!(2 3 4 5;7));
    `name`params!(`curve_shape;`noise_below`retain_min`revert_max!(0.5;0.8;0.5));
    `crypto_trade_markout;
    `markout_curve`size`aggressor`time_of_day!3 0.5 0.5 0.5f;
    7D;
    30)];
```

Registration **validates**, and every refusal names the part: an unregistered
entity, feature, window, model or label (with what is registered); a parameter a
part does not have, or of the wrong type; a feature that needs an entity of many
trades on an entity that is one trade; a window that does not fit its entity; a
label that reads a curve or centroids the features and model do not give; names
(`named`) for a model that does not always make that many segments - a k list
may make any of its candidates, so it takes no fixed names; a `min_fit` too
small for the model's largest k; weights on features the segmentation lacks; a
window that needs more history than `fit_span`, which is all that is read: a
`trailing` span longer than it, or an `exp_decay` half-life longer than it (a
decay never ends, so at one half-life up to half its weight is still older than
what is read - give `fit_span` several half-lives). Missing keys are named
together.

The segmentation's **`config_id`** (`flow_segmentation_<16 hex digits>`) is the
digest of exactly what it declares, completed with every default, so stating a
default or writing the keys in another order is the same id, and a changed part -
a feature parameter, k, a label threshold, the input table - is a new one. Each
registered part carries a `revision`, in the digest: changing the code behind a
name without bumping it would put two calculations under one id. The snapshot is
[`config_snapshot.q`](../../src/etl/core/config_snapshot.q)'s, recorded durably
before any row naming it is published.

## What the features are

All are pure functions; the input is the **long markout layout** of
`crypto_trade_markout` (one row per trade and horizon, `move` in price units):
the markouts of public trades, with a string `fill_id`. Our own fills'
`crypto_markout` has the same layout, so segmenting those is another `input`,
not another framework.

- **`markout_curve`**: the curve at **every horizon present** in the input, in
  bps (`10000 * move / price`), divided by a volatility estimate from the same
  data: the robust standard deviation (1.4826 x the median absolute deviation)
  of the first horizon's markout across the sym's trades, shrunk toward the
  market's by the sym's trade count (`vol_shrink`, 20 trades by default). A sym
  whose own spread is zero or unknown takes the market's. A fitted model stores
  the market's figure of its fit window (`vol_anchor`), and a window it assigns
  is shrunk toward that, so a trade's coordinates do not depend on how many
  others share its window. Rows at horizons outside the model's grid are
  ignored. A trade missing any horizon of the grid is left out and counted (a
  curve with a hole is not comparable to one without). A window with trades but
  no markout at all at one of the grid's horizons is refused by name, not
  written empty. When the robust spread is zero (mostly-zero first-horizon
  markouts), the standard deviation is used.
- **`size`**: log notional. **`aggressor`**: the side, +1 or -1.
  **`time_of_day`**: sin and cos of the time of day, so 23:59 is next to 00:01.
- **`venue`, `sym`**: *describe*. They are carried to the output and never
  measured. Venue **one-hot** would add a dimension per venue that jumps between
  0 and 1, and Euclidean k-means would then cluster by venue first and behaviour
  second, the opposite of the point; where a venue's flow behaves differently
  the curve shows it, and a venue segment is `venue` as an *entity*.
- **`burstiness`**: (s - m)/(s + m) of the gaps between an entity's trades: -1
  for a metronome, 0 for Poisson, toward 1 for bursts. It needs an entity of
  many trades (refused on one trade), and an entity with too few trades for gaps
  takes the population's value.

## The market at the trade

`public_trade_curve` describes the trade. `public_trade_market_state` is the
second shipped segmentation: the same entity, input, window, model and label,
and six more features that describe the market the trade was made into. It is
**opt-in** - it is not in `public_trade_curve`'s weights, whose `config_id` is
unchanged - and is run by pointing a source (and the live job) at it with their
`segmentation`.

Each feature is a registered function calling the library's primitive:

  | Feature                               | What it is                                                                                                                                 | Primitive                          |
  | ---                                   | ---                                                                                                                                        | ---                                |
  | `book_imbalance`                      | (bid size - ask size) / (bid size + ask size) over `levels` (5)                                                                            | `.qf.mkt.order_book_imbalance`     |
  | `spread_bps`                          | the quoted spread in bps of the mid                                                                                                        | `.qf.mkt.spread_bps`               |
  | `microprice_gap`                      | 1e4 x (price - microprice) / microprice                                                                                                    | `.qf.mkt.microprice`               |
  | `realised_vol_30s`, `realised_vol_5m` | root sum of squared log returns of the mid on a `step` (1s) grid over the `window` before the trade, in bps                                | `.qf.mkt.vol_rv` (`vol_measure`)   |
  | `ofi_10s`                             | the sum of the touch's order flow imbalance over the books of the `window` (10s) before the trade, the book in force at its start the base | `.qf.mkt.ofi`                      |

Every feature reads the books strictly before the trade, never one stamped at
its instant. A side thinner than `levels` is summed over the levels it has;
`levels` cannot exceed the 5 the tape keeps. A window whose starting book is
older than `max_age` has no `realised_vol_*` or `ofi_10s` (null, not 0).

Every default (`levels`, `window`, `step`, `max_age`) is a parameter, so a
segmentation overrides it - and a changed one is a new `config_id`.

- **One shared input.** A run that needs market features gathers a **tape**
  once: the books of each trade's (instrument; venue) over the longest `reach`
  its features ask for (`.qetl.segment.market.reach`), by
  `.qetl.mapped.window_books` where the market is mapped. No partition is
  copied; the memory is the rows the windows hold (`cap` refuses a read past
  that). Which trade column plays the instrument, the venue and the time is
  declared once, in `.qetl.segment.market.roles`.
- **A book that is too old is no state.** A book older than the feature's
  `max_age` (10s) at the trade gives a null, never the older state; so do a
  trade with no book and a book with no size. The framework sets a trade with a
  null measured coordinate aside as *incomplete*, and says how many.
- **Only the past.** A window ends at the trade: no later book is read. A market
  feature belongs to an entity of one trade; on an entity of many it is refused
  by name.
- **In the batch**, `hdb_flow_segment` declares a supporting input `market_book`
  that is empty unless the segmentation needs it, so `public_trade_curve` costs
  no read of the market. `prepare_with`, `fit_size_with` and `run_with` take the
  tape; `prepare`, `fit_size` and `run` refuse a segmentation that needs one,
  naming the function that takes it.
- **Live**, `flow_segment_live` takes the market-state segmentation by a change
  of its `segmentation` **and** of its declared `subscribe_to` to
  `crypto_trade_markout` and `market_data`: the subscription is read from the
  declaration's text, so it cannot follow the segmentation at run time, and
  `require_books` (run at start) refuses the one without the other. The job
  keeps a bounded buffer of books per (instrument; venue), which must outlast
  the markouts' furthest horizon plus the features' reach (15 minutes against 10
  seconds and 5 minutes), or those trades are not assigned. A trade whose
  market-state coordinate is null is **not assigned**, since the batch sets it
  aside too; it waits for books or for expiry.

## The statistics, as implemented

- **Standardising** ([`.qf.math.zscore_fit`](../../src/foundation/clusters.q)):
  each feature's mean, and a scale per *pool*: the curve's horizons are one pool
  and share one scale (the root of their mean variance), so the shape across
  horizons survives; every other feature is its own pool. A feature with no
  spread has the scale 1. A declared weight (the shipped one counts the curve 3,
  the others 0.5) multiplies the standardised column: flow is segmented above
  all by its curve, and with the other features at full weight the invented
  spike and noise flows merge into one segment.
- **Minimum sample, shrinkage and weighting**, for an entity of many trades:
  trades inside the window are weighted by the window (1 inside a trailing span,
  `0.5^(age/halflife)` for decay) and by notional (or equally,
  `weighting equal`); an entity's feature is the weighted mean, **shrunk toward
  the population's** by `n/(n+k)` for `n` trades and a prior of `k` (`shrink`,
  in trades); an entity with fewer than `min_sample` trades in the window is set
  aside and counted, never assigned. Under a decay, `n` is the weights'
  effective sample size, so an old trade weighted to almost nothing does not
  count as one. A one-trade entity is its trade's value exactly - none of these
  apply, and `min_sample`, `shrink` and `weighting` are refused if declared on
  it.
- **k, by silhouette**: `kmeans` takes a k or a list of candidates, fits each
  with the toolkit's k-means, scores each by its silhouette (over every n-th
  entity once there are more than `max_silhouette`, since it is quadratic) and
  keeps the best, recording the candidates and scores in the model. A point
  alone in its cluster scores 0, as the silhouette is defined. A candidate k the
  data cannot make is skipped, and the fit is refused by name when none can be
  made. The fit is seeded, and segment numbers are ordered by their centroid's
  distance from the origin, so they are comparable between refits. Notional
  weights drive the entity aggregation and the reported shares; the k-means
  itself is unweighted.
- **Confidence**: every row has `distance` (to its centroid in the model's
  standardised space), `margin` (how much nearer that is than the second nearest
  centroid) and `confidence = 1 - nearest/second`: 1 on a centroid, 0
  equidistant from two. For `tiers`, the margin is the distance to the nearest
  threshold in the feature's own units and confidence is
  `margin/(margin + softness)`.
- **Labels**: `curve_shape` names each centroid's curve in its own units
  ([`.qf.exec.curve_label`](../../src/execution/markout_curve.q)): *noise* if
  nothing moves more than `noise_below` (a flat curve is always noise);
  *fast_reverting* if less than `revert_max` of the peak is left at the last
  horizon; *informed* (or *uninformed*, by the sign) if at least `retain_min`
  is; *mixed* otherwise. The peak is taken over the horizons at or after the
  trade, so a pre-trade horizon never sets it, and the horizons must ascend.

## Fit on the past, apply forward

A window is never segmented by a model that saw it, two ways:

1. a fit window with a trade at or after the window's start is **refused**
   (`segment: look-ahead ...`);
2. a fit trade counts only if its **whole curve was known** by the window's
   start
   - its time plus its furthest horizon is strictly before it - because a trade
     just before the boundary has markouts that read prices from inside the
     window.

The fit window's other end is held too: a fit trade before the `fit_span` before
the window is **refused** (`segment: the fit window starts at ...`), so the
`fit_from` a model records is the window it was fitted on.

Every row carries `bar_start` (the window's start) and `fit_to` (the end of the
window its model was fitted on), never after it. The model is the same whatever
the assigned window holds, which a test proves by assigning different days and
absurd moves.

## Where the math lives

- **`.qf.math`**
  ([`src/foundation/clusters.q`](../../src/foundation/clusters.q)): standardise
  and invert, shrink, robust standard deviation, nearest centroid with margin
  and confidence, burstiness. They touch no ETL concept, and a pricing or risk
  function can use them.
- **`.qf.exec`**
  ([`src/execution/markout_curve.q`](../../src/execution/markout_curve.q)): the
  shape of a markout curve and the name a shape earns. The rule's thresholds are
  the segmentation's to declare, never constants there.
- **`.qetl.segment`** (`src/etl/core/segment_*.q`, loaded by
  [`segment.q`](../../src/etl/core/segment.q)): the registries, the validation,
  the trade table built from long markouts, fit and assign. It touches ETL
  concepts, so it is in the core.

## The toolkit

k-means and the silhouette are **lib/ml's** (`.ml.clust.kmeans`,
`.ml.clust.silhouette`), not written here. `src/etl/core/segment_ml.q` loads
them on first use, so a process that never fits a k-means never pays, and
refuses by name where the toolkit is absent:
`segment: model kmeans needs lib/ml, the vendored KX ML toolkit, and <files> are not there`.
It loads only `ml.q` and four clust files, since the rest of the toolkit needs a
Python bridge. A release carries exactly those five files, with `LICENSE-ml` and
`NOTICE.md`; the list is `.qetl.segment.ml.shipped`, registered with
`.qetl.load.vendored`. Verified on KDB-X. `tiers` needs none of it.

## The job

`hdb_flow_segment_backfill` (process `hdb_flow_segment_backfill1`, on demand, in
no profile) reads, for each daily window, the window's markouts and the
`fit_span` (7 days) before it from the HDB's `crypto_trade_markout`, fits the
segmentation's model on the past and writes one row per trade to
**`flow_segment`** ([`plant_tables.q`](../../src/etl/plant_tables.q)). It runs
on its fixture with no stack:

```
q scripts/examples/hdb_flow_segment_example.q
```

**On the crypto runtime**, over the HDB that stack records itself, with no
historical source: the runtime has the bounded workers that work on what it
holds, derived from a worker's `twin_of` or `reads` (this one reads
`crypto_trade_markout`). They are on demand, never `start_with_all`, and hold no
plant connection, so they cost none of the licence's slots.

```
uqs --runtime crypto job backfill hdb_flow_segment_backfill --from 2026-09-10 --to 2026-09-17 --source-version v1
```

`--source-version` is required: the worker declares no default.

The markouts must already be in that HDB: `crypto_trade_markout1` writes them
live, and `hdb_crypto_trade_markout_backfill` (also in the runtime) recomputes
them from the recorded `crypto_public_trades` and `market_data` when the markout
spec changes. Point the worker at the runtime's HDB as for any `hdb_*` worker
(`UQF_SOURCE_CRED_HDB_FLOW_SEGMENT=localhost:<hdb1's port>`).

A window is **held, not published thin**: `ready` refuses a window with fewer
than `min_fit` entities to fit on, and `complete_through` clips the plan to what
the markouts' table has all of. The configuration is pinned before the first
window and the models a batch names are recorded before its rows are written. A
dataset holds one segmentation at a time (`on_conflict replace` clears the
window by `source_time`); a second segmentation is a second table.

`flow_segment` rows: the entity key (`venue`, `sym`, `fill_id` - a venue's trade
id is not unique across its syms), `segment`, `label`, `distance`, `margin`,
`confidence`, `n_trades`, `notional`, the entity's `size_log` and `aggressor`,
its curve's `curve_end`, `curve_peak` and `curve_retain`, `bar_start`, `fit_to`,
and the ids of the model (`model_id`) and configuration (`config_id`). `time` is
the earliest its markouts could all be known: the trade plus its furthest
horizon.

## The fitted model is a record

A fitted model is a plain dictionary - the standardisation, the weights, the
centroids in both spaces, the labels, the segment sizes and shares, the window
it was fitted on and `vol_anchor` - kept in a canonical form (every derived
figure at 12 significant digits), so a deterministic model is the same model,
with the same id, under two interpreters. Recording it writes a write-once,
digest-checked snapshot of kind `flow_model`, under its content-addressed id
(`flow_model_<16 hex digits>`, the row's `model_id`). `.qetl.segment.load_model`
reads it back, `.qetl.segment.assign` assigns from it exactly as from the fitted
one, and `.qetl.segment.model_rows` is the same thing as a long table: the small
versioned table of centroids and standardisation the live job assigns from.

## Live: a segment as the markouts arrive

`flow_segment_live` (process `flow_segment_live1`, on demand, in no profile -
the `crypto` runtime has it) is the live half of the batch job above: it
subscribes to `crypto_trade_markout` as it is published and gives each public
trade a segment from the newest stored model - the one fitted on the latest
window, the greatest `fit_to` (ties: the one stored last) - then publishes it to
**`flow_segment_live`** ([`plant_tables.q`](../../src/etl/plant_tables.q)). Its
code is
[`src/etl/streaming/flow_segment_live.q`](../../src/etl/streaming/flow_segment_live.q)
and the arithmetic, which has no state and is what the tests work by hand,
[`src/etl/core/segment_live.q`](../../src/etl/core/segment_live.q).

```
uqs --runtime crypto start crypto_trade_markout1 flow_segment_live1
```

It needs a model somebody has stored (a batch window assigned by
`hdb_flow_segment_backfill`, or `.qetl.segment.pin_models` on a fit): until one
exists the markouts wait, held to the same bounds as any other, and a warning
says so.

**A partial curve.** A trade holds the horizons that have come in. Each time a
batch touches it, its coordinates are computed by the segmentation's own feature
functions, the model's standardisation and weights are applied, and it is
assigned the nearest centroid **over the coordinates it has**: one that has not
arrived is left out of the distance, on the point and the centroids alike. So a
shorter prefix is a distance over fewer coordinates: `distance` and `margin` are
not comparable across prefixes, `confidence` nearly is, and each row says how
many of the model's horizons it used (`horizons`) and whether that is all of
them (`complete`). A trade with **no priced horizon is not assigned**. With
every horizon in, the answer is the batch job's.

**What is published.** One row per change, not one per batch: when the trade's
segment is first known; when a later horizon or a newer model gives it another
segment; and once more when its curve is complete. For `crypto_trade_markout`,
whose horizons arrive together, that is the first row too. A row is
`flow_segment`'s columns plus `horizons` and `complete`, with `time` the plant's
and `bar_start` the day of the trade. The latest row per `(venue, sym, fill_id)`
is the trade's segment now, and a complete row **is** the row `flow_segment`
holds for the same trade, model and configuration
(`tests/q/test_flow_segment_live.q` holds the two together).

**The model refreshes without a restart.** The job reads the snapshot store for
the newest `flow_model` of the segmentation's configuration at start, on its
timer and when a batch arrives, at most every `refresh_every` (one minute).
Newest is by the window fitted on (`fit_to`), not by when it was stored, so a
backfill of a past window does not swap the live model for an older fit. On a
newer model every trade in flight is assigned again and only a changed segment
is published. A model fitted under another configuration is never used.

**The volatility** the curve is divided by is the one thing a window gives the
batch job that a live job lacks. Live, it is that of the trades being assigned
plus a bounded sample of recent ones (`vol_keep`): where that sample is the
batch's trades the rows are the batch's, otherwise they differ by the difference
between the two estimates.

**Bounded.** A trade is evicted when its last horizon is in, when nothing has
arrived for it in `expire_after` (30 minutes), and the oldest go when more than
`max_open` are in flight. Nothing the job holds grows with the trades it has
seen. The state is not carried over a restart (`ephemeral`): a trade whose
horizons straddle one is assigned from the horizons that arrive after, and its
earlier rows stay.

Only an entity of one trade and a model with centroids (k-means) are assigned
live: a venue's behaviour is a statistic over a window and a tier cuts a column
that may not have arrived, so `.qetl.segment.live_check` refuses both by name,
when the job starts. It refuses a segmentation without `markout_curve` too: a
live row is complete only once the curve is. Entities of many trades with the
window's decay applied incrementally are not built.

## Keeping the model current

The live job assigns by a model that is **frozen between refits**. Two things
keep that honest: a refit on a schedule, and a measure of how far live
assignment has moved from the model while it waits.

**The scheduled refit is the batch job, once a day.**
`hdb_flow_segment_backfill` fits each window's model on the `fit_span` (7 days)
before it and stores it as a `flow_model` snapshot, and `flow_segment_live`
picks the newest up within `refresh_every`, so a daily backfill of the last
complete days is the refit. A window's model can be stored only once that window
is complete, so live assigns by a model fitted on the week before the previous
day: one to two days behind the flow. `uqs cron` keeps its entries per machine,
in `cron/cron.toml`, never in the repository; the repository holds the one entry
flow segmentation asks for
([`schedule.py`](../../python/uqs/src/uqs/cli/segment/schedule.py), whose tests
hold that `uqs cron` admits it and that this line is it):

```
uqs cron add flow-segment-refit --cron '30 1 * * *' -- --runtime crypto job backfill hdb_flow_segment_backfill --last 2d --source-version v1
uqs cron install
```

It asks for two days, not one: coverage skips a window already done at that
version, so overlapping runs cost nothing and a missed run is made up by the
next. A window whose fit span holds fewer than `min_fit` trades is **skipped,
and says so**: the log carries `window not ready - nothing published or claimed`
with how many trades there were and how many are needed, and the live job keeps
assigning by the model it has. `uqs cron status` shows the entry's last outcome.

**Drift is measured by the live job.** Each complete row it publishes is counted
towards the interval of the plant's clock it was published in (`drift_every`,
five minutes). When an interval has closed it publishes one row per model that
assigned in it to **`flow_segment_drift`**
([`plant_tables.q`](../../src/etl/plant_tables.q)):

  | Column                                  | What it is                                                                                                  |
  | ---                                     | ---                                                                                                         |
  | `interval_start`, `interval_end`        | the interval of the clock                                                                                   |
  | `model_id`, `config_id`                 | the model that assigned, and its configuration                                                              |
  | `trades`                                | complete rows counted                                                                                       |
  | `share_tv`                              | total variation distance between the segments' shares of notional and the model's fit-time shares           |
  | `distance_p50`, `distance_p90`          | the distance to the assigned centroid, median and 90th percentile (nearest rank), beside the fit's own      |
  | `fit_distance_p50`, `fit_distance_p90`  | the same over the fit's entities                                                                            |
  | `confidence`, `fit_confidence`          | mean confidence, live and at fit time                                                                       |
  | `drifted`                               | any measure past its declared threshold                                                                     |

Only **complete** rows count, since a prefix's distance is not comparable. The
job declares the thresholds (`drift_thresholds`): `share_tv` 0.2,
`distance_ratio` 1.5 (live p90 over the fit's p90), `confidence_drop` 0.1, and
`min_trades` 30; an interval with fewer complete rows is not judged and has no
row. `drifted` is a **signal to refit early**, never an action - the job logs a
warning and goes on. A model stored before the fit values were kept has none:
they are null in the row and only the shares can flag it. The arithmetic is
[`segment_drift.q`](../../src/etl/core/segment_drift.q).

Online centroid updates (mini-batch k-means) are not built: live would stop
equalling batch.

## Statistics: a job, live and re-derived

A segmentation's statistics are a job's summary, as every other summary in this
framework is. `flow_segment_stats1` (`src/etl/streaming/flow_segment_stats.q`, a
bars job) cuts `flow_segment_live`'s complete rows into five-minute intervals of
the trade's `source_time` and publishes `flow_segment_stats`: per interval,
model and configuration, one row (a cell) per segment, venue and sym, with its
entities, trades and notional, its shares of the interval's notional and
entities, and the mean confidence and curve end, peak and retain (with
`retain_entities`, the entities that have a retain, which `uqs segment show`
weights it by). Only a complete row counts, so a trade is counted once however
many prefixes were published. An interval closes three minutes after it ends; a
later row is dropped and logged, as for any bars job.

`hdb_flow_segment_stats_backfill` is its bounded twin: it re-derives a past
window's cells from `flow_segment` in the HDB with the same computation,
`.qpipe.transform.segment_cells.cells`, replacing the live cells under the
cell's key. Both processes are on demand and in no profile:

```
uqs --runtime crypto start crypto_trade_markout1 flow_segment_live1 flow_segment_stats1
uqs --runtime crypto job backfill hdb_flow_segment_stats_backfill --from 2026-09-17 --to 2026-09-18 --source-version v1
```

## Reading it back

Four read-only `uqs` commands answer an analyst's questions about segmentation,
and `uqs-mcp` derives a tool from each (see
[connecting.md](connecting.md#mcp-server)), so an MCP client asks the same
questions while q computes every number. Each makes one call to
`.qetl.segment.tools` (`src/etl/core/segment_tools.q`) in a short-lived q that
loads the tree. Options are in `uqs segment <command> --help`.

  | Tool (command)                                                              | Answers                                                                                                                          |
  | ---                                                                         | ---                                                                                                                              |
  | `uqs_segment_list` (`uqs segment list`)                                     | each segmentation's definition, how many models are stored for it, and the newest ten model ids                                  |
  | `uqs_segment_show` (`uqs segment show SEGMENTATION`)                        | a window's entities, trades and notional, per segment and by venue and sym, and the models its rows name                         |
  | `uqs_segment_model_show` (`uqs segment model show SNAPSHOT_ID`)             | a model's fit window, segments with labels, sizes and shares, standardisation, and centroids in each column's own units          |
  | `uqs_segment_model_diff` (`uqs segment model diff SNAPSHOT_ID SNAPSHOT_ID`) | each segment of the first matched to the nearest centroid of the second, label changes and share shifts                          |

`show` computes no statistic of its own: it sums the cells of
`flow_segment_stats` whose interval starts in the window (entities, trades and
notional add; each mean is weighted by the cells' entities). It reads them
through this machine's gateway (`user`, `password_env`): the HDB's, and the
RDB's stamped on a day after the HDB's newest partition, so no cell is counted
twice. With no stack running it reads the HDB this runtime writes, or the one
`hdb` names. `tiers` lists the tiers read and `reason` says why each tier not
read was not. It counts the cells made under the segmentation's current
`config_id` and reports the entities of cells made under another as
`other_config`. Times in the `--json` document are ISO-8601, UTC. `model diff`
measures distances in the first model's standardised, weighted space, refuses
two models fitted on different columns, and for a rule-based model (no
centroids) compares only the label shares.

What each refuses, by name, exiting 2 where the command line is wrong as given
and 1 otherwise:

- a window that is missing an end, empty, reversed, or longer than 31 days
  (`.qetl.segment.tools.max_span`) - exit 2;
- a `limit` outside 1 to 100 venues and syms per breakdown - exit 2;
- an empty `hdb` - exit 2, rather than reading the working directory;
- a segmentation that is not registered, naming the ones that are;
- a model id that is not stored ("is no stored model"), fails its digest, or
  names a snapshot that is not a fitted model;
- a window for which no tier holds `flow_segment_stats` - start
  `flow_segment_stats1`, or backfill it.

None of them writes.

## Checking it

```
q tests/run_tests.q -files test_clusters.q,test_flow_segment.q,test_flow_segment_market.q,test_hdb_flow_segment_backfill.q,test_flow_segment_live.q,test_flow_segment_drift.q,test_flow_segment_tools.q,test_flow_segment_stats.q,test_hdb_flow_segment_stats_backfill.q,test_twins.q,test_mapped_books.q
uv run pytest tests/qrun/test_worked_examples.py -k "notebook or flow_segment"
uv run pytest python/uqs/tests/test_segment_tools.py python/uqs/tests/test_segment_schedule.py
```

## Removing flow segmentation

It is a leaf - nothing else in the tree calls `.qetl.segment` - and removing it
(the live job with the rest) is these steps, which
[`tests/qrun/test_segmentation_removal.py`](../../tests/qrun/test_segmentation_removal.py)
performs on a copy of the tree (`-m release`, about two minutes):

0. While the tree is whole, `uqs job remove hdb_flow_segment_stats_backfill`
   (with `--override even-if-edited --reason TEXT`): the statistics' twin, its
   source, test and example. It goes first because it is the twin of
   `flow_segment_stats` and reads the `flow_segment` that
   `hdb_flow_segment_backfill` defines.
1. Delete its own files: `src/etl/core/segment.q` and the `segment_*.q` files it
   loads (`segment_market.q` and `segment_tools.q` among them),
   `src/etl/core/segmentations/`, `tests/q/test_flow_segment.q`,
   `tests/q/test_flow_segment_market.q`, `tests/q/test_flow_segment_tools.q`,
   `tests/q/test_flow_segment_drift.q`, notebook 9 and this guide; and the
   `uqs segment` commands, which are the MCP tools:
   `python/uqs/src/uqs/cli/segment/`, `python/uqs/src/uqs/stack/segments.py`,
   `python/uqs/tests/test_segment_tools.py` and the scheduled refit's
   declaration, `python/uqs/src/uqs/cli/segment/schedule.py` with
   `python/uqs/tests/test_segment_schedule.py`. What is generic stays, with its
   own tests: `.qetl.mapped.window_books` (`mapped_depth.q`) and
   `.qf.mkt.vol_rv`.
2. Delete the hooks in shared files: the `\l src/etl/core/segment.q` line (and
   its comment) in `src/etl/init.q`, the eight entries of `flow_segment`,
   `flow_segment_live`, `flow_segment_drift` and `flow_segment_stats` in
   `scripts/gates/policy/symbol_ids.py`, this guide's and notebook 9's rows in
   `docs/guides/README.md` and `scripts/examples/notebooks/README.md`; and the
   `uqs segment` commands' import line in `python/uqs/src/uqs/cli/entry.py`,
   their four cases in `python/uqs/tests/test_json_stdout.py`, their
   positional's word (`SEGMENTATION`) in
   `python/uqs/tests/test_cli_conventions.py`, and the paragraph naming their
   tools in `docs/guides/connecting.md`. With the commands gone, `uqs-mcp` has
   no segmentation tool: its tools are derived from the commands.
3. `uqs job remove hdb_flow_segment_backfill`,
   `uqs job remove flow_segment_stats` - then delete its shared transform,
   `src/etl/transforms/segment_cells.q`, which `uqs job remove` does not take -
   and `uqs job remove flow_segment_live`, each with
   `--override even-if-edited --reason TEXT`: the worker, its source, test and
   example; the statistics job and its test; the live job and its test; the
   `flow_segment_live`, `flow_segment_drift`, `flow_segment_stats` and
   `flow_segment` tables with their `expected` entries and catalog lines, then
   the regeneration of the plant schema, the operational docs, the q facts,
   getdata's table list and the contract surface. The process's port row stays:
   `process_ports.csv` is append-only.
4. Rewrite the prose it lists as still naming the job (the stack and services
   pages); `tests/q/coverage_map.txt` catches up on the next coverage run.

What the drill then holds the tree to: no code under `src/`, `scripts/`,
`tests/`, `python/` or `sidecars/` names `.qetl.segment` or the invented flow
(`.qf.demo.flow_markouts` and its two constants); `src/init.q` and
`src/etl/init.q` load on KDB-X; every generator above is current
(`derive.py TARGET --check`) and the symbol-ids gate passes; a release carries
none of `lib/ml` (the payload's list is `.qetl.load.vendored`, which only
`segment_ml.q` adds to); and the q suites that load the whole tree pass. It
fails when another file has come to depend on segmentation - by name, which the
scan finds, or by a name built at run time, which stops the load. The scan alone
also runs over the checkout on every change. The quant library's `.qf.math` and
`.qf.exec` helpers stay: they are library code.
