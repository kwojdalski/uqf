# Volatility

Volatility is read off the data in many ways: the sum of squared returns, a
range, a count of ticks, a spread, a fitted conditional-variance model. Every
one sits behind **one contract**, a registry and one dispatcher. A rolling job
publishes them, with a bounded twin that re-derives any hour from the HDB and a
daily job that fits the models. The worked version, with its claims checked, is
notebook 11
([`11_volatility.qnb`](../../scripts/examples/notebooks/11_volatility.qnb)).

## The contract: one function of a window and parameters per measure

Every measure is a function of two arguments, a window `w` and parameters `p`,
in the `.qf.mkt` domain, named for what it is (`vol_rv`, `vol_bipower`,
`vol_parkinson`, `vol_tick_balance`).

  | Argument | Is                                                                                                              |
  | ---      | ---                                                                                                             |
  | `w`      | one instrument's window, a table ordered by `time`, in the standard column vocabulary only                      |
  | `p`      | a parameter dictionary, or `(::)`: the measure's declared defaults are laid under it; an unknown key is refused |
  | returns  | **one float**, in the unit the registry declares; **null** when the window cannot support it                    |

The vocabulary (`.qf.mkt.vol_columns`): a **book** is
`time mid bid ask bid_size ask_size` and, where a measure reads depth, the four
ladders `bid_prices bid_sizes ask_prices ask_sizes`; **trades** are
`time price size side` (side 1, -1, 0); **bars** are
`bar_start open high low close`, built by the shared `vol_bars`; a **cross**
measure's window also carries `venue`, naming which series each row belongs to.
`.qf.mkt.vol_book[rows;tcol]` makes the book window from recorded books
(`source_time` and the four ladders), by the rule `.qf.mkt.top_sides` applies
everywhere: a side with no usable level is null.

**Null is "no support", never an error.** A window with fewer rows than the
measure's `min_obs`, a derived series too short for the formula, an all-null
price: null. A structural mistake is never a null: a window that lacks a needed
column, a parameter of the wrong type, an unknown name, a value out of range, or
a label the window does not hold (a `reference`, a `target`, the `weights` of a
basket) throws, naming it, **whatever the window's length**. So does a window
whose `time` holds a null or runs backwards (within each venue, for a cross
window): every measure reads its window as ordered by time, and an unsorted one
gave a plausible wrong number.

**The check order**, the same in every measure and in the execution benchmarks
([the benchmark guide](execution-benchmarks.md)):

1. the window's columns and the parameter names and types (`vol_params`);
2. every parameter's value: the return clock's (`vol_clock_params`), then the
   measure's own through the shared `.qf.util.param_positive`, `param_span`,
   `param_at_least`, `param_whole` and `param_choice`; labels a parameter names
   are looked up in the window;
3. only then the null: a window below `min_obs`, a series too short;
4. the value leaves through `vol_finish`: one atom, cast to float.

Every refusal of a parameter reads `vol_<measure>: param <k> <what is wrong>`,
named after the measure the caller called, never a helper. A misspelt key reads
`vol_<measure>: unknown option(s) <k> - known: ...`.

**Units, one convention.** Returns are log returns. A variance is per window and
never annualised; a vol is the root of the window variance, so the estimators of
one quantity compare directly. `bps`, `count`, `ratio`, `ticks` and `rate_per_s`
are as named; `size2` is a size squared (the OFI variance) and `impact` a log
return per unit of size (Kyle's lambda, Amihud). Annualising is one separate
function, `.qf.mkt.vol_annualise[x;window;year]`, never inside a measure.

**Shared blocks,** so two measures never sample differently: `vol_grid[w;step]`
(as-of mid on a regular grid), `vol_returns[w;p]` (log returns on the grid, in
tick time or in volume time) and `vol_bars[w;width]` (OHLC, each bar opening on
the price in force at its start; a window with fewer than two prices makes no
bar). Whether a mid moved is one rule, `.qf.mkt.mid_moves` (q's tolerant `=`),
and a price in ticks is `.qf.mkt.price_ticks`, so the tick proxies and the
Hawkes events agree on what a move is.

## The registry and the dispatcher

`.qf.mkt.vol_measures` has one row per measure:
`name input needs defaults min_obs unit kind fn fit`. `input` is `book`,
`trade`, `bars` or `cross`; `kind` is `estimator`, `proxy` or `model`; `fit` is
null except for the fitted models. `.qf.mkt.vol_measure[name;w;p]` is the one
dispatcher: it refuses an unknown measure, a window lacking a needed column and
bad parameters, by name. **Everything calls a measure through it or the
registry** - the job, flow segmentation's features, the notebook - so a measure
added to the registry is published by the job with no edit to the job.

## The 52 measures

  | Measure            | Input | Kind      | Unit       | min rows | What it is                                                                                                |
  | ---                | ---   | ---       | ---        | ---      | ---                                                                                                       |
  | `rv`               | book  | estimator | vol        | 1        | realised volatility: root of the sum of squared log returns on the grid                                   |
  | `signature`        | book  | estimator | vol        | 1        | RV at a chosen step; read it at 1s, 5s, 30s, 1m for the signature plot                                    |
  | `bipower`          | book  | estimator | vol        | 1        | bipower variation's volatility: robust to jumps                                                           |
  | `minrv`            | book  | estimator | vol        | 1        | MinRV: the minimum of adjacent absolute returns, robust to jumps and rounding                             |
  | `medrv`            | book  | estimator | vol        | 1        | MedRV: the median of three adjacent absolute returns                                                      |
  | `jump`             | book  | estimator | var        | 1        | the jump component, RV less BV, floored at zero                                                           |
  | `semivar_up`       | book  | estimator | var        | 1        | realised semivariance of the positive returns                                                             |
  | `semivar_down`     | book  | estimator | var        | 1        | realised semivariance of the negative returns                                                             |
  | `kernel`           | book  | estimator | vol        | 1        | realised kernel with a Parzen weight: noise-robust                                                        |
  | `tsrv`             | book  | estimator | vol        | 1        | two-scale realised variance (subsampled, bias-corrected)                                                  |
  | `preavg`           | book  | estimator | vol        | 1        | pre-averaged realised variance                                                                            |
  | `quarticity`       | book  | estimator | var2       | 1        | realised quarticity: the variance of the variance estimators                                              |
  | `tick_rv`          | book  | estimator | vol        | 2        | realised variance in tick time: every n-th book                                                           |
  | `volume_rv`        | trade | estimator | vol        | 2        | realised variance in volume time: a return per `bucket` of traded size                                    |
  | `parkinson`        | bars  | estimator | vol        | 1        | high-low range estimator over bars                                                                        |
  | `garman_klass`     | bars  | estimator | vol        | 1        | range estimator using open, high, low, close                                                              |
  | `rogers_satchell`  | bars  | estimator | vol        | 1        | range estimator robust to drift                                                                           |
  | `yang_zhang`       | bars  | estimator | vol        | 3        | range estimator with overnight and open-to-close terms                                                    |
  | `atr`              | bars  | estimator | ret        | 1        | average true range                                                                                        |
  | `hl_range_bps`     | bars  | estimator | bps        | 1        | the window's high-low range, in basis points: log of the highest high over the lowest low                 |
  | `tick_balance`     | book  | proxy     | ratio      | 2        | (upticks - downticks) over all consecutive mid pairs, a pair that did not move counting in the divisor    |
  | `tick_reversal`    | book  | proxy     | ratio      | 3        | share of changes that reverse the one before                                                              |
  | `tick_intensity`   | book  | proxy     | rate_per_s | 2        | changes of mid per second, from the first priced row to the window's last row                             |
  | `tick_move`        | book  | proxy     | ticks      | 2        | mean absolute change of mid, in ticks (needs the tick size)                                               |
  | `tick_levels`      | book  | proxy     | count      | 1        | distinct price levels touched                                                                             |
  | `tick_run`         | book  | proxy     | count      | 2        | longest run of same-direction changes                                                                     |
  | `trade_rate`       | trade | proxy     | rate_per_s | 2        | trades per second                                                                                         |
  | `roll_spread`      | trade | proxy     | bps        | 4        | Roll's effective spread from the autocovariance of trade price changes                                    |
  | `quoted_spread`    | book  | proxy     | bps        | 1        | mean top-of-book spread over the mid, in basis points                                                     |
  | `spread_vol`       | book  | proxy     | bps        | 2        | deviation of the quoted spread                                                                            |
  | `microprice_vol`   | book  | estimator | vol        | 2        | volatility of the size-weighted mid (microprice)                                                          |
  | `imbalance_vol`    | book  | proxy     | ratio      | 2        | deviation of the book imbalance over the top levels                                                       |
  | `depth_depletion`  | book  | proxy     | ratio      | 2        | rate at which the touch depth is consumed                                                                 |
  | `ofi_var`          | book  | proxy     | size2      | 3        | variance of order flow imbalance                                                                          |
  | `kyle_lambda`      | trade | estimator | impact     | 3        | Kyle's lambda: price impact per unit of signed size                                                       |
  | `amihud`           | trade | proxy     | impact     | 2        | Amihud's illiquidity: absolute return per unit of traded size                                             |
  | `venue_dispersion` | cross | proxy     | bps        | 2        | dispersion of a sym's mids across venues, in basis points                                                 |
  | `venue_crossing`   | cross | proxy     | ratio      | 2        | share of instants at which two venues' quotes cross                                                       |
  | `beta_residual`    | cross | estimator | vol        | 8        | idiosyncratic volatility once a reference series' beta is regressed out                                   |
  | `basket_vol`       | cross | estimator | vol        | 8        | correlation-implied volatility of a basket of the window's syms                                           |
  | `realised_skew`    | book  | estimator | ratio      | 4        | realised skewness of the returns                                                                          |
  | `realised_kurt`    | book  | estimator | ratio      | 4        | realised kurtosis of the returns                                                                          |
  | `max_excursion`    | book  | proxy     | bps        | 2        | furthest the mid strays from its first value, in basis points                                             |
  | `abs_autocorr`     | book  | proxy     | ratio      | 5        | autocorrelation of the absolute returns (volatility clustering)                                           |
  | `ratio_short_long` | book  | proxy     | ratio      | 3        | vol of the recent short span over the whole window's                                                      |
  | `volvol`           | book  | estimator | vol        | 4        | volatility of the volatility: the deviation of sub-window vols                                            |
  | `ewma`             | book  | estimator | vol        | 2        | exponentially weighted vol, with a half-life; `scale` forecast (default) or window                        |
  | `garch`            | book  | model     | vol        | 30       | GARCH(1,1): `scale` forecast (default) is the next return's vol, window the window's own                  |
  | `gjr`              | book  | model     | vol        | 30       | GJR-GARCH: GARCH with an asymmetric response (EGARCH's sign effect); `scale` forecast (default) or window |
  | `har`              | book  | model     | vol        | 2        | HAR-RV: the regression forecast of the next bucket's realised variance                                    |
  | `kalman`           | book  | model     | vol        | 30       | Kalman filter stochastic volatility                                                                       |
  | `hawkes`           | book  | model     | rate_per_s | 2        | Hawkes intensity of mid changes                                                                           |

**`scale`.** EWMA, GARCH and GJR take the same `scale` param. `forecast` (the
default) is the volatility of the next return, `horizon` summing n forecasts;
`window` is the root of the model's conditional variances summed over the
window's own returns, which reads on the scale of `vol_rv` on the same window.
`horizon` belongs to `forecast` only: under `window` a horizon other than 1 is
refused, and an unknown `scale` is refused by name. The unit is `vol` either
way.

The fitted models are the five with a `fit`: `garch`, `gjr`, `har`, `kalman` and
`hawkes`. EWMA is a model with nothing to fit (its half-life is a parameter), so
it runs with the rest.

## Fitted models are a pair

`fit[history;p]` reads a history the way its measure reads a window and returns
the parameter dictionary (BFGS from lib/ml's optimiser where the likelihood
needs it, least squares for HAR). The measure `vol_<name>[w;p]` takes that
dictionary as `params` and runs only the cheap recursion. It **refuses by name**
(`vol_garch: param params ...`) to run without parameters, with parameters
outside their constraints, or with parameters fitted at another sampling step.
`offset_share` (Kalman) is a parameter of `vol_kalman_fit` only. Fitting is
deterministic per interpreter: a stored snapshot gives the same value live as in
a batch, but the BFGS fits (`vol_garch_fit`, `vol_gjr_fit`, `vol_kalman_fit`,
`vol_hawkes_fit`) may stop at another point of an equally good likelihood on
KDB-X and PeachQ, so read a snapshot on the interpreter that wrote it.

## The jobs

Two live jobs, one table. The rolling kind reads one table, so the book measures
and the trade measures are two jobs; they share every decision through one
transform (`src/etl/transforms/vol_measure.q`), and a `feed` column says which
table a row came from.

  | Process                            | Kind          | Reads                               | Publishes                    | Notes                                                  |
  | ---                                | ---           | ---                                 | ---                          | ---                                                    |
  | `vol_measure1`                     | rolling       | `market_data`                       | `vol_measure`                | every book, bars and cross measure, per sym and venue  |
  | `vol_measure_trades1`              | rolling       | `crypto_public_trades`              | `vol_measure`                | the trade measures, per sym and venue                  |
  | `hdb_vol_measure_backfill1`        | bounded, twin | the HDB's `market_data`             | `vol_measure`                | an aligned hour, `replace`, the `book` partition       |
  | `hdb_vol_measure_trades_backfill1` | bounded, twin | the HDB's `crypto_public_trades`    | `vol_measure`                | an aligned hour, the `trade` partition                 |
  | `hdb_vol_fit_backfill1`            | bounded       | the HDB's `market_data`, three days | `vol_fit`, and the snapshots | once a day                                             |

All are on demand and none starts with the stack: the live jobs buffer an hour
of input.

**`vol_measure`** is long and unkeyed, `time` first:
`time sym venue window as_of measure val model_id feed`. `window` is the length
of the window that ended at `as_of` (30 seconds, 5 minutes, 1 hour; every 30
seconds), `val` the measure in the registry's unit (the column is `val`: `value`
is a q keyword and cannot be a column name in a query), `venue` the source or
venue, or `all` for a measure across a sym's venues or several syms. A measure
the window cannot support has no row. Adding a measure needs no schema change.
`model_id` names the snapshot of fitted parameters a model measure ran under,
null otherwise.

**What it declares.** The measure set is every registry measure that needs no
fit, plus the fitted ones once a fit exists, less
`.qpipe.transform.vol_measure.skip`. Three measures need a declaration about the
instrument and publish only for it: `tick_move`
(`.qpipe.transform.vol_measure.ticks`: sym to tick size), `volume_rv`
(`buckets`: sym to traded size per bucket) and `beta_residual` (`reference`: the
reference sym). `basket_vol` is equal-weighted over the syms of the window. The
cross measures read each series as-of one grid and drop a series whose latest
mid is older than `max_age` (5 seconds), so a series that went silent is not
carried at its last mid to the window's end. A range measure reads the window's
mids cut into bars (`bar_width`: 5 seconds, 30 seconds, 5 minutes by window).

**Live equals batch.** The job and its twin call the same function, `book_stats`
or `trade_stats`; `tests/q/test_hdb_vol_measure_backfill.q` requires the same
rows, row for row. The twin differs only where it must: a window with no books
runs no transform, an HDB book is never late, `time` is `as_of`. Its `replace`
clears only its own feed's rows, so an hour rebuilt after a book was refiled
under another venue holds no row of the old one. It clears nothing in an hour
with no row of its input, nor in the first hour of a day when no row of the day
before's last hour was read: the live job's rows there cannot be made again. A
model measure is computed from the fits in the snapshot store, so rebuild with
the store the live job wrote, or its model rows go. Its source is complete only
through the newest book the HDB holds.

**The daily fit.** `hdb_vol_fit_backfill1` fits each fitted model for each sym
and source with at least 200 mid changes in three days, at a ten-second step,
using the registry's own `fit` and the mid-changes the HDB holds (never a
ladder). A key the library refuses by name (a mid that does not move, a history
too short for HAR) has no fit that day and is logged; anything else stops the
run. Each fit is a write-once snapshot of kind `vol_model` (`.qetl.snapshot`)
holding the key, the span and the parameter dictionary, and a row of `vol_fit`.
**The live job reads the snapshot store** - a file the fit job writes - and
uses, per (sym, venue, measure), the fit with the **newest end at or before the
instant the window ends**: by the fit's own end, never the order snapshots were
stored in, and never one fitted on data after the window. A key with no fit
publishes no model measure.

## Running it

```text
uqs start vol_measure1 vol_measure_trades1   # the book and trade measures, once market_data and trades flow
uqs job backfill hdb_vol_fit_backfill --from 2026-09-17 --to 2026-09-18 --source-version v1
uqs job backfill hdb_vol_measure_backfill --from 2026-09-17T10:00 --to 2026-09-17T11:00 --source-version v1
```

The twins take an aligned hour. Export `UQF_SOURCE_CRED_HDB_VOL_BOOK`,
`UQF_SOURCE_CRED_HDB_VOL_TRADES` or `UQF_SOURCE_CRED_HDB_VOL_HISTORY` as
`localhost:<hdb port>` for a live read; without it the source's fixture is used.

## Removing it

The library functions in `src/market_data/volatility*.q` are the quant library
and stay. The jobs, tables and notebook are one checked operation
(`tests/qrun/test_vol_measure_removal.py`): delete
`src/etl/transforms/vol_measure.q`, the three sources, the two live jobs' file
and the three workers, their tests, the notebook and this guide, take the two
tables out of `plant_tables.q`, the catalog and the symbol-ids policy,
regenerate, and the tree loads and every generator is current.
