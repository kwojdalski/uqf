# Execution benchmarks

A trade is cheap or dear only against something: the mid when it printed, the
price when its order started, the interval's VWAP, the mid a minute later. Every
such benchmark sits behind **one contract**, a registry and one dispatcher, and
each trade is judged at the level its information supports. Two jobs publish the
result, with bounded twins that re-derive any day from the HDB and a daily job
that fits the one model benchmark. The worked version, with its claims checked,
is notebook 12
([`12_execution_benchmarks.qnb`](../../scripts/examples/notebooks/12_execution_benchmarks.qnb)).

## The contract: one function of trades, a market and parameters per benchmark

Every benchmark is a function of three arguments `[t;m;p]` in the `.qf.exec`
domain, named `bench_` and the benchmark's name (`.qf.exec.bench_mid_at_trade`).

  | Argument | Is                                                                                                                                                      |
  | ---      | ---                                                                                                                                                     |
  | `t`      | the trades being judged, a table in the standard column vocabulary: `time sym venue price size side` and, for what its level carries, more              |
  | `m`      | the market around them: `(::)` or a dictionary of tables, any of `book`, `trades`, `segments`, `parents`; each keyed by `sym`, `parents` by `parent_id` |
  | `p`      | a parameter dictionary, or `(::)`: the benchmark's declared defaults are laid under it; an unknown key is refused; a wrong type is refused              |
  | returns  | **one float per row of `t`**, in the unit the registry declares; **null** where the row's inputs are absent                                             |

`side` is 1 for a buy and -1 for a sell: the side that traded, the aggressor of
a public print. A row of `t` may carry `level`, `fill_id`, `order_id` and, for
what its information supports, `placed_time` and `liquidity` (a fill) and
`parent_id` (a child of a parent order). A table of `m` is held to the columns
the benchmark's registry row `needs`; an input it is **not given** is absent
data, not an error. A benchmark is a per-trade quantity: the same trade gets the
same value whatever else is in `t`, bar the one rule for a parent, below. A
`parent_id` is a symbol or a string; the horizon jobs pass strings, so a
backfill judging millions of parents never grows the symbol pool.

A `fixing` and a session start (`session_start` of `session_vwap`, `next_open`,
`sqrt_impact` and `pretrade_cost`) are times of day on the clock of a zone,
`fixing_tz` or `session_tz`: `UTC` (the default), `Europe/London` or
`America/New_York`. The London 4pm fix is `fixing` `0D16:00` with `fixing_tz`
`` `$"Europe/London" ``, which is 16:00 UTC in winter and 15:00 UTC in summer.
Each zone's daylight rule is written out in `benchmarks.q` (the EU rule from
1996, the US rule from 2007), and a trade dated before its zone's rule is
refused.

**Null is "no support", never an error.** No book at the trade's time, nothing
in its window, a book older than `max_age`, fewer peers than `min_peers`, a
level the row does not carry: null, never a guess. A structural mistake is never
a null: a table that lacks a needed column, a parameter of the wrong type or out
of range, an unknown benchmark or a side that is not 1 or -1 throws, naming it,
whatever the number of trades and whether or not the market holds anything.

**The check order**, the same in every benchmark and in the volatility measures
([the volatility guide](volatility.md)):

1. `t`, `m` and the parameter names and types are checked (`bench_params`); the
   columns of an `m` table are required once the parameters are known, and only
   of the tables the parameters leave read (`fixing` and `next_open` with
   `source` `mid` need the book's columns, with `trade` the tape's);
2. every parameter's value is checked (`.qf.util.param_positive`, `param_span`,
   `param_choice` and the benchmark's own rules);
3. only then the null: no input, nothing in the window, a level the row does not
   carry;
4. the value leaves through `bench_finish`, one float per row of `t`.

Every refusal of a parameter reads `bench_<name>: param <k> <what is wrong>`,
named after the benchmark the caller called. A whole-number parameter
(`min_peers`, `slices`) takes an integral float: `3f` is 3, `2.5` is refused.

**Ties have no order.** Two books of one sym stamped the same instant on
different venues have no order between them, so a value read at such an instant
can differ between a buffer and an HDB read. Fixtures must put venue clocks
apart.

**One sign.** A cost is positive when it went against the trader, whichever
side. A benchmark of kind `price` returns a price, and
`.qf.exec.bench_cost_vs[name;t;m;p]` turns it into a cost in bps of the
benchmark price - in that one function, never inside a price benchmark. A
benchmark of kind `cost` returns the cost itself, signed the same way (a spread
capture of 1 is a trade that paid the whole quoted spread; a reversion cost is
positive when the market afterwards stood below a buyer's price).

**Units, one convention.** `price` a price; `bps` basis points of the benchmark
price; `ratio` a ratio of two quantities; `sigma` a cost in units of the
instrument's volatility.

## Levels: judged at what the trade's information supports

  | Level    | The row is                                                          | It can be judged by                                  |
  | ---      | ---                                                                 | ---                                                  |
  | `market` | a public print: time, venue, sym, price, size, aggressor            | the benchmarks of the market around it               |
  | `fill`   | our fill, with the time its order was placed and its liquidity      | the market benchmarks, and the placement ones        |
  | `parent` | a fill whose parent order (decision, start, end, quantity) is known | all of them, the parent's included                   |

Each registry row declares the level it needs, each row of `t` has a level (its
`level` column, `market` when it has none), and a benchmark above a row's level
is null for it. A market benchmark is computable at every level, since a fill or
a parent order is also a trade in the market. `.qf.exec.bench_judged_at[name;t]`
says at which level each row was judged: the benchmark's own, where it applies,
null where it does not.

**The parent rule.** A parent-level benchmark is a quantity of the PARENT, and
every child row of `t` carries its parent's value. One that reads only the
parent and the market (the arrival mid, the interval VWAP, the end mid) does not
depend on `t` beyond the `parent_id` of the row. One that reads the parent's
fills (the shortfall and its parts, the impact, the trajectory gap, the missed
fill) takes them to be the rows of `t` that carry the `parent_id`, so `t` must
hold all the parent's fills for it to be the parent's value. A row with no
`parent_id`, or whose parent is not in `m.parents`, is null for every one of
them.

## The registry and the dispatcher

`.qf.exec.bench_measures` has one row per benchmark:
`name level needs defaults unit kind fn`. `.qf.exec.bench_measure[name;t;m;p]`
is the one dispatcher: it refuses an unknown benchmark, a table lacking a needed
column and bad parameters, by name. **Everything calls a benchmark through it or
the registry** - the jobs, the notebook, the tests - so a benchmark added to the
registry is available to the jobs' transform with no edit to the library.

## The benchmarks

The last column says whether a job publishes it: `prints` is
`exec_benchmark_trades1`, `fills` is `exec_benchmark_fills1`, and a dash is a
benchmark the jobs do not publish (below says why). It is held to
`.qpipe.transform.exec_benchmark.names` by a test, and the rows to the registry.

  | Benchmark          | Level  | Kind  | Unit  | Jobs         | What it is                                                                                                                                              |
  | ---                | ---    | ---   | ---   | ---          | ---                                                                                                                                                     |
  | `prev_trade`       | market | price | price | -            | the last print before the trade, no older than `max_age`                                                                                                |
  | `mid_at_trade`     | market | price | price | prints fills | the mid of the latest book at or before the trade                                                                                                       |
  | `session_vwap`     | market | price | price | -            | the VWAP of the trade's session (to date, or the whole session)                                                                                         |
  | `bucket_vwap`      | market | price | price | -            | the VWAP of the volume bucket the trade falls in                                                                                                        |
  | `fixing`           | market | price | price | -            | the price at the fixing of the trade's day                                                                                                              |
  | `next_open`        | market | price | price | -            | the price at the next session's open                                                                                                                    |
  | `best_venue`       | market | price | price | prints fills | the best price across venues' books at the trade: the lowest ask for a buy, the highest bid for a sell                                                  |
  | `consolidated_mid` | market | price | price | prints fills | the mid of the best bid and best ask across venues; null when they cross                                                                                |
  | `peer_flow`        | market | price | price | -            | the VWAP of similar public trades (the same side and size bucket) in the window before                                                                  |
  | `segment_flow`     | market | price | price | -            | the VWAP of public trades of the same flow segment in the window before, each in the segment it had at the trade's time                                 |
  | `reversion`        | market | cost  | bps   | prints fills | how far the mid came back, at the horizons 1s, 10s and 1m: the end, or the peak, of the markout curve                                                   |
  | `spread_capture`   | market | cost  | ratio | prints fills | the effective spread over the quoted one: 1 paid the whole spread, 0 the mid, below 0 better than it                                                    |
  | `sqrt_impact`      | market | cost  | bps   | -            | the square-root impact model's expected cost: a constant, the volatility and the share of volume                                                        |
  | `vol_norm_cost`    | market | cost  | sigma | -            | the cost to the mid, over the volatility                                                                                                                |
  | `pretrade_cost`    | fill   | cost  | bps   | fills        | the cost expected from a model fitted on our own fills: an intercept, the spread and the impact                                                         |
  | `queue_wait`       | fill   | cost  | ratio | -            | the time a passive fill waited over the time a queue like it is expected to take                                                                        |
  | `queue_drift`      | fill   | cost  | bps   | fills        | how far the mid moved between a passive order's placement and its fill, against the trader                                                              |
  | `arrival_mid`      | parent | price | price | fills        | the mid at the parent's start                                                                                                                           |
  | `decision_price`   | parent | price | price | fills        | the mid at the parent's decision                                                                                                                        |
  | `arrival_far`      | parent | price | price | fills        | the far touch at the start: the ask for a buy, the bid for a sell                                                                                       |
  | `arrival_near`     | parent | price | price | fills        | the near touch at the start: the bid for a buy, the ask for a sell                                                                                      |
  | `arrival_micro`    | parent | price | price | -            | the microprice at the start: the touch weighted by the other side's size                                                                                |
  | `end_mid`          | parent | price | price | fills        | the mid at the parent's end                                                                                                                             |
  | `interval_vwap`    | parent | price | price | -            | the market's VWAP over the parent's interval, both ends included                                                                                        |
  | `interval_median`  | parent | price | price | -            | the median print price over the interval                                                                                                                |
  | `interval_twap`    | parent | price | price | -            | the time-weighted mid over the interval                                                                                                                 |
  | `pov_price`        | parent | price | price | -            | the participation-weighted price at the caller's `rate`, a share of the market's volume                                                                 |
  | `delay_cost`       | parent | cost  | bps   | fills        | the cost of the market moving between the decision and the start                                                                                        |
  | `is_delay`         | parent | cost  | bps   | -            | the shortfall's delay part: the filled share's move from the decision to the arrival                                                                    |
  | `is_timing`        | parent | cost  | bps   | -            | the shortfall's timing part: from the arrival to the mid of the fills' moments                                                                          |
  | `is_impact`        | parent | cost  | bps   | -            | the shortfall's impact part: from the mid of the fills' moments to the price paid                                                                       |
  | `is_opportunity`   | parent | cost  | bps   | -            | the shortfall's opportunity part: the share never filled, at the end mid                                                                                |
  | `is_total`         | parent | cost  | bps   | -            | the implementation shortfall: the four parts, which add to it exactly                                                                                   |
  | `perm_impact`      | parent | cost  | bps   | -            | the permanent impact: the mid a horizon after the end against the arrival                                                                               |
  | `temp_impact`      | parent | cost  | bps   | -            | the temporary impact: the price paid against the mid a horizon after the end                                                                            |
  | `missed_fill`      | parent | cost  | bps   | -            | the opportunity cost of the quantity not filled, at the mid after the end                                                                               |
  | `ac_gap`           | parent | cost  | bps   | -            | the Almgren-Chriss trajectory gap: the realised trajectory against the model's                                                                          |

## The jobs

Two live jobs publish one long table, `exec_benchmark`, one row per
`(feed; venue; sym; trade_id; benchmark)`, so a benchmark added to the registry
is a row and not a column. Both are **horizon jobs** and **on demand, never with
the stack**: their inputs come from cryptorust's recorder or from cryptomock1,
neither of which starts by default.

  | Process                  | Reads                                 | Judges                        | Twin                                  |
  | ---                      | ---                                   | ---                           | ---                                   |
  | `exec_benchmark_trades1` | `crypto_public_trades`, `market_data` | every public print, at market | `hdb_exec_benchmark_trades_backfill1` |
  | `exec_benchmark_fills1`  | `executions`, `market_data`           | every fill of ours            | `hdb_exec_benchmark_fills_backfill1`  |

  | Column                     | Is                                                                                                                               |
  | ---                        | ---                                                                                                                              |
  | `time`                     | the plant's, or - for a twin - the trade's stamp plus the horizon                                                                |
  | `trade_time`               | the trade's own stamp, on the venue's clock                                                                                      |
  | `sym`, `venue`             | the instrument and the venue of the trade                                                                                        |
  | `feed`                     | `trade` (a public print) or `fill` (ours): which table the row was judged from, and which twin owns it                           |
  | `trade_id`                 | the print's id or our fill's `fill_id`: a string, as the trade carries it                                                        |
  | `parent_id`                | the parent order's id for a fill whose parent is known, empty otherwise                                                          |
  | `level`                    | what the row **is**: `market`, `fill` or `parent`                                                                                |
  | `judged`                   | the level the benchmark was **judged at**: its own, where it applies to the row                                                  |
  | `benchmark`, `val`, `unit` | the registry's name, the value, and its unit; a cost is positive when it went against the trader                                 |
  | `model_id`                 | the write-once snapshot of the coefficients a `pretrade_cost` value ran under, null for every other benchmark                    |

A benchmark a trade cannot support has **no row**: a missing row is "no
support", and nothing is published as a null. `level` and `judged` differ for a
fill whose `mid_at_trade` is a market benchmark judged at market: the row is a
fill, the benchmark a market one.

### Why a horizon job, and why one set

A benchmark that reads the market AFTER a trade (the reversion, up to a minute
on) can be judged only once that minute has passed. One that reads the book AT
the trade cannot be judged on arrival either: a book stamped at the trade can
arrive after it, and a twin re-reading the HDB would not reproduce the value.
The horizon kind (`src/etl/core/horizon.q`) waits until the reference has caught
up with the trade's horizon, so **a trade has the same values whenever it is
judged**, live or from the HDB. One horizon
(`.qpipe.transform.exec_benchmark.horizon[]`, the reversion's longest plus a
second), every benchmark of the set published together.

### What the jobs do not publish, and why

A horizon job has one reference table, the top of the books. So the set is the
registry's benchmarks that read nothing else: the book at the trade, the book
after it, the book at a parent's instants (the dashes above are the rest):

- **The tape** (`prev_trade`, `peer_flow`, `segment_flow`, the session and
  bucket VWAPs, `interval_vwap`, `interval_median`, `pov_price`, `sqrt_impact`
  without a declared volume): a second table. A trade's own table is its events,
  and a horizon job refuses the same table as events and as reference.
- **A session, a fixing or the stream of mids** (`next_open`, `fixing`,
  `interval_twap`): they wait for a window that is hours long, or read every
  book of an interval, which a probe at a few instants does not hold.
- **The parent's fills** (`is_*`, `perm_impact`, `temp_impact`, `missed_fill`,
  `ac_gap`): a parent's fills arrive in batches, so a value that reads them
  would change with how they were grouped (the parent rule above). A test holds
  none of them in the set.
- **Sizes of the book** (`arrival_micro`): the flat top of book carries none.
- **Declarations nothing supplies** (`vol_norm_cost`, `queue_wait`): a sigma, an
  expected wait. A default can never stand in for one.

Each is one call to the dispatcher on a `t` and `m` that hold what it reads.

### What a fill knows

The plant's `executions` carry no order, so a fill's placement time, liquidity
and parent order are unknown to the live job, which judges every fill at market
on what it is. The twin reads them from two OPTIONAL HDB tables - the flow that
has parent orders is some, not most, and nothing in this tree writes them:

  | Table           | Columns                                                                                                            |
  | ---             | ---                                                                                                                |
  | `fill_orders`   | `fill_id`, `parent_id` (empty for none), `placed_time`, `liquidity` (`passive` or `aggressive`)                    |
  | `parent_orders` | `parent_id`, `sym`, `side`, `decision_time`, `start_time`, `end_time`, `total_qty`, `limit_price`                  |

A fill in them is judged at the level they give it (`fill` with an order,
`parent` with a known parent), and the benchmarks of that level have a value. A
fill that is not in them keeps its market benchmarks and has no row for a
placement or a parent benchmark. An order or a parent delivered again is its
last delivery. `fill_orders` names a fill by `fill_id` alone: when two venues or
syms reuse an id, an order whose parent is of another sym is not the fill's own,
but an order with no parent, or a reuse within one sym, cannot be told apart, so
a flow with orders needs ids that are unique within a sym. A flow without the
tables is the live job's window row for row; `uqs job backfill` says which
source is live and which is the fixture, as for any source
(`UQF_SOURCE_CRED_HDB_EXEC_BENCHMARK_FILLS`).

### The fitted benchmark

`pretrade_cost` is a model fitted on our own fills (an intercept, the spread at
placement and a square-root impact term). `.qf.exec.bench_pretrade_cost_fit`
estimates it by least squares and `.qf.exec.bench_pretrade_cost` refuses to run
without the coefficients: a default can never stand in for a fit. Both are
pre-trade: when no `volume` is given, the impact term reads the volume the
fill's session had printed before its placement, never the whole session.

`hdb_exec_benchmark_fit_backfill1` fits it once a day, per sym, on the trailing
history its source reads (three days of fills with a placement time and the book
at each), and stores the coefficients as a **write-once snapshot** of kind
`exec_cost_model`, as the volatility models and flow segmentation store theirs.
One row per fit goes to `exec_benchmark_fit`: the span fitted on, how many
fills, the fit's rmse and r2, and the snapshot's id. A judge of fills picks, per
fill, the fit with the **newest end at or before the fill's own time** - by the
fit's end, never by the order the snapshots were stored in, and never one fitted
on data after the fill; of two fits of one day, the one made last, also when it
came out as an older one did - and the row's `model_id` names it, so a value is
tied to the coefficients that made it.

The model needs two declarations nothing supplies: the volatility over the
cost's horizon and the volume the fill's share is taken of, per sym
(`.qpipe.transform.exec_benchmark.sigmas` and `.volumes`). Until both are made
for a sym nothing is fitted or published for it. A site need not declare every
sym it trades: the fit logs the syms it left out and the day counts as covered.
After declaring one, fill the days already covered by running them under a new
`--source-version`; that fits every declared sym again. A day on which no sym is
declared is refused and stays uncovered. A run never removes the stored fit of a
sym it does not fit. The fit's source reads them with the history, as its
`declared` input, so a fit is a function of what the source returned - and the
source's fixture declares its one sym.

## The twins

  | Twin                                  | Window         | Partition | Key                                         |
  | ---                                   | ---            | ---       | ---                                         |
  | `hdb_exec_benchmark_trades_backfill1` | a day          | `trade`   | `feed venue sym trade_id benchmark`         |
  | `hdb_exec_benchmark_fills_backfill1`  | a day          | `fill`    | `feed venue sym trade_id benchmark`         |
  | `hdb_exec_benchmark_fit_backfill1`    | a day, aligned | -         | `sym fit_to`                                |

The two jobs write one table, so each twin is a **partition** of it
(`partition_column feed`) and its `replace` clears only its own feed's rows, and
`.qetl.uptime.twins` names each job's own twin. A twin applies the live job's
one function, `.qpipe.transform.exec_benchmark.trade_rows` or `fill_rows`, to
what the HDB holds: the prints or fills of the day, and the books at exactly the
instants the benchmarks read (at the trade and at each horizon after it, as the
latest book of each venue), read where the partitions are memory-mapped, so the
memory is proportional to the trades and never to the books. A window is
complete only through the instant the books reach less the reversion's furthest
horizon.

The fills twin refuses a day that holds `pretrade_cost` values it could not make
again: of a sym with no sigma and volume declared in its process, or with no fit
in its snapshot store that had ended when the fill's order was placed, the fit
the value would be made with. Fits are kept per status directory, so run it
where they were made, or fit the days before first.

The live job and its twin are tested over one scenario and must give the same
rows, except that a trade the live job expired because its books never arrived
is judged by a twin if the HDB has them. Horizon jobs do not replay (`ephemeral`
in each declaration): their pending trades are not rebuilt after a restart.

## Removing it

The library (`src/execution/benchmarks*.q`) is the quant library and stays. The
jobs that publish it are a leaf: nothing else names them.
`tests/qrun/test_exec_benchmark_removal.py` does the removal on a copy of the
tree and checks that it loads and passes (`-m release`):

1. `uqs job remove` the three workers, twins first:
   `hdb_exec_benchmark_trades_backfill`, `hdb_exec_benchmark_fills_backfill`,
   `hdb_exec_benchmark_fit_backfill`;
2. delete the live jobs' two files (`src/etl/streaming/exec_benchmark_trades.q`
   and `exec_benchmark_fills.q`), the shared transform
   (`src/etl/transforms/exec_benchmark.q`), the sources the workers shared
   (`src/etl/sources/hdb_exec_benchmark_*.q`), their tests, notebook 12 and this
   page;
3. take out the lines that hook it into shared files: the two plant tables,
   their catalog lines, the symbol-id entries, the profile and diagram
   exclusions, the index rows;
4. regenerate the generated files and check that nothing left names it.
