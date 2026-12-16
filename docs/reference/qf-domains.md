# The seven `.qf` domains

The quant library loads into seven namespaces under one root, `.qf`. They
replaced twenty-four single-purpose namespaces (`.qccy`, `.qfwd`, `.qexec`,
...); no old namespace is defined any more, and nothing forwards from one. This
page is the map: what each domain is for, where the line between `px` and `mkt`
runs, and the conventions for helpers that share a namespace. The per-function
reference is the qDoc block on each function, collected in [`man.q`](../man.q);
the files, their tests and the conventions every module follows are in
[`quant-modules.md`](quant-modules.md).

## The domains

  | Namespace  | Holds                                                                                        | Files (under `src/`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | Replaced                                          |
  | ---        | ---                                                                                          | ---                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | ---                                               |
  | `.qf.px`   | theoretical pricing and the financial conventions it rests on                                | `foundation/ccy.q`, `daycount.q`, `calendar.q`, `rates.q`; `pricing/forwards.q`, `options.q`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | `.qccy` `.qcal` `.qdcf` `.qrates` `.qfwd` `.qopt` |
  | `.qf.mkt`  | analytics over observed market data: books, cross references, microstructure, quality, as-of | `market_data/book.q`, `lob.q`, `lob_features_price.q`, `lob_features_depth.q`, `lob_features_flow.q`, `lob_features_quality.q`, `microstructure.q`, `microstructure_shape.q`, `microstructure_tape.q`, `microstructure_venues.q`, `volatility.q`, `volatility_realised.q`, `volatility_range.q`, `volatility_ticks.q`, `volatility_micro.q`, `volatility_cross.q`, `volatility_tails.q`, `volatility_models.q`, `volatility_forecast.q`, `dqchecks.q`, `asof.q`; `pricing/cross.q`, `attribution_routes.q`                                                                              | `.qbook` `.qcross` `.qmicro` `.qdqc` `.qasof`     |
  | `.qf.exec` | execution-quality metrics and P&L allocation                                                 | `execution/execution.q`, `execution_attribution.q`, `markout_curve.q`, `benchmarks.q`, `benchmarks_market.q`, `benchmarks_venues.q`, `benchmarks_cost.q`, `benchmarks_fill.q`, `benchmarks_parent.q`, `benchmarks_shortfall.q`, `parent_rollup.q`; `portfolio/allocation.q`                                                                                                                                                                                                                                                                                                             | `.qexec` `.qalloc`                                |
  | `.qf.port` | positions, desk exposure, portfolio risk, limits                                             | `portfolio/positions.q`, `desk_positions.q`, `risk.q`, `limits.q`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | `.qpos` `.qdesk` `.qrisk` `.qlimit`               |
  | `.qf.math` | numerical and statistical primitives                                                         | `foundation/stats.q`, `clusters.q`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | `.qstats`                                         |
  | `.qf.util` | schema checks, metadata tables, rendering, namespace discovery                               | `foundation/schema.q`, `render.q`; `metadata/metatables.q`; `namespaces.q`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              | `.qschema` `.qrender` `.qmeta` `.qns`             |
  | `.qf.demo` | example defaults and the synthetic market                                                    | `examples/example_defaults.q`; `etl/synthetic_market.q` (the ETL loads it); `etl/core/segment_demo.q` (`etl/core/segment.q` loads it)                                                                                                                                                                                                                                                                                                                                                                                                                                                   | `.qexdef` `.qsynth`                               |

`.qf` itself holds namespaces and no functions. There is no intermediate public
namespace: `.qf.px.options` does not exist and is not to be introduced; a new
function goes into one of the seven. `.qdata` (external data access) stays out
of the migration and remains `.qdata`; `.qetl`, `.qpipe` and `.qtorq` are
untouched.

Files do not follow directories. `pricing/cross.q` is `.qf.mkt` and
`foundation/schema.q` is `.qf.util`; the mapping is the table above and the
header of [`src/init.q`](../../src/init.q).

Discovery: `.qf.util.owned[]` and `.qf.util.functional[]`
([`src/namespaces.q`](../../src/namespaces.q)) walk the `.q*` roots, so `.qf` is
listed as a container and each domain as a functional namespace. A tool that
scans the root for a `q` prefix sees `.qf` and nothing in it, which is why every
tool goes through the enumeration.

## Where `px` ends and `mkt` begins

`px` is **theoretical**: a value computed from inputs the caller supplies -- a
rate, a vol, a tenor, a day-count convention, a currency pair -- by a model or a
convention. Given the same arguments it gives the same answer, whatever any
market is doing: `.qf.px.fwd_simple`, `.qf.px.gk_call`, `.qf.px.df_simple`,
`.qf.px.pip_factor`.

`mkt` is **observed**: a value computed from market data that was seen -- an
order book, a quote table, a tape -- so the answer depends on which levels
exist, how deep they are and when they were stamped: `.qf.mkt.sweep_price`,
`.qf.mkt.cross_book_at`, `.qf.mkt.microprice`, `.qf.mkt.lookup`.

The line that matters most is the one the migration kept: **forward pricing is
`px`; the synthetic cross priced from books is `mkt`.** `forwards.q` turns spot,
rates and a tenor into a forward and swap points. `cross.q` chains the books
that exist to price a cross rate at a size. Both can produce "a EURJPY price",
from different information, and keeping them apart is what stops a theoretical
price being mistaken for an executable one. The test for a new function: does it
need a book or a tape to be called at all? Then `mkt`. Does it need only numbers
and conventions? Then `px`.

The domains are not acyclic with respect to each other -- `forwards.q` (`px`)
uses the shared book maths in `book.q` (`mkt`), and `cross.q` (`mkt`) uses
`ccy.q` (`px`) -- so the dependency graph is held where it is acyclic, between
modules (files):
[`scripts/gates/policy/module_deps.py`](../../scripts/gates/policy/module_deps.py)
lists every allowed edge, refuses a new one and refuses a cycle.

## Helpers in a shared namespace

Several files define names into one namespace, which sets three rules.

- **One definition per name.** Two `name:` lines in one namespace leave the
  winner to load order and give the loser's callers the other function. The gate
  above fails the second, naming both files.
- **Qualify every reference to a library name.** The library is defined from the
  root context, so a bare name inside a function is a parameter, a local or a q
  built-in -- never a sibling. A call to any library function, in the same file
  or another, is written in full (`.qf.px.ccy_pair_legs`), which is also how the
  gate sees a dependency between files.
- **A helper is a name like any other.** A private helper is tagged `/ @private`
  in its qDoc block, lives in the domain beside the public names, is left out of
  the contract surface, and needs a descriptive name that is unique in the whole
  domain -- not `ok`, `validate` or `cols`. Prefer the narrow word:
  `empty_desk_book`, not `empty_book`.

State follows the same rule. A constant is assigned in one file; no file
reassigns another's (`flat_tolerance` is `risk.q`'s, and `desk_positions.q`
calls it as `.qf.port.flat_tolerance`). The quant library keeps no mutable
state.

### Names that changed beyond the prefix

A name that was defined in two namespaces that now share one, or that a qSQL
phrase reads as a column, got a descriptive name:

  | Former                                | New                                    | Why                                                                                                                                             |
  | ---                                   | ---                                    | ---                                                                                                                                             |
  | `qdesk.empty_book`                    | `.qf.port.empty_desk_book`             | `qpos.empty_book` is a book keyed on `sym`; the desk book is keyed on declared dimensions                                                       |
  | `qdesk.apply_fills`                   | `.qf.port.apply_desk_fills`            | `qpos.apply_fills` folds average cost fill by fill; the desk function nets a batch                                                              |
  | `qdesk.ccy_exposure`                  | `.qf.port.desk_ccy_exposure`           | `qpos.ccy_exposure` reads an average-cost book; the desk function reads a netted one                                                            |
  | `qexdef.size_unit`                    | `.qf.demo.level_size_unit`             | `qsynth.size_unit` (1,000,000 as a long) is the size the synthetic feeds publish at; this is the example book's level size                      |
  | `qalloc.step` (private)               | `.qf.exec.lot_match_step`              | `execution_attribution.q` selects and groups by a `step` column; a function of that name in the same namespace makes the name ambiguous in qSQL |

Every other public name kept its own: the new one is the old name under its
domain, so `qfwd.fwd_simple` is `.qf.px.fwd_simple` and `qmicro.microprice` is
`.qf.mkt.microprice` (the *Replaced* column above says which domain took which
namespace). Two error-message prefixes changed with their namespaces:
`qasof.lookup: ...` is now `asof.lookup: ...` and `qopt: t must be >= 0` is now
`options: t must be >= 0`.

## The three book shapes behind a `quotes` parameter

A parameter named `quotes` takes one of three shapes. The function's
`@param quotes` line says which, and a shape check up front
(`require_depth_quotes`, `require_cols`) refuses the wrong one by name rather
than returning nulls (#3088 QF5).

  | Shape                 | Columns                                                                                                                                                                    | Taken by                                     |
  | ---                   | ---                                                                                                                                                                        | ---                                          |
  | depth quotes          | `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes` (vector columns) | the microstructure, cross, attribution and data-quality functions; `.qf.util.require_depth_quotes` |                                              |
  | mid quotes            | `sym`time`mid`                                                                                                                                                             | `markout_at_horizons` and its `_within` form |
  | top of book per venue | `time`sym`venue`bid`ask`bsize`asize` (scalar columns, the plant's `quote` table)                                                                                           | `venue_quality`                              |

`book.q` reshapes a wide or mis-typed table into the depth shape. The
top-of-book `bsize`/`asize` are the plant's persisted column names; the depth
shape's `bid_sizes`/ `ask_sizes` are vectors. They are different quantities (one
level, or a ladder), so the two spellings stay. Unifying the three shapes into
one is a design change and is not made here.

## PeachQ

kdb+ 4.0 cannot switch into a nested context (nor could PeachQ before v0.89),
and this tree opens none: no `\d` names more than one level, in `src/`,
`scripts/`, `sidecars/` or the q blocks of `docs/`
([`check.py nested-contexts`](../../scripts/gates/policy/nested_contexts.py)
holds the one list of what it scans). Every name is defined from the root, fully
qualified (`.qf.px.growth_simple:{[r;t] ...}`), and a lambda names its own
siblings and constants in full too, because a lambda defined from the root
resolves an unqualified global at the root. `\l src/init.q` and
`\l src/etl/init.q` therefore load on PeachQ as they stand, the docs blocks run
there, and the PeachQ lane flattens only what `tests/` still nests.

Two consequences of writing names in full:

- Inside a function, a bare name is a parameter, a local or a q built-in, never
  a sibling. Read `.qf.px.growth_simple[r;t]`, not `growth_simple[r;t]`.
- A qSQL phrase that names a column which is also a function in the namespace is
  ambiguous to the flattener (`flatten_contexts.py --target 5.0`, which reads
  the tree back as nested), so a helper called `step` or a function called
  `rolling_ofi` beside a column of that name is worth avoiding; that is another
  reason to give helpers narrow names.

## Adding to a domain

1. Choose the domain by the `px`/`mkt` rule above and the table at the top. Do
   not add a namespace.
2. Define the function fully qualified (`.qf.<domain>.name:{...}`), in an
   existing file or a new one, never inside `\d .qf.<domain>`. For a new file,
   add the `\l` line to `src/init.q` in dependency order and a matching
   `tests/q/test_<module>.q` to `tests/run_tests.q`.
3. Check the name is free in the whole domain
   (`uv run python scripts/gates/check.py module-deps`).
4. A cross-file call is a new edge: add it to `ALLOWED` in the same change.
5. Regenerate the contract surface
   (`uv run python scripts/generate/derive.py contract-surface`).

## Code outside this repository

Anything that calls the library by name needs the new spelling; there are no
aliases. Look in a site-owned bundle, sidecar or notebook for fully qualified
calls, names held in symbols or built at run time, query strings sent over IPC,
`\d .qpos`-style blocks that add to a library namespace (they now create a
separate, empty one), namespace listings that expect one level under `q*`, and
tests that assert an error message beginning `qopt:` or `qasof.lookup:`.

Stored profile metatables written before the rename refuse `.qf.util.refresh`
("a different definition"): `.qf.util.fingerprint`
([`metatables.q`](../../src/metadata/metatables.q)) hashes a definition
including any lambda it embeds, and a lambda carries the name it was defined
under. Rebuild them with `.qf.util.collect`. Nothing else the library persists
names a function.
