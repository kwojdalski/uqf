# Markout contract

**Status:** implemented (#1923). The core is
`src/etl/transforms/markout_core.q`; FX, crypto and equity are domain modules
over it (`fx_domain.q`, `crypto_markout.q`, `eq_domain.q`), and the datasets are
`fx_markout`, `crypto_markout`, `crypto_trade_markout` and `eq_markout`. This
page is the contract they share and the reasons for it. The column list is the
one in `plant_tables.q`; the functions are in the qDoc.

## Why one core

Markout scoring used to exist twice, each copy with its own horizon expansion,
reference lookup, units and clock: FX (pips, best bid/ask across sources, routed
by currency convention, source clock) and crypto (bps, best mid across venues,
plant receipt clock). Adding a measure, an asset class or a layout meant another
copy. One core replaces them, and an instrument it cannot price is excluded with
a named reason rather than scored wrongly.

## Layering

```
core            src/etl/transforms/   knows no source, no vendor, no implementation
  ^
domain modules  FX, crypto, equity    resolver, presentation measures, optional attribution
  ^
implementations jobs, workers, sources, datasets, site-owned sidecars
```

- **The core** is a pure transform over `executions` and `market_data`. It
  expands horizons, calls the resolver, computes the move and the money,
  converts to the reporting currency, assigns statuses, enforces the clock rule
  and validates the spec. No file in the core names a source, a vendor or an
  implementation; a test enforces this.
- **A domain module** supplies the resolver, its presentation measures (pips,
  bps, pip value), its own spec keys and, optionally, leg attribution.
- **An implementation** consumes a domain module: a streaming job, a bounded
  worker, a source, a dataset in `plant_tables.q`, or a site-owned sidecar. Each
  owns its conformance tests.

The core is cross-asset. `.qf.exec` stays FX-only: `.qf.exec.markout` is
`side*pip_factor*(ref-price)`, which is pips. The core uses the cross-asset book
primitives in `.qf.mkt` instead: `.qf.mkt.top_sides` (taken at write time into
`market_data`'s flat `bid` and `ask`, #2288), `.qf.mkt.best_across_venues` and
`.qf.mkt.reference_max_age`.

**When a change to `.qf.mkt.reference_max_age` takes effect.** The `.qf`
primitives and `exec_benchmark` read it when called, so a change reaches them at
once. A running job reads it at load: `posbook`, `last_value`, the
`markout_core` spec default, `crypto_markout`'s spec and `fx_markout`'s default
spec each copy it when their file loads, so a changed policy reaches them on
restart. Until then those jobs keep pricing under the old age while the
benchmarks price under the new one (#3516).

**The market input is the flat top of book** (#2288): `sym`, `source`,
`source_time`, `bid`, `ask`, `clock`, sorted by `sym`, `source`, `source_time`
with `p#` on `sym`. The core checks that order and reads the table as it is - it
never sorts or copies it - so a twin can hand it a book read from a
memory-mapped partition. A (`sym`, `source`) is on one clock.

**The reference is a declared variant** (#2288): SELECT (venue set, staleness,
offset) over the flat keys by `aj`, TRANSFORM of one book, COMBINE across
venues. The spec's `reference` key names it (default `best_top`: every venue,
the latest book within `max_age`, level 0, the best bid and ask). `best_top` is
what `contract_version` 4 means, so it adds nothing to `config_id`; any other
variant is recorded in full in the configuration snapshot.

## Datasets

One dataset per asset class: the core columns plus that class's domain columns.

  | Asset class | Dataset                                                                            |
  | ---         | ---                                                                                |
  | FX          | `fx_markout` (long), with `fx_markout_wide` derived from it                        |
  | crypto      | `crypto_markout` (long), and `crypto_trade_markout` for the market's public trades |
  | equity      | `eq_markout` (long)                                                                |

The long rows are the stored form. A wide or nested-wide layout is derived from
them by key and never recalculated (#1932), as `fx_markout_wide` already is.

## Clocks

Every row of `executions` and `market_data` carries `clock`, which is `venue` or
`receipt` (#1925). The core never scores an execution against a reference on a
different clock, and **there is no override**: no spec key, job key or
environment variable lets a job mix clocks. A row whose clock is `unknown` is
never scored.

`source_time` means different clocks depending on the mapping:

  | Mapping                                              | `source_time` is                                        |
  | ---                                                  | ---                                                     |
  | `executions.from_trades`, `from_orders`              | receipt                                                 |
  | `executions.from_crypto_trades`                      | venue, or receipt where the recorder sent no venue time |
  | `market_data.from_quote`, `from_fx_orderbook`        | receipt                                                 |
  | `market_data.from_crypto_book`                       | venue                                                   |
  | `market_data` from `eq_orderbook` (databento bundle) | venue                                                   |
  | `fx_source_adapters` (deal tape and depth)           | venue                                                   |

Crypto fills therefore need the recorder to stamp the venue's trade time
(`crypto_trades.source_time`) before they can be scored against venue-clock
books; a fill without one lands on `receipt` and is scored only against
receipt-clock references.

## Money

The core stores the move in price units, `side * (ref - price)`, and the money
is `size` times that, in the instrument's quote currency (`size` is base units,
`price` quote units). Pips, bps and pip value are **domain presentation**,
derived from the move and stored as domain columns:

- FX pips are `pip_factor * move`.
- Crypto bps are `10000 * move % price`.

## The horizon grid

A job declares its horizons once, in its spec, and every consumer reads that one
validated list: the reference fetch (`markout_core.reach`, `lookback`), the
calculation, the configuration snapshot, the live holdback (`markout_core.wait`)
and any output naming. A grid is refused, by name, unless it is a non-empty list
of distinct, finite timespans in whole milliseconds.

`markout_core.horizon_labels[horizons]` names each horizon by its exact
milliseconds in input order: `-0D00:00:01` is `neg_1000`, `0D` is `0`, `+500ms`
is `500`. `horizon_columns[stem;horizons]` builds `stem_label` column names from
the same labels. The shipped layouts carry a `horizon` column, not a column per
horizon.

## Conversion to a reporting currency

The spec declares the reporting currency, the rate source (a `market_data`
source and pair, or an explicit fixed rate - a fixed rate such as USDT = 1 USD
is never assumed, it is declared) and the timing, `execution` or `horizon`. Each
row records the rate, its source, its time and the timing used. The rate is
looked up through the resolver contract, so the conversion pair joins the
readiness legs of the live job and the symbol filter of the backfill source.

- `execution` reads the rate at the execution's `source_time`, the same for
  every horizon.
- `horizon` reads it at `source_time + horizon`.

Either way there is one rate per `(execution, horizon)`, shared by every
component row of that pair, so conversion is linear and FX's reconciliation
identity `total = execution + sum(leg) + residual` holds in the reporting
currency as it does in pips.

**The FX translation effect.** Under `horizon` timing the reporting amount
includes the move of the conversion rate itself. The difference between the two
timings is `quote_amount * (rate_h - rate_0)`; it is not execution quality. A
consumer that wants execution quality alone uses `execution` timing.

Worked example: a USDJPY buy of 1,000,000 at 150.00, reference 150.05 ten
seconds later, reported in USD. The move is 0.05 JPY, the money 50,000 JPY, 5
pips (`pip_factor` 100). With `execution` timing the rate is 1/150.00 and the
amount 333.33 USD; with `horizon` timing 1/150.05 and 333.22 USD. The 0.11 USD
difference is the translation effect.

**A missing rate** gives a null `report_amount` and status `no_rate`; the move,
`quote_amount` and the domain's pips or bps are kept.

## Versioning

The contract has a version, and **a row does not carry it**: the configuration
snapshot the row's `config_id` names does (see [Configuration
snapshots](#configuration-snapshots), #1999). A consumer that reads version N
resolves every `config_id` to its snapshot and refuses any other
(`.qpipe.transform.config_markout.require_version`); a row naming a snapshot
nobody recorded is refused with the id, never read as version N. A change to
anything this page fixes - a core column, its type, its order, a formula or the
status vocabulary - bumps the version, and lands in one change together with:

- the schema in `plant_tables.q`;
- the history rewritten or refilled;
- each bounded twin's `revision` bumped, so coverage is replanned
  ([`pipeline-declarations.md`](../reference/pipeline-declarations.md#bounded-worker-----qetljobboundeddefine));
- every consumer updated, including the pinned sidecars.

There are **no backward-compatibility shims**: no alias columns, no dual
writing, no reader that branches on the version.

The contract version is not FX's `version` column, which holds the attribution
convention's version (`proposed_v1`) and stays an FX domain column.

## Core columns

Every markout dataset carries these columns with these types, in this relative
order. A long dataset also carries `kind` and `step`. Domain columns may sit
between core columns, so `fx_markout` gained the core columns without reordering
what it had. `tests/q/test_markout_schema.q` checks exactly this.

  | #   | Column           | Type        | Meaning                                                                                                                                                                                                               |
  | -:  | ---              | ---         | ---                                                                                                                                                                                                                   |
  |   1 | `time`           | `timestamp` | the plant's stamp; a backfill writes `source_time + max(0, furthest horizon)`                                                                                                                                         |
  |   2 | `source_time`    | `timestamp` | the execution's time, on its clock                                                                                                                                                                                    |
  |   3 | `clock`          | `symbol`    | `venue` or `receipt`; the execution's, and so every reference's                                                                                                                                                       |
  |   4 | `venue`          | `symbol`    | identity, with `fill_id`                                                                                                                                                                                              |
  |   5 | `fill_id`        | `string`    | identity; a string, not a symbol, as a unique id never repeats (#3010)                                                                                                                                                |
  |   6 | `sym`            | `symbol`    | the instrument, as `executions` spells it (`` `g# `` on the plant)                                                                                                                                                    |
  |   7 | `side`           | `long`      | `1` buy, `-1` sell                                                                                                                                                                                                    |
  |   8 | `size`           | `float`     | base units                                                                                                                                                                                                            |
  |   9 | `horizon`        | `timespan`  | signed; zero and negative allowed                                                                                                                                                                                     |
  |  10 | `price`          | `float`     | the fill price, in quote units                                                                                                                                                                                        |
  |  11 | `quote_ccy`      | `symbol`    | the currency `price` is in, from the resolver                                                                                                                                                                         |
  |  12 | `ref_t0`         | `float`     | the reference at the execution                                                                                                                                                                                        |
  |  13 | `ref_t1`         | `float`     | the reference at the horizon                                                                                                                                                                                          |
  |  14 | `move`           | `float`     | this row's signed move in price units; positive means the market moved in the fill's favour                                                                                                                           |
  |  15 | `quote_amount`   | `float`     | `size * move`, in `quote_ccy`                                                                                                                                                                                         |
  |  16 | `rate`           | `float`     | units of the snapshot's `report_ccy` per unit of `quote_ccy`                                                                                                                                                          |
  |  17 | `rate_source`    | `symbol`    | the `market_data` source the rate was read from, or `fixed`                                                                                                                                                           |
  |  18 | `rate_sym`       | `symbol`    | the `market_data` pair read; null for a fixed rate                                                                                                                                                                    |
  |  19 | `rate_time`      | `timestamp` | the `source_time` of the book the rate came from; null for a fixed rate                                                                                                                                               |
  |  20 | `report_amount`  | `float`     | `quote_amount * rate`; null when `status` is `no_rate` or the row is unpriced                                                                                                                                         |
  |  21 | `markout_mid`    | `float`     | the mid-to-mid move, `side * (ref_t1 - ref_t0)`, in price units: the markout without the spread paid to cross; null unless both references are priced                                                                 |
  |  22 | `markout_spread` | `float`     | the `total` move in units of the half-spread at the fill, `side * (ref_t1 - price) / half_spread`; null when the half-spread at the fill (half the reference's best ask less best bid at t0) is null, zero or crossed |
  |  23 | `markout_vol`    | `float`     | the `total` move over the volatility to the horizon, `(move / price) / (sigma * sqrt(seconds))`; null unless the spec sets `vol_lookback`                                                                             |
  |  24 | `measure_status` | `symbol`    | `ok`, or why a measure of columns 21 to 23 is null, the first that applies: the row's own `unavailable` or `clock_mismatch`, `no_spread`, `thin_vol`                                                                  |
  |  25 | `status`         | `symbol`    | see [Status vocabulary](#status-vocabulary)                                                                                                                                                                           |
  |  26 | `config_id`      | `symbol`    | the configuration snapshot the row was produced under (see [Configuration snapshots](#configuration-snapshots))                                                                                                       |

In a long dataset, columns 2 to 13, 16 to 19, 21 to 24 and 26 are per
`(execution, horizon)` and repeat on every component row; 14, 15, 20 and 25
belong to the row's own component. In a wide dataset there is one row per
`(execution, horizon)`, so `move`, the amounts and `status` are the `total`
component's, and every other component is a prefixed domain column
(`execution_pips`, `leg1_pips`).

### Long layout key

  | Column | Type     | Meaning                                                                                |
  | ---    | ---      | ---                                                                                    |
  | `kind` | `symbol` | the component: core `total` and `execution`; a domain adds more (FX `leg`, `residual`) |
  | `step` | `long`   | a leg's place in its route from 1; 0 for every other kind                              |

They sit after `horizon`. `(venue; sym; fill_id; horizon; kind; step)` is the
long key with no nulls, and the `target_key` of `hdb_fx_markouts_backfill`: a
venue may number its fills per symbol, so `sym` is part of the identity.

### Domain columns, for orientation

Not part of the contract.

- **FX:** `leg`, `invert`, `price_t0`, `price_t1`, `pips`, `pip_factor` and
  `version` (the convention version), and pip value per trade in quote currency.
  `price_t0`/`price_t1` duplicate `price`/`ref_t0`/`ref_t1` on `total` and
  `execution` rows; both are kept so FX's rows reproduce exactly.
- **Crypto:** `crossed_ref` (a boolean: the reference was crossed, best bid
  above best ask, at t0 or at the horizon; a caveat on a priced row, never a
  status - #3476), `markout_bps` and fee-adjusted measures computed from `fee`
  and `fee_ccy`, both already on `executions`. `crossed_ref` follows the core's
  columns and precedes the measures, on `crypto_markout` and
  `crypto_trade_markout`. FX and equity rows do not carry it: their reference is
  one declared chain. A crypto spec with `quote_group` takes best bid and best
  ask independently across routes, so the combined book can cross; a single book
  (or a cross's chain) is flagged the same way when it is crossed itself. The
  core computes it from the reference's sides at each instant (the domain
  declares `flag_crossed`); a null side is not crossed.
- **Equity:** the declared benchmark and session fields.

## Configuration snapshots

A row carries **one** reference, `config_id`, and the snapshot it names holds
the whole configuration once (#1999). Repeating three fields on every row
(`contract_version`, `rate_timing`, `report_ccy`) did not identify the rest: the
horizons, the reference-age limit, the declared rates, the rules that price an
instrument.

A snapshot records:

  | Field                                                       | Meaning                                                                                       |
  | ---                                                         | ---                                                                                           |
  | `contract_version`, `code_revision`                         | this page's version, and the revision of the core's calculation                               |
  | `domain`, `domain_revision`, `datasets`                     | the domain that priced the instrument, the revision of its rules, the datasets it produces    |
  | `horizons`, `max_age`, `report_ccy`, `rate_timing`, `rates` | the core's validated parameters, the rates as declared                                        |
  | `domain_spec`                                               | the domain's own spec keys (FX's convention and tolerance)                                    |
  | id, digest, creation time, actor, reason                    | the id is the kind and 16 digits of the digest; the digest is the md5 of the rendered content |

Source versions and input-snapshot identifiers belong to the materialisation
(the run and coverage ledgers). A snapshot establishes the conditions of a
calculation, not reproducibility; that also needs the code at `code_revision`
and the source data.

- **The id is the content's.** `config_id` is a pure function of the domain and
  the validated spec, so `calc` stamps it without reading a store, and two
  producers that ran the same configuration agree on it. The creation time,
  actor and reason are not in the digest.
- **Write-once, at the application level.** A new configuration is a new
  snapshot; recording the same one again returns it unchanged; an id reused with
  different content is refused; nothing updates or deletes a snapshot; the
  digest is recomputed on every load, and a store that fails it is refused by id.
  The store is a table in the status directory, beside the run ledger and under
  the same lock (`src/etl/core/config_snapshot.q`). It is not tamper-proof: an
  administrator can rewrite the file, and the next load says so.
- **Pinned before calculating.** A live job's `on_start` and a bounded worker's
  `pin` record the snapshot before the first calculation, and the publish path
  refuses a batch whose snapshot is not durable, so a result never becomes
  visible before the configuration that explains it.
- **Lineage survives a partial backfill.** The reference is on the row, so a
  window re-scored under another configuration replaces its own rows and leaves
  the others naming the snapshot that produced them.
- **Lookups never substitute.** A row whose snapshot is not recorded is an error
  that names the id. `.qpipe.transform.config_markout.enrich` joins the
  producing snapshot's fields next to the results; `uqs data snapshot list` and
  `show` read the store.
- **History.** A partition written before snapshots holds the three columns.
  `uqs data check --apply` records one *legacy* snapshot per distinct triple
  (`markout_legacy_...`, everything else unknown), writes `config_id`, and drops
  the three columns, in that order.

`markout_core.calc` itself depends on none of this storage: it stamps an id and
reads nothing.

## Resolver contract

The resolver is the one place a domain tells the core how an instrument is
priced. The core never parses a symbol.

**Inputs.** The spec, and the distinct instruments (`sym`) of the executions
being scored; for conversion also the instrument's quote currency and the spec's
reporting currency.

**Outputs, per instrument:**

  | Output      | Type         | Meaning                                                                                                  |
  | ---         | ---          | ---                                                                                                      |
  | `ok`        | boolean      | whether the domain can price it. False means the execution is excluded with reason `no_route`            |
  | `quote_ccy` | symbol       | the currency `price` is quoted in                                                                        |
  | `legs`      | symbol list  | the `market_data` syms the reference is chained from, in chain order. A single-leg instrument is one leg |
  | `invert`    | boolean list | aligned with `legs`: whether each leg's book is inverted before chaining                                 |

**Optional: per venue, and routes (#3052).** A domain whose route depends on
where an instrument was dealt supplies `resolve_at` beside `resolve`: the same
table with a `venue` column, one row per distinct (`sym`, `venue`). The resolver
stays a function of the instrument, the venue and the spec, never of which books
exist. A resolution may also carry `routes`, `route_invert` and `route_unit`
(all three or none): several routes, each a leg chain, with the quote currency
each is priced in. The core prices every route, converts a route in another
quote currency to the instrument's own through the report currency, and takes
the best bid and best ask across the routes that have one. `legs` is then the
union of every route's syms. So that a route going quiet, or a missing rate,
never reads as a market move (#3144):

- a route that quotes but cannot be converted - no rate for its unit, or for the
  instrument's quote currency - leaves the reference at that instant null
  (`unavailable`, or `clock_mismatch` when the rate exists only on another
  clock); it is never dropped so the other routes re-price the instrument;
- the horizon is priced over the routes that priced the execution, and only
  those: one of them with no book or no rate at the horizon leaves the horizon
  null, and a route that starts quoting after the execution does not join it.
  Where no route priced the execution, the horizon is priced over the routes
  that have a book then.

Best bid and best ask are taken independently, so the synthetic book can be
crossed; its mid is used as it is, and the crypto contract's `crossed_ref`
column says so (below). The crypto domain uses both (`cross_quote`,
`cross_listed`, `quote_group`; see [markouts](../services/markouts.md)).

**For conversion** the resolver gives the rate's leg, a `market_data` sym, and
whether it is inverted to give `report_ccy` per `quote_ccy`. When `quote_ccy`
equals `report_ccy` there is nothing to read.

**The quote currency comes from:** FX, the quote leg of the pair
(`.qf.px.ccy_pair_legs`); crypto, parsed from the symbol (`BTC-USDT` gives
`USDT`); equity, declared per instrument, since a ticker does not spell its
currency. A resolver that cannot supply one reports the instrument as not `ok`.

**Purity.** The output depends on the instrument and the spec only, never on
which books exist, which is what lets readiness and scoring agree.

**The reference.** The core builds it with no FX knowledge: each leg's level-0
book per source at or before the instant (at t0, strictly before the fill: the
instant is `source_time` less one nanosecond, so a book stamped at the fill's
own nanosecond, which the fill may have caused, never sets `ref_t0`, #3477; the
horizons are read at `source_time + horizon` as before, so a zero horizon still
sees the book at the fill's instant); the best bid and ask across sources no
older than `max_age`; each leg oriented by `invert`, then chained; the mid of
the chain. A single leg with no inversion is the plain best mid across sources.
A leg whose bid, ask or mid is present but not positive and finite - a vendor's
empty side written as `0`, a `-1` sentinel - is a leg with no book, and so is a
conversion book with such a side: it sets no reference and no rate (#3143).

A reference variant's price is its combine's declared `mid` (#3004). Where that
is the midpoint of bid and ask (`best`), the chain is the midpoint of the
chain's synthetic book, half the sum of the products of the legs' bids and asks.
Where the combine declares another mid (`median`, `wmean`), the leg is chained
at that mid on both sides, an inverted leg at `1%mid`: a one-leg reference is
exactly the declared mid, and so is the leg row's `price_t0`/`price_t1`. A
variant's `stale` may not exceed the spec's `max_age` (#3005): the job reads no
book older than `max_age`, so a longer one is refused when the spec is
validated.

**Legs for readiness.** For each execution these are its resolver `legs`, plus
the conversion leg when the rate comes from `market_data`. The same list serves
the live horizon job's `legs` callback, its `keep` filter on `market_data`, and
the bounded source's symbol filter and readiness hook (see [Reading
references](#reading-references) and [Readiness](#readiness)).

**Optional domain components:**

- **attribution:** extra component rows, FX's `leg` and `residual`;
- **availability:** marks an `(execution, horizon)` unpriced for a domain
  reason, such as an equity fill outside every session or across a halt
  (`unavailable`);
- **cap:** the latest instant a horizon is read at, per row (0Wp for none): an
  equity horizon past the session close is scored on the book as of the close.

## Status vocabulary

### Row statuses

  | Status           | Meaning                                                                                                                                              |
  | ---              | ---                                                                                                                                                  |
  | `ok`             | priced and converted                                                                                                                                 |
  | `unavailable`    | a leg has no book within `max_age` at the instant the row needs, or the domain marked it unpriced. `move` and the amounts are null                   |
  | `clock_mismatch` | a leg's only book within `max_age` is on another clock than the execution's. Unpriced, like `unavailable`, but naming the cause                      |
  | `no_size`        | priced, but the execution's `size` is null. `move`, `ref_t0`, `ref_t1` and the domain measures are kept; `quote_amount` and `report_amount` are null |
  | `no_rate`        | priced, but no conversion rate. `move`, `quote_amount` and the domain measures are kept; `report_amount` is null                                     |
  | `reconciled`     | FX `residual` rows only: the residual is within `tolerance`                                                                                          |
  | `unreconciled`   | FX `residual` rows only: the residual is outside `tolerance`                                                                                         |

The instant a row needs is its component's: the `execution` row reads the
reference at the execution, and the `total` row, `side * (ref_t1 - price)`,
reads it at the horizon only, so a fill before the first book is a priced
markout with an `unavailable` execution row (#3143). A domain's attributed rows
take the `total` row's cause.

When more than one applies, the first in the order `unavailable`,
`clock_mismatch`, `no_size`, `no_rate`, `ok` wins. A residual row takes
`reconciled` or `unreconciled` when it is priced, and `unavailable` when it is
not.

A bounded markout worker records `status_counts` among its run facts for every
window: the rows under each status, from
`.qpipe.transform.config_markout.status_counts`. Its `unpriced` and
`clock_mismatch` facts (and the public-trade twin's `unknown_side`) count
EXECUTIONS, each once however many of its horizons are in that status, from
`.qpipe.transform.config_markout.executions_with`, so they read in the unit of
the `executions` fact (#3147). The vocabulary above is unchanged; the count only
makes a window that priced nothing read as all `unavailable` rather than as a
row count alone.

### Wide statuses

FX's wide row (`fx_markout_outputs.wide`) adds `partial`: the markout is priced
but a component is not. Its statuses are `ok`, `partial`, `unavailable` and
`unreconciled`, plus `clock_mismatch`, `no_size` and `no_rate` under the same
precedence. The generic wide layout (`markout_layouts.wide`, used by crypto and
equity) carries the `total` row's status as it is, with each component's own
status in its prefixed column (`execution_status`); it does not compute
`partial` (#3143).

### Exclusion reasons

Not row statuses: an excluded execution produces no rows. A live job logs the
exclusions. A bounded run records, for every window, the framework fact
`fetched`: the rows of its source's primary input it read, which for an HDB
markout twin is the executions (or, for the trade twin, the public trades). Its
`executions` fact is those it scored, so `fetched - executions` is how many it
excluded. The reasons are not counted per window: the worker's facts are
computed from the rows it produced, and an exclusion produces none (#3147).

  | Reason        | Meaning                                                       |
  | ------------- | ----------------------------------------                      |
  | `no_route`    | the resolver cannot price the instrument                      |
  | `no_identity` | `venue` is null, or `fill_id` is not a non-empty string       |
  | `no_time`     | `source_time` is null                                         |
  | `bad_side`    | `side` is not `1` or `-1`                                     |
  | `bad_price`   | `price` is not positive and finite                            |
  | `bad_size`    | `size` is zero, negative or infinite: `side` carries the sign |
  | `no_clock`    | `clock` is null or `unknown`                                  |

A null `size` is not an exclusion: it is scored, and the row is `no_size`, with
its `move` priced and its `quote_amount` and `report_amount` null (see [Open
decisions](#open-decisions)).

Identity is (`venue`, `fill_id`), and the **last delivery decides**: the core
keeps the last delivery of each identity first and only then excludes, so a
venue's correction the core refuses excludes the identity rather than letting
the delivery it replaced be scored, and the identity is counted once, for that
last delivery's reason (#3143).

## Spec keys

The core validates its own keys and a domain validates its own before the core
runs. A failed check throws with the first problem named. A key that neither
declares is refused (`markout_core.refuse_undeclared`), so a misspelled
`rate_timing` fails at load instead of being ignored.

  | Key            | Owner  | Type and rule                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | Default                                                                      |
  | ---            | ---    | ---                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | ---                                                                          |
  | `horizons`     | core   | a non-empty list of timespans, none null, all distinct; signed                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | none: a job declares it                                                      |
  | `max_age`      | core   | a positive timespan; `0Wn` means however old                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | `.qf.mkt.reference_max_age`, 5s                                              |
  | `report_ccy`   | core   | a non-null symbol                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | none                                                                         |
  | `rates`        | core   | a dictionary from quote currency to rate source. A rate source is either `` `source`sym `` (two non-null symbols) or `` `fixed `` (a positive, finite float). `report_ccy` itself takes no entry (its rate is 1; an entry is refused). Each `sym` must be accepted by the resolver's conversion                                                                                                                                                                                                                                               | empty                                                                        |
  | `rate_timing`  | core   | `` `execution `` or `` `horizon ``                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | none                                                                         |
  | `vol_lookback` | core   | optional: a timespan of at least two seconds, a whole number of seconds. Sets `markout_vol`: the mid is priced on a one-second grid over it, ending one nanosecond before the fill, and sigma is the sample standard deviation of the grid's log returns per square root of a second. Without it nothing extra is read, `markout_vol` is null and the key is not in the snapshot, so a spec that never sets it keeps its `config_id`; a thin lookback (fewer than half its returns priced, or a mid that never moved) is null with `thin_vol` | none                                                                         |
  | `convention`   | FX     | a `.qf.mkt` attribution convention with `version`, `currencies`, `direct` and `exceptions`                                                                                                                                                                                                                                                                                                                                                                                                                                                    | `.qf.mkt.attribution_convention`                                             |
  | `cross_quote`  | crypto | optional: a dictionary from venue to that venue's stable quote currency, which prices a BASE-QUOTE fill whose quote is not the stable as BASE-Q over QUOTE-Q (#3052). Needs `cross_listed`                                                                                                                                                                                                                                                                                                                                                    | not stated: single pair                                                      |
  | `cross_listed` | crypto | optional: a dictionary from venue to the `market_data` syms it lists, which says which way each leg is quoted and whether it exists; a missing leg is `no_route`. One entry per `cross_quote` venue                                                                                                                                                                                                                                                                                                                                           | not stated                                                                   |
  | `quote_group`  | crypto | optional: a list of at least two equivalent quote currencies, referenced as one instrument; each must be the report currency or have an entry in `rates`, never assumed to be worth 1                                                                                                                                                                                                                                                                                                                                                         | not stated: single pair                                                      |
  | `tolerance`    | FX     | a non-negative float, in pips                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | `1e-6`                                                                       |

A domain may declare some of its keys optional. The configuration snapshot
records only the optional keys a spec states, so a spec written before a key
existed keeps its `config_id`.

A quote currency with no entry in `rates` is not a spec error. It is `no_rate`
for that execution, so a new quote currency is visible in the data instead of
stopping the job. For a routed instrument whose reference needs that rate to
convert a route, the reference itself cannot be built while the route quotes, so
the row is `unavailable` (see [Resolver contract](#resolver-contract)).

## Reading references

These rules apply to every bounded source that reads `market_data` for a
markout, declared as the source's `reference_read`
(`.qpipe.source.hdb_fx_markouts.reference_read` is the example).

- **Date skew.** The HDB is partitioned by the plant's `time`, but the window is
  on `source_time`, so the source declares how many days apart the two can be
  (`date_skew`, default 1 either side). It must be a non-negative whole number
  of days, and at least what the live job's `lateness` allows for. A fill the
  plant received more than `date_skew` days after its `source_time` (a Friday
  fill redelivered on Monday) sits in a partition no window reads: it is neither
  scored nor counted. Widening `date_skew` would make every window pay for the
  rare row in partitions read (#3147), so it stays as declared and the late
  fills are reported on demand instead (#3471):
  `uqs job stranded [WORKER] --from D --to D` counts, per arrival partition and
  `source_time` day, the rows with `date > date_skew + date$source_time`
  (reading only `source_time`), and prints the refill for each run of days. The
  refill is `uqs job backfill --date-skew N`, a per-run widening of the source's
  `date_skew` (a value under the declaration is refused), under a source release
  of its own because the windows were covered at the declared one. Rows of
  venues a source leaves to another worker are counted too.
- **Symbol filter.** Only the readiness legs are read: the union of the resolver
  `legs` and the conversion legs of the window's executions.
- **Lookback.** The read reaches back from the window's start by `max_age` plus
  the most negative horizon, when `max_age` is finite - a book older than that
  can set no reference at any instant the window needs, so no separate "last
  book before the window" query is needed. When `max_age` is `0Wn` it reaches
  back by a cap the source declares (`lookback_cap`, 7 days), and within that
  cap the last book per `(sym, source)` before the window is the as-of anchor.
  It reaches forward to the window's end plus the furthest non-negative horizon.
- **Clock.** The source reads both clocks. The core decides what each execution
  may see, so a source never needs to know the clock rule.

## Readiness

A bounded markout window whose `market_data` has not landed must not be scored
`unavailable`, recorded as covered, and never replanned. The contract separates
two cases:

- **No reference data for the window is not claimable.** The window stops before
  publish, writes no rows and no coverage, and is replanned on the next run.
- **No book for one leg is a legitimate `unavailable` row.** The window has its
  reference data and the market did not quote that leg. The window is covered.

The readiness legs of the [resolver contract](#resolver-contract) feed the
`ready` stage of a bounded worker, which judges the whole window between fetch
and transform. It refuses a window that has executions but no `market_data` for
those legs over `[window start - lookback, window end + furthest horizon)`; a
window whose `market_data` holds a book of none of its executions' instrument
legs (only a conversion book, say); a window missing the declared book of a
conversion pair, on each clock its executions are on, since a rate is read on
the execution's own clock (#3143); and a window whose end plus the furthest
horizon lies beyond what `market_data` holds: the reference's `complete_through`
([`pipeline-declarations.md`](../reference/pipeline-declarations.md#source-----qetlsourcedefine))
or the HDB's latest `market_data` time. An HDB twin's `complete_through` also
stops at its primary input's newest row (the market's executions, or the public
trades), so a day whose books landed before its fills is not planned early
(#3147). The books' reach is the market's newest book, not each leg's, so the
gate also judges each leg: a leg with no book within `max_age` of the last
instant an execution needs it is unmet while that instant is within
`recent_grace` (4 hours) of now, and the next run plans the window again
(decision 10).

An HDB twin reads, for each probe, the latest top of book at or before the
instant; its probes are the execution's own instant (rates), one nanosecond
before it (t0's reference, `.qpipe.transform.markout_routes.probe_offsets`) and
each horizon, so it reads the book the live job's t0 reads. A spec whose
reference needs anything else - an `offset`, a `match`, a transform reading
columns beyond the flat top, a ladder combine, or a reference policy - is
refused by the twin's query (`.qetl.mapped.require_probed_reference`) rather
than scored `unavailable` over the live job's rows.

The live job needs no such hook. Its `ready_on` `both` waits for each leg to
cover the horizon, and an execution whose legs never do is expired, not
published
([`pipeline-declarations.md`](../reference/pipeline-declarations.md#horizon-job-----qetljobstreamat_horizons)).

## Decisions

1. **The configuration moves out of the rows (#1999).** `contract_version`,
   `rate_timing` and `report_ccy` are fields of the snapshot, with the horizons,
   `max_age`, the declared rates and the revisions the three never identified.
   The core is 26 columns and `config_id` is its last.

2. **The link is a compact column, not the run ledger.** The ledgers identify a
   window's producer, but a live row has no run, and a partial backfill replaces
   rows inside a window the ledger describes as one. Only a row-level reference
   stays true of each row.

3. **Core columns are a subsequence, not a prefix.** Domain columns may sit
   between them, so adding core columns to `fx_markout` does not reorder it in
   the HDB.

4. **`kind` and `step` are required in every long dataset but are not core
   columns**, because a wide row has neither.

5. **`rates` is keyed by quote currency**, because one crypto dataset can hold
   USDT, USDC and BTC-quoted pairs. `report_ccy` is required, with no default.

6. **`no_rate` nulls only `report_amount`**; `quote_amount` needs no rate.

7. **The contract version is `contract_version`, a `long` starting at 1, now 4
   (#3470, #3476, #3477, #3135, #3136, #3137)**, kept apart from FX's `version`.

8. **A crossed crypto reference is flagged, not refused (CORE-12, #3476).**
   `crossed_ref` is 1b when the combined best bid exceeds the best ask at t0 or
   at the horizon; the row stays priced and its status is unchanged.

9. **t0 reads strictly before the fill (CORE-17, #3477)**, for every domain, as
   of `source_time` less one nanosecond. Horizons are unchanged. A reference
   policy's rule is still selected at the fill's own instant; money rates
   (`rate_timing`) are read at the fill's instant as before. `max_age` is
   measured from the shifted instant, so the freshness window at t0 reaches one
   nanosecond further back than the fill's.

10. **A lagging leg is pending, not `unavailable` (HDB-2, #3570).** A lagging
    recorder and a pair that stopped quoting look the same in the books, and a
    per-market minimum would let one quiet pair hold back the market. So
    `markout_core.unmet` holds a leg with no current book only while its window
    is recent (`markout_routes.recent_grace`); past the grace it is a legitimate
    `unavailable` row. No status or formula changes, so `contract_version` stays
    3. Pinned by
    `test_a_lagging_leg_holds_a_recent_window_until_its_books_land`.

11. **Three measures join the core (#3135, #3136, #3137).** `markout_mid`,
    `markout_spread` and `markout_vol`, with `measure_status`, are per
    `(execution, horizon)` and read nothing the core did not: the mid at the
    fill is `ref_t0` (the book strictly before the fill, decision 9) and the
    half-spread is half of the sides that reference was made of, so FX, crypto
    and equity get them alike. Only `markout_vol` reads more, and only when the
    spec sets `vol_lookback`: a bounded twin's probes
    (`markout_routes.probe_offsets`) and a live job's lookback then reach that
    far back, on the same mapped read as the horizons. The status is its own
    column and not `status`: a locked book is ordinary, and a markout that is
    priced must not stop being `ok` because its spread is zero. A public trade
    with no aggressor has all three null. The columns moved `contract_version`
    from 3 to 4. An existing HDB partition gets them through
    `uqs data check --apply`; stored history is re-scored by a re-backfill.

The first two moved `contract_version` from 2 to 3, so every row's `config_id`
changed (FX and equity too); stored history is re-scored by a re-backfill, and
an existing HDB partition gets the `crossed_ref` column through
`uqs data check --apply`.

## Open decisions

Behaviors the 2026-12 bug hunt questioned stand as written when each changes the
status vocabulary or a formula, and so the contract version, with everything
[Versioning](#versioning) says lands with it. Each is pinned by a test, so
changing one is a decision made on purpose, not a drift (#3171). CORE-12 and
CORE-17 were decided in 2026-12 and are in the decisions above (8, 9).

- **A null size is `no_size` (CORE-16, open question 13, decided #3470).** The
  row keeps `move`, `ref_t0`, `ref_t1` and the domain measures; `quote_amount`
  and `report_amount` are null. Zero, negative and infinite sizes are still
  excluded as `bad_size`. This moved `contract_version` from 1 to 2, so every
  row's `config_id` changed; stored history is re-scored by a re-backfill.
  Pinned by `test_a_null_size_is_no_size_with_null_money`
  (`test_markout_core.q`).
