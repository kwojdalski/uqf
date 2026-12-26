# Defining a reference price

A reference price is the market's price for one instrument, computed from
`market_data` alone, under a rule that may change with the clock, and kept in
its own table, `reference_price`. It is independent of any markout: a markout
keeps computing its reference on the fly. The notebook
[`scripts/examples/notebooks/07_reference_prices.qnb`](../../scripts/examples/notebooks/07_reference_prices.qnb)
runs everything below in one scratch q process.

## A definition

A definition is an instrument, a time zone (`UTC` unless said), a clock (`venue`
unless said) and a rule table. Each instant falls under exactly one rule.

```q
/ the weekday price is the micro-price of the consolidated book (every venue's ladders merged)
.qetl.reference.register[`consolidated_micro;`venues`stale`offset`transform`combine!(`all;`spec;0D;`ladders;`consolidated_micro)];
.qetl.refprice.define[`btc_ref;`sym`tz`rules!(`BTC;`UTC;([]
    rule_id: `weekend`weekday;
    days:    (`sat`sun;`weekdays);
    from:    (00:00;00:00);
    to:      (24:00;24:00);
    venues:  (`binance_spot;`all);
    method:  `twap_mid`consolidated_micro;
    window:  (0D00:00:02;0D);
    every:   (0D00:00:01;0D)))]
```

A variant that reads depth, like `consolidated_micro`, needs the books' ladders;
the live job's buffer keeps them for exactly the definitions that need them. A
crossed touch (two venues' stale quotes) is priced null, never guessed.

**The clock.** A book's `source_time` is the venue's own stamp (clock `venue`)
or this stack's receipt time (`receipt`), which is all a feed with no exchange
stamp has. A definition reads books on one clock, its spec's `clock`, for its
events, windows and variants alike, and the clock is part of its `config_id`. An
instrument none of whose books, anywhere in the data, are on the definition's
clock is refused by name, not priced as null at every instant. Where the clock
has books but is quiet for a range - or changed for good, a feed that now stamps
receipt time - the range has no price (null, or no row) and the log says so once
a process, naming the instrument, the clock and the last book on it: a range
gives the same rows alone as inside a longer one. Declare the clock the books
are on to price them:

```q
.qetl.refprice.define[`eur_ref;`sym`clock`rules!(`EURUSD;`receipt;rules)]
```

  | Column      | Meaning                                                                                                                             |
  | ---         | ---                                                                                                                                 |
  | `rule_id`   | unique; required with two rules or more (a default by position would change with the order). One rule may leave it out: `r1`        |
  | `days`      | `` `all``, `` `weekdays``, or a list of days                                                                                        |
  | `from`,`to` | half-open time of day `[from, to)` on the zone's wall clock; `24:00` is the end of the day                                          |
  | `venues`    | `` `all``, or the sources whose books may set the price - no other can                                                              |
  | `method`    | a registered reference variant (the price **at** the instant), or `twap_mid`, `median_mid`, `ewma_mid` (**over** a trailing window) |
  | `window`    | `0D` for a variant; above zero for a window method. Trailing only: a window never extends past its instant                          |
  | `every`     | `0D`: every book change on the rule's venues. A duration: a grid aligned to the clock                                               |
  | `throttle`  | optional: with `every` `0D`, the last change in each interval of the aligned grid                                                   |
  | `stale`     | optional, `0D00:00:10`: how old a venue's latest book may be                                                                        |
  | `fallback`  | optional: venues used, and only they, when the rule's own give no price                                                             |
  | `combine`   | optional, `median`: how a window method's per-venue prices fold across venues                                                       |
  | `params`    | optional dictionary: a variant's parameters, or `halflife` for `ewma_mid` (default half the window)                                 |

**Coverage is proved at declaration**, by the reference policy engine
(`src/etl/core/reference_policy.q`): a gap or an overlap anywhere in the week is
refused by name, e.g.
`reference_policy: refprice.btc_ref: no rule covers BTC on sat 00:00-24:00`.

## What a window method is

Over `[t - window, t]` per venue: the book in force at the window's start (if no
older than `stale` there) and every book after it, up to the instant. `twap_mid`
weights each by how long it was in force, `median_mid` counts each once,
`ewma_mid` weights a moment `u` by `e^-(t-u)/tau`. A venue whose latest book at
`t` is older than `stale` has no price. Per-venue prices are folded by
`combine`. Where the window straddles a regime change, the rule of the **end**
instant prices all of it.

## When a row is produced

- **events** (`every` `0D`): at every book change on the rule's venues, and at a
  change on a `fallback` venue only where the rule's own venues give no price at
  it;
- **grid** (`every` a duration): at multiples of it from midnight in the zone,
  each priced by the state at or before the tick, **null** when stale. Each
  local day restarts the grid at its own start, so on a 23- or 25-hour day the
  spacing is kept. A day starts at the first instant whose local date is that
  date: after 00:00 where the clocks spring forward at midnight
  (`America/Havana`), at the first of two 00:00s where they fall back;
- **throttled** (`throttle`): on change, the last change in each interval.

## Output

`reference_price`: `time` (the plant's stamp), `source_time` (the instant the
price is for), `sym`, `definition`, `bid`, `ask`, `mid`, `rule` (which rule
produced the row) and `config_id`, the definition's content-addressed version: a
changed rule set never shares an id with the old one. A missing venue gives
null, never another venue's price, unless the rule declares a `fallback`.

## Live and history

`reference_price1` (job `reference_price`) publishes every definition loaded in
its process as books stream past. `hdb_reference_price_backfill1` recomputes a
range from the HDB with the same core, replacing the live rows for the same
`(definition; sym; source_time)`:

```
uqs job backfill hdb_reference_price_backfill --from 2026-09-11 --to 2026-09-16 --source-version v1
```

A changed definition has a new `config_id`: its history is recomputed by running
the backfill over the range. Definitions are declared in a q file loaded after
`src/etl/init.q` in each process that runs the job.

The content behind a `config_id` includes each rule's effective variant, written
out in full. Before `.qetl.refprice.version` 2 that text was cut at the console
width, so two definitions whose variants differed only past the cut shared an
id. Every definition's `config_id` is now a different value from the one
recorded under version 1: rows already stored keep their old id, and a backfill
over the range stamps the new one. Version 3 adds the definition's clock to the
content, so every `config_id` changed again: rows stored under version 2 keep
their old id until a backfill re-keys them.

The live job keeps as much of the past as its rules read - the longest window,
staleness and throttle interval, plus the offset of a rule's variant and its
fallback's (`.qetl.refprice.reach`) - so its rows are the backfill's.

A window costs the rows in it - two bisections over the declared sort and an
indexed read, never a `where` beyond the date - so a backfill's memory follows
the instants it produces, not the market (`docs/architecture/markout-memory.md`,
`tests/q/test_mapped_heap.q`).
