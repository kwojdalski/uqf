# Markouts and memory: the market is mapped, never copied

Market data can run to tens of terabytes. A markout run must never copy it into
a process heap: its memory grows with its **executions**, which are small, and
not with the market (#2288). This page is the design, what it relies on in q,
and the numbers that show it holds.

## What q does, verified on KDB-X

- `select cols from market_data where date=d` - the date and nothing else in the
  `where` - keeps the columns **memory-mapped**. Any other constraint (`sym in`,
  a time range, a source) materialises a copy of every column it names. On a
  20-million-row partition the date-only select added about 600 bytes to the
  heap and mapped 960MB; the same select with `sym in` added 50MB.
- An as-of join keyed on `sym`, `source`, `source_time` against such a selection
  touches only the pages it needs, but only when done the right way. `aj` with
  three keys groups the right table by `(sym; source)` inside each parted `sym`
  by copying that sym's columns into the heap for the call (at 100 million rows
  a day the high-water mark went from 64MB to 192MB around one `aj` of 200
  probes). A two-key `aj` does not copy but cannot tell sources apart.
- So `.qetl.mapped.asof` does the search itself: it finds each equality-key run
  by galloping (a few elements, never a column) and runs every probe's binary
  search over its run's as-of column in lockstep, `log2(longest run)` rounds of
  one gather each. It returns exactly what `aj` returns
  (`tests/q/test_mapped_books.q` holds the two equal), and its heap and
  high-water mark do not move with the number of rows.

## The layout it relies on

- **Flat top of book.** `market_data` carries `bid` and `ask`: the level-0 sides
  as floats, null for a side the source withdrew (`.qf.mkt.top_sides`' rule,
  applied once at write time by `.qetl.plant.with_flat`, which every mapping
  calls). The ladders stay beside them, mapped and untouched: a markout reads
  none.
- **`rid`.** The row's position in its partition as sorted. A match returns the
  `rid` of each book, and `.qetl.mapped.depth_at` reads a mapped ladder at those
  rows only, refusing a `rid` whose row does not carry the flat top the match did.
  Nothing on a markout's path calls it (a gate refuses it).
- **Pointer columns (#3000).** `two_sided_rid`, after `rid`: see [Match and
  conditions](#match-and-conditions).
- **Sorted, and the sort is the declaration.** By `sym`, `source`,
  `source_time`, with `p#` on `sym`. uqf's own finish (`.qetl.io.finish_parts`)
  writes it from the plant's declared sort rule; TorQ's end-of-day sort writes
  it from `scripts/torqconfig/sort.csv` (KDBSERVCONFIG puts that file ahead of
  `lib/torq`'s, which is never edited), after which
  `scripts/processes/uqs_row_ids.q` numbers the rows.
  `uqs data compress --report` reads the same `sort.csv` and names any partition
  not in this order. Nothing in the search names those columns: `arranged`,
  `require_arranged`, `arrange`, `runs`, `asof` and `asof_where` take the order
  from the table's declared sort (`.qetl.plant.sorting`), as a table name or as
  the columns themselves (the HDB, which never loads the plant, is handed them).
  **Every sort column but the last is an equality key; the last is the as-of
  column.** `tests/q/test_mapped_match.q` runs tables declared
  `region, sym, venue, ts` and `sym, time` through the same code and holds them
  to a scan.
- A `(sym; source)` is on one clock: the clock belongs to the feed that writes
  the source.

## One date at a time

`.qetl.mapped.tob_at` runs where the partitions are mapped - hdb1 loads it, or a
process that loaded an HDB - and is sent the probes: each leg of each execution
at the execution's instant and at every horizon. For each date within the
stored-date skew of a probe it reads the date's columns with a date-only select
and asks `asof`; probes no book answers go on to the earlier dates, down to the
reference's age limit. It returns the distinct matched books: memory
proportional to the probes. The three bounded sources (`hdb_fx_markouts`,
`hdb_crypto_markouts`, `hdb_eq_markouts`) call it, and
`scripts/gates/check.py markout-mapped` refuses a markout file that selects
`market_data` with a `where` beyond the date or names a depth column.

## The core's input

`markout_core.calc` takes a top-of-book table - `sym`, `source`, `source_time`,
`bid`, `ask`, `clock` - sorted and attributed as above. It **checks** that
(`.qetl.mapped.require_arranged`: the attribute, and the order in full for a
small table, by sampled neighbours for a mapped one) and refuses it otherwise;
it never sorts or copies. `markout_core.score` is the entry the domains'
transforms call: it arranges a small in-memory table first (a live job's buffer
arrives in time order) and passes an arranged one through untouched.

## The reference is a declared variant

A markout's reference is `SELECT x TRANSFORM x COMBINE` (`.qetl.reference`):
which books count (venue set, staleness, offset - by the as-of search over the
flat keys), a pure function of one book, a pure function of the books across
venues. **Variant #1**, `best_top`, is the rule every markout used before: every
venue, the latest book within `max_age`, level 0, the highest bid and lowest
ask. `tests/q/test_reference_variant.q` holds it bit-identical to
`.qf.mkt.best_across_venues`. The spec's `reference` key names the variant; one
other than #1 goes into the run's configuration snapshot and so its `config_id`
(#1999). Variant #1 adds nothing, so every result scored under it keeps its id.

A markout run uses the spec's one variant; a LIST of them is `.qetl.variant`
(`src/etl/core/variant_run.q`) and `markout_variants.calc`.

### Reference policies: a variant per instant (#2996)

The spec's `reference` may instead name a **reference policy**
(`.qetl.reference.policy`, `src/etl/core/reference_policy.q`): a rule table that
picks the sources and the variant per reference instant. One complete regime per
row - `rule_id`, `priority`, `active_from` (inclusive) and `active_to`
(exclusive, `24:00` allowed) in UTC, `weekdays` (`` `all ``, `` `weekdays `` or
day symbols), `instrument_selector`, `sources`, `reference_variant`, `max_age`
(`0Nn` keeps the variant's staleness) and `parameters` (merged into the
variant's, refused when its transform lacks the key):

```q
rules:([] rule_id:`asia_open`london_open`us_open`fallback; priority:10 20 30 0;
    active_from:00:00 08:00 12:00 00:00; active_to:08:00 12:00 21:00 24:00;
    weekdays:`weekdays`weekdays`weekdays`all; instrument_selector:`EURUSD`EURUSD`EURUSD`all;
    sources:(`LP_A`LP_B;`LP_A`LP_C;`LP_B`LP_D;`all);
    reference_variant:`best_top`median_top`best_top`best_top; max_age:4#0Nn; parameters:4#enlist ())
.qetl.reference.policy.register[`fx_sessions;rules]
spec:spec,enlist[`reference]!enlist `fx_sessions
```

`register` refuses a malformed rule by name and **proves** coverage: for every
instrument the rules name (and any other, when a rule selects `` `all ``), every
weekday and every window between the boundaries the rules declare, at least one
rule matches and only one at the top priority - exhaustive, not sampled. At run
time `t0` and `t1` are each matched on their own timestamp, the probes are
grouped by rule, and each group is priced with the rule's sources as the venues,
so a source outside the rule cannot set the price. An instant no rule matches
fails as `unmatched_reference_rule`; there is no fallback the rules do not
declare.

The policy's canonical content goes into the configuration snapshot, so a
different policy is a different `config_id`, while a spec without a policy keeps
its id. A row does not repeat its rules:
`.qpipe.transform.config_markout.reference_rules` re-derives `ref_rule_t0`,
`ref_rule_t1` and their variants from the row's `config_id`, `sym`,
`source_time` and `horizon`. The jobs read their books by the spec's `max_age`,
so a policy with a rule whose `max_age` is longer is refused when the spec is
validated (`.qetl.reference.policy.require_max_age`): raise the spec's
`max_age`, or lower the rule's.

### Reference variants at scale (#2289)

Reference prices may be wanted in a thousand ways, and a stored column per way
is impossible at this size. A variant is a declaration, so a list of them
factors and the market is touched once:

1. **SELECT** - per distinct (venue set, offset, match) the as-of search over
   the flat keys (`tob_at`), returning the books and their `rid`s. Without a
   match the staleness only filters the matched books afterwards.
2. **DEDUPE** - the distinct books across every variant.
3. **GATHER ONCE** - `.qetl.mapped.gather` (in the process that maps
   `market_data`) reads the columns the variants' transforms declare, for those
   books in one `depth_at` call through their `rid`s: a slice of k rows x those
   columns. `.qetl.mapped.depth_reads` counts the rows read and the gather
   refuses to return unless the count equals the distinct books;
   `scripts/gates/check.py variant-gather` refuses variant code that names
   `market_data`, a second reader of the extra columns, and a gather that stops
   deduping or counting.
4. **TRANSFORM** - each distinct (transform, parameters) once over the slice.
5. **COMBINE** - each variant's, across the books matched to each instant.

The cost is (fills x horizons x venues) x (depth + distinct transforms) and does
not depend on the size of the market, or on the number of variants beyond the
transforms and combines themselves.

**Declared columns (#3000).** A transform declares the `market_data` columns it
reads as a symbol list, `needs`:

```q
.qetl.reference.add_transform[`micro;`bid`ask`bid_sizes`ask_sizes;(`symbol$())!();{[slice;unused_params] ...}];
```

`top` is `` `bid`ask ``, and the ladder transforms list the ladders they read. A
column `market_data` does not have is refused at registration, by name. A
transform whose list holds no ladder runs over the books a SELECT matched; one
that does runs once over the gathered slice, which carries exactly the union of
the variants' `needs`: memory proportional to the matched books and the columns
declared, never to the market. A promoted variant's weight `w` is declared but
not stored in `market_data`: the mapped gather refuses it by name, and it runs
over books that carry it (`.qetl.variant.flat`).

#### Match and conditions

A variant's SELECT may carry `match`, a dictionary the matched book must
satisfy. It may name exactly two kinds of column:

  | key                         | value                    | means                                                        |
  | ---                         | ---                      | ---                                                          |
  | an equality key of the sort | a value, or a list       | only those runs are searched (no read at all)                |
  | a declared condition        | `1b`                     | the latest book in the run that passes it                    |

```q
.qetl.reference.register[`two_sided;`venues`stale`offset`transform`combine`match!(
    `all;0D00:00:30;0D;`top;`best;enlist[`two_sided]!enlist 1b)];
```

**A condition is declared on the plant table, beside its sorting**, as a q
expression over the table's flat columns:

```q
.qetl.plant.condition[`market_data;`two_sided;"(not null bid) & not null ask"];
```

and the table declares its pointer column, `two_sided_rid` (long). The partition
writer stores, for each row, **the rid of the latest row of the same run at or
before it that passes the condition, null if none** - `.qetl.mapped.pointer`,
one vectorised pass at write time, by the one function
`.qetl.mapped.pointers.write`. Three writers call it: uqf's own finish
(`.qetl.io.assign_row_ids`), TorQ's end-of-day sort
(`scripts/processes/uqs_row_ids.q`, which loads the plant and refuses to load
without it) and `uqs data check --apply` (which also checks a partition's
pointers against its rows). A partition written before the column existed is
refused by the search with a fix-it message: *run `uqs data check --apply`*.

**The search.** Bisection on the as-of column finds the latest book at or before
the instant; the match then costs one indexed read of `<name>_rid` at that book
and one read of the as-of column at the pointer, for the staleness bound. A
constant number of reads per probe, however long the stretch of failing books. A
match that names anything else is refused at registration, by name: a stored
column that is no key and no declared condition, a ladder, the as-of column, a
condition with any value but `1b`, or a second condition (the latest row passing
two conditions is not derivable from two pointers: declare their conjunction as
a condition of its own). Declaring one is a table edit and a migration, which is
the point: a condition nobody declared has no pointer, and answering it would be
a scan of the window per probe.

`tests/q/test_mapped_match.q` holds the pointer and the search equal to a scan;
`tests/q/test_variant_columns.q` holds a variant with a match, and one declaring
`market`, equal to a scan through the gather and through books in memory alike.

**Compression.** `market_data` IS written compressed (gzip, block 17, level 6,
after three days: `src/etl/compression_policy.q`), and a compressed column is
not mapped but inflated a block at a time on access, so the claim is measured
there too (`tests/q/run_mapped_heap.q compress`, then `measure_match`). The heap
`.Q.w[]` counts is the same on the compressed partition and flat in the market
on both; the resident set is noisy (first-touch faults dominate; it does not
rise with the market) and runs a few MB higher compressed.
`tests/q/test_mapped_heap.q` asserts the heap for both; the resident set is
reported, not asserted.

**Declaring a variant** is one file under `src/etl/core/variants/` (globbed;
nothing else changes) and a test:

```q
.qetl.reference.register[`vwap_5m_best;`venues`stale`offset`transform`combine`params!(
    `all;`spec;0D;`vwap;`best;enlist[`qty]!enlist 5000000f)];
```

The registry validates the spec (venues, staleness, offset, a registered
transform and combine, parameters of the transform's own names and types, a
match on stored flat columns). The stored definition carries the transform's
`needs` and the `match`, so a changed column list or condition is a changed
`config_id`. The starter set, beside `best_top`: `micro_median`, `vwap_1m_best`,
`sizew_mid`, `median_top` and `depth3_wmean`, each with a hand-computed test in
`tests/q/test_reference_starter.q`. New transforms and combines are
`.qetl.reference.add_transform` / an entry in `.qetl.reference.combines`
(`reference_library.q`).

**Venue-weighted and anti-spoof combines (#3017, #3041).** A plain combine is
`{[tid;px;n]}` and sees only prices. These are *parameterised*, registered with
`.qetl.reference.add_combine`: they declare what they read beyond bid, ask and
`w` (`source`, `sym`, `at`) and carry their own parameters, completed by a
variant's `params` and checked at registration. A plain combine is untouched.
Their parameters and rules are in the qDoc of `reference_library.q` and
`reference_persistent.q`; what they have in common:

- `venue_wmean` weights venues by declared weight, renormalising over the live
  venues only while the live declared weight is at least `min_weight`; below it
  the price is null, so "one venue down" never quietly becomes another's price.
- `anti_spoof` weights a venue by the volume that *traded* on it in a window
  (exponentially decayed), never by displayed size; below `min_volume` the price
  is null rather than a fallback to displayed size.
- `anti_spoof_persistent` rebuilds each venue's mid from its ladders, counting a
  level by how long that exact price has been continuously resting.

The trades and snapshots are read like `market_data`: from the table's declared
sort by two bisections per (sym, venue) run, only the window's rows touched, no
`where` beyond the date. Two things that would otherwise be silently wrong are
refused:

- **Clock.** The window ends at the book's as-of time (`source_time`, the
  venue's clock), so the trades must be sorted on that same column: a table
  bisected on the plant's receipt `time` would cut the window short by the
  venue's latency. A table whose declared sort does not end in the market's
  as-of column is refused by name. `crypto_public_trades` is therefore declared
  sorted (sym, venue, source_time).
- **Midnight.** A day's partition is registered per date
  (`.qetl.reference.add_trades`, `.qetl.reference.add_books`). A window is
  priced only when every date it touches is registered, and the
  `.qetl.reference.skew` days after its last: a row is stored under the date it
  was received, so a trade stamped before midnight can be in the next date's
  partition (`.qetl.reference.held`). Otherwise the price is null, never the
  price of the part held, and `.qetl.reference.unpriced` lists the sym, instant
  and reason. A day with no trades must be registered empty.

**Configuration.** Each variant has its own `config_id`: the id of the snapshot
`config_markout` records for the spec naming it
(`.qpipe.transform.markout_variants.ids`, `pin`). `markout_variants.calc` stacks
one `markout_core.calc` per variant under a `variant` key; each row carries its
variant's `config_id`.

**Tier 1.** A hot variant can be stored: `.qetl.variant.flat` writes the
transform's answer as flat columns (`bid`, `ask`, `w`), and
`.qetl.variant.promote` registers the same SELECT and COMBINE over the `stored`
transform. `tests/q/test_variant_run.q` holds the two bit-identical.

**Measured** (`tests/q/run_mapped_heap.q measure_variants`, KDB-X, 500
executions against a market of 200,000 rows a day, one SELECT group): the gather
is 1,624 books and 598,832 B of heap at 1, 10, 100 and 1,000 variants; only
evaluation time grows (2 ms to 1,638 ms). With three distinct offsets (three
SELECT groups) the gather is 1,800 books at every count: it grows with the
distinct SELECTs, never with the variants.

### Consolidated-book combines (#3002)

A transform reduces ONE book to a bid, an ask and a weight, so no combine sees
two venues' depth together. A **ladder combine** does: the transform `ladders`
passes each matched book's ladders through, and the combine receives them
grouped by instant (`src/etl/core/reference_consolidated.q`). **Consolidated**
means the venues' ladders merged into one book:

- `consolidated_micro`: the micro-price of the cross-venue touch (highest bid
  anywhere, lowest ask anywhere, the size at each summed over every venue
  quoting exactly that price). It always lies inside the tradeable touch, which
  a per-venue micro-price does not.
- `consolidated_vwap`: the ladders merged, a buy filled off the asks cheapest
  first, a sell off the bids dearest first; `bid` is the sell price, `ask` the
  buy price, `mid` their midpoint.

```q
.qetl.reference.register[`cvwap_5;`venues`stale`offset`transform`combine`params!(
    `all;`spec;0D;`ladders;`consolidated_vwap;`qty`crossed`max_instants!(5f;`null;2000))]
```

The parameters are the transform `ladders`': `qty` (VWAP only), `crossed`
(`` `null `` default or `` `as_is ``), `invert` (`0b`) and `max_instants`
(default 2000). Each rule is a refusal, or a null with a reason that
`.qetl.reference.reasons` returns, never a guess:

  | rule                       | what happens                                                                                                                                                   |
  | ---                        | ---                                                                                                                                                            |
  | staleness                  | the SELECT filters each venue's book BEFORE merging; a stale venue is not in the book                                                                          |
  | different `market`         | a venue list spanning two markets is refused at registration; with `` `all `` an instant whose books span two is null, `mixed_market`                          |
  | depth                      | a quantity the merged levels cannot fill is null on that side, `insufficient_depth`; never extrapolated                                                        |
  | crossed consolidated touch | `crossed` `` `null `` (default): the instant is null, `crossed`; `` `as_is ``: the formulas run on it                                                          |
  | no book / one side         | null, `no_books` / `one_sided`                                                                                                                                 |
  | inverted pairs             | `invert:1b` inverts every ladder: prices `1/p`, bids become asks and the reverse, sizes become size x price                                                    |
  | batch size                 | cost is instants x venues x levels; `.qetl.variant.run` checks `max_instants` BEFORE the ladders are gathered and prices a larger batch in pieces of that size |

Fees and venue access (a venue the desk cannot trade on still sets the touch)
are out of scope: a later, declared per-venue adjustment.
`tests/q/test_reference_consolidated.q` holds both combines to brute-force
merges on random books with ties, thin sides and crossed touches.

## The live path

A live horizon job buffers its reference as the transform declares it. The
transform's market input is the flat top, so the buffer holds `source_time`,
`sym`, `source`, `bid`, `ask`, `clock` and no depth, bounded by what the pending
executions can still need. Jobs that declare `shared_reference` and read the
same table in one process keep **one** buffer: the first to see a batch appends
the rows any of them keeps, and a trim keeps the union of what each member's
pending events can still need (`src/etl/core/horizon_shared.q`). The stack runs
one job to a process, so this takes effect where jobs are loaded together (a
single-process run, the test suite).

The same declared variants run over that bounded buffer: `.qetl.variant.live`
arranges and numbers the buffer exactly as the gathered slice is, so a live job
and a bounded run price a variant alike (`tests/q/test_variant_run.q`). A buffer
must carry every column the variants declare (`needs`) and every column their
conditions read, or `.qetl.variant.live` refuses it, naming the columns and the
variants that read them. A condition's pointer in a live buffer is made as the
slice is made (`.qetl.variant.slice` runs `.qetl.mapped.pointer` over it): one
vectorised pass per evaluation, not state kept between appends, because the
buffer is re-sorted into run order for every evaluation anyway.

## Migrating an HDB

`uqs data check` (dry) lists what is missing (`bid`, `ask`, `rid` per partition)
and the partitions not in the declared order. `uqs data check --apply` asks,
then - with the stack stopped, as for any migration - derives the flat top from
each partition's stored ladders in chunks (they stay mapped), rewrites a
partition not in order in the HDB writer's staging area and swaps it in whole
under the write lock, and numbers its rows. A partition already in order with
its numbers right is not touched; a second run changes nothing. The bootstrap
fill that every `uqs` command runs does **not** do any of this: a null `bid`
would read as a withdrawn book, and deriving it reads every ladder.

## Measured

`tests/q/run_mapped_heap.q` builds a synthetic HDB (two days of `market_data`,
sorted, flat, no depth columns) and, in a fresh process that maps it, runs the
`hdb_fx_markouts` source's query and the worker's transform, reporting what
`.Q.w[]` says the run added to the heap. `tests/q/test_mapped_heap.q` asserts
the shape; the numbers below are the run (KDB-X, 2,000 executions scored against
the day's `N` rows; "before" is the old HDB shape with three-level ladders).

  | rows per day `N` | before: heap added                 | after: heap added                     |
  | ---              | ---                                | ---                                   |
  | 100,000          | 39.7 MB                            | 8.7 MB                                |
  | 1,000,000        | 305.7 MB                           | 9.1 MB                                |
  | 10,000,000       | (grows with `N`: ~300 bytes a row) | 9.9 MB                                |
  | 100,000,000      | (grows with `N`)                   | 9.9 MB; high-water mark unchanged     |

With the market held at 1,000,000 rows a day, the heap added grows with the
executions: 4.5 MB for 1,000, 9.1 MB for 2,000, 18.2 MB for 4,000. A book's
depth read through its `rid` is flat the same way, while selecting the day's
books with a `where` beyond the date grows with the market.

To measure at a size of your own: build with
`q tests/q/run_mapped_heap.q build DIR ROWS EXECUTIONS` and `measure` the same
arguments, or set `UQF_HEAP_ROWS` for the suite.

## Reference prices over a window (#3009)

A reference price over a trailing window (`twap_mid`, `median_mid`, `ewma_mid`;
`src/etl/core/mapped_windows.q`) reads a RANGE per (sym; venue) run, found by
the same two-step search: the first book after the window's end and the first
after its start, each a bisection of the as-of column, then the rows between
them by index. The cost of a probe is the rows in its window, never the market;
the rows are read a chunk of probes at a time (`cap` rows) and reduced where the
partitions are mapped. `tests/q/test_mapped_heap.q` holds the backfill's heap
flat as the market grows tenfold. See [reference
prices](../guides/reference-prices.md).
