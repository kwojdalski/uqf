# Notebooks: uqf, by running it

q notebooks that explain this framework by running it. Each is prose, code and
charts in one file, takes about fifteen minutes, and needs nothing but one
scratch q process - no stack, no tickerplant, no database.

  | Notebook                                                                       | What it shows                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
  | ---                                                                            | ---                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
  | [`01_quant_library.qnb`](01_quant_library.qnb)                                 | The seven `.qf` namespaces, by following one pair through a desk's day: conventions and dates, a forward from interest parity, an option and its greeks, a position, its exposure and its VaR.                                                                                                                                                                                                                                                                                                                       |
  | [`02_books_and_execution.qnb`](02_books_and_execution.qnb)                     | The observed market: the one quotes shape the library reads, what a size costs to sweep, a cross built from pairs that are quoted, the as-of rule, markouts and their sign convention, and data-quality checks.                                                                                                                                                                                                                                                                                                      |
  | [`03_pipeline_in_one_process.qnb`](03_pipeline_in_one_process.qnb)             | The pipeline framework with no stack: a job as a declaration, windows and the coverage ledger, a re-run that does nothing, a window that fails its check and is claimed nowhere, the repair, the streaming twin, the job graph.                                                                                                                                                                                                                                                                                      |
  | [`04_markouts.qnb`](04_markouts.qnb)                                           | The markout pipeline, one step at a time: the sign of a markout, probes, the as-of search, the reference as SELECT x TRANSFORM x COMBINE, a reference policy, the scored rows and their statuses and `config_id`, the long, wide and nested layouts, and the live job beside the batch path.                                                                                                                                                                                                                         |
  | [`05_reference_search.qnb`](05_reference_search.qnb)                           | How a markout reference finds its books in mapped `market_data`: the declared sort as equality keys and an as-of column, the search held to `aj`, a declared condition and its pointer column, the refusals, the gather by `rid`, and a date-only select that stays mapped.                                                                                                                                                                                                                                          |
  | [`06_consolidated_book.qnb`](06_consolidated_book.qnb)                         | Pricing a markout reference off the consolidated book: two venues' ladders merged, consolidated VWAP and micro-price against per-venue ones, ties at the touch, insufficient depth, a crossed touch and its policy, stale and mixed-market venues, the batch limit.                                                                                                                                                                                                                                                  |
  | [`07_reference_prices.qnb`](07_reference_prices.qnb)                           | The reference-price job: a definition as a rule table (weekend one-venue twap, weekday median), coverage refused by name, the regime switch at 00:00 UTC and a window straddling it, events / grid / throttled side by side, null versus a declared fallback, the `rule` and `config_id` on the output.                                                                                                                                                                                                              |
  | [`08_query_log.qnb`](08_query_log.qnb)                                         | Query debug mode: one switch, one log line per query - qSQL with its arguments as values, its form (qSQL or the whole tree), rows, ms and target - for a local read, a functional select, a gateway request and a failure; no credential in any line, and nothing rendered when it is off.                                                                                                                                                                                                                           |
  | [`09_flow_segmentation.qnb`](09_flow_segmentation.qnb)                         | Flow segmentation: trades grouped by the shape of their markout curve, from declared parts (entity, features, window, model, label) with a content-addressed `config_id`; k-means from the vendored KX toolkit, k chosen by silhouette; fitted on the past and assigned forward, with the distance and confidence of every row. Invented flow with three known behaviours, so each claim is checked against what was put in.                                                                                         |
  | [`10_venue_weighted_and_anti_spoof.qnb`](10_venue_weighted_and_anti_spoof.qnb) | Reference mids across venues: a fixed weight per venue that is renormalised only while enough declared weight is live, and an anti-spoof mid weighted by the volume that traded, decayed by time, and a persistence-weighted one that counts a ladder level only as far as it has rested - each checked against a hand computation and a brute force.                                                                                                                                                                |
  | [`11_volatility.qnb`](11_volatility.qnb)                                       | Volatility behind one call: a window small enough to check by hand, the measures of every family against their definitions, the registry, a fitted GARCH and its refusal to run without parameters, and the job that publishes them with no arithmetic of its own.                                                                                                                                                                                                                                                   |
  | [`12_execution_benchmarks.qnb`](12_execution_benchmarks.qnb)                   | Execution benchmarks behind one call: a print judged at market, the sign every cost shares, the levels (a market print has no parent benchmarks), the shortfall and its parts that add to the total, a pre-trade cost model fitted on fills built to a known answer, and the job that publishes them with no arithmetic of its own.                                                                                                                                                                                  |

Notebook 10 stands apart: it is for a reader choosing how a reference price
across venues is built, and needs only the first two to follow.

Read the first three in order. The first two are the library; the third is why
the framework around it is shaped as it is, and its idea - *a claim is true, or
absent* - first appears in the second. The fourth takes one pipeline, the
markout, apart step by step, and needs the first three only as background. The
ninth uses both: a worked feature of the framework (declared parts, a model
fitted on the past) over the markouts of notebook 2's kind. Notebooks 5 and 8
each take one part of the framework further - the reference search and the query
log - and read best after the third.

## Opening one

They are `.qnb` files, the notebook format of the
[q-lint](https://github.com/kwojdalski/q-lint) VS Code extension. They need
version 0.28.0 of it or later: the values shown inside the prose (`{{q: ...}}`)
and the shell runner below arrived then, and an older one shows them as text.

1. Start a scratch q **from the repository root** - the notebooks load
   `src/init.q` by a relative path, and refuse to run from anywhere else:

   ```
   q -p 5010
   ```

2. In VS Code, add that process to q-lint (**Add Process**, then **Connect to
   Process**) and open a notebook.

3. **Run All.**

Use a process of your own, never one that belongs to a running stack: the cells
define names in the root namespace, and notebook 3 runs real workers. It points
them at a new, empty temporary status directory before it loads anything, and
refuses to run inside a TorQ process.

Without VS Code, q-lint's runner executes a notebook from a shell and writes the
result as a page:

```
node ~/.vscode/extensions/wojdalski.q-lint-<version>/out/qnbrun.js \
    scripts/examples/notebooks/01_quant_library.qnb --process localhost:5010 -o 01.html
```

## Changing or adding one

Every notebook here is run on each change, by the test that runs the worked
examples beside them:

```
uv run pytest tests/qrun/test_worked_examples.py -k notebook
```

It runs each notebook's code cells, and the live values (`{{q: ...}}`) its prose
shows, as one script on KDB-X. So:

- **The last code cell checks the claims the prose made**, and throws unless
  they all hold. A notebook that only *ran* would still pass with every sentence
  in it false; this is what makes a stale explanation a failing test. A new
  claim in the prose gets a line in that cell.
- **Commit without outputs.** Clear All Outputs, then save. Outputs are a run's,
  not the notebook's: committed, they go stale with the next change to the
  library, and every Run All would show as a diff. The test refuses a notebook
  that carries any.
- **A cell runs as a script does.** An indented line continues the statement
  above it, and a line holding only `/` opens a block comment.
- **No name after a q builtin.** `cross`, `fills` and `cov` each cost this
  folder a run; `qlinter` reports them (QF001-QF004) on the script that **Export
  Notebook as q Script** writes.
- **Run All twice.** A notebook that works once and fails the second time in the
  same process teaches the wrong thing about the framework. Notebook 3's first
  cell empties what its last run left in memory for this reason.
