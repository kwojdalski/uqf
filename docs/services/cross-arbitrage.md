# Cross-currency arbitrage

`crossarb1` asks a different question from `arbitrage1`, which is why it is a
different process.

  | process      | question                                                                              |
  | ---          | ---                                                                                   |
  | `arbitrage1` | are two **sources** crossed on the **same** pair?                                     |
  | `crossarb1`  | is the **direct** market for a pair out of line with a **route through other pairs**? |

Is EURJPY trading away from EURUSD × USDJPY, and by how much, at a size you
could actually work?

<!-- Source: docs/diagrams/superbook-chain.d2, the diagram the superbook page
     embeds. Rendered by `scripts/generate/derive.py diagrams` (CI --check). -->

![The chain top to bottom, with arbitrage1 and crossarb1 both subscribing to superbook and publishing separate tables](../diagrams/superbook-chain.svg)

Both jobs read `superbook`, so `crossarb1` is a second **consumer** of the
`marketdata1` chain rather than a fifth link in it. Stopping one leaves the
other running.

## Algorithm

The arithmetic is not written in this job. `src/pricing/cross.q` already walks
depth across an arbitrary chain of legs, converting the notional hop by hop, and
marks a shortfall when a middle leg cannot carry it. What is left is one idea:

> the shortest path **excluding the direct leg** is the synthetic route

<!-- q-example: transcript -->
```q
q) .qf.mkt.ccy_shortest_path[`EURUSD`GBPUSD`USDJPY`AUDUSD`EURJPY except `EURJPY;`EUR;`JPY]
`EURUSD`USDJPY
```

With the route in hand, price both sides of it at the notional and compare
against the direct book:

- synthetic **bid** above the direct **ask** → buy the pair, sell the route
  (`direction` = `` `buy_direct ``)
- direct **bid** above the synthetic **ask** → the reverse
  (`` `buy_synthetic ``)

A pair crossed both ways gets one row: the larger edge, unless that one cannot
be worked (too thin, or too old) and the smaller one can. Each direction is
judged on the levels it would trade.

Worked through, with EURUSD 1.1000/1.1002 and USDJPY 150.00/150.02:

```
synthetic EURJPY bid = 1.1000 * 150.00 = 165.000000
synthetic EURJPY ask = 1.1002 * 150.02 = 165.052004
```

A direct EURJPY ask of 164.90 is 0.10 cheap: buy 1mm EUR directly at 164.90,
sell it through the route at 165.00, for 100,000 JPY of gross edge. That is the
first test in `tests/q/test_cross_arbitrage.q`.

## Output

`cross_arbitrage` is an append-only **status history**, like `arbitrage`: an
opportunity that recovers, expires or is withdrawn publishes `active=0b`. Read
the latest row per pair **before** filtering on `active`, or a cleared
opportunity stays on screen:

```q
latest:select by sym from cross_arbitrage;
select from latest where active
```

  | column                             | meaning                                                                                        |
  | ---                                | ---                                                                                            |
  | `route`                            | the legs the synthetic price was built from, in traversal order                                |
  | `direct_price` / `synthetic_price` | the two sides being compared, at `size`                                                        |
  | `gross_edge`                       | their difference, in the quote currency per base unit                                          |
  | `gross_profit`                     | `size × gross_edge`; null when `fully_filled` is false                                         |
  | `fully_filled`                     | whether the notional can be worked through **every** leg                                       |
  | `skew`                             | how far apart the direct book and the route's legs were quoted                                 |
  | `as_of`                            | the **oldest** book's timestamp, direct or leg — an opportunity is as old as its stalest price |

### Two columns to read first

**`fully_filled`.** A route is only as deep as its thinnest leg. If EURUSD can
fill 1mm EUR but USDJPY can only absorb 100k of the ~1.1mm USD that produces,
the edge is real at some smaller size and not at this one. It is reported with
`fully_filled=0b` rather than silently priced at a level nobody can trade, and
its `gross_profit` is null rather than the notional times an edge only part of
it can earn --- an unfillable "profit" is the main way a detector like this
lies. It is also published `active=0b`: `active` claims an edge at the row's
`size`, and the row keeps `gross_edge` so the edge can still be seen.

**Full-amount sources.** `superbook` merges every source into one ladder, and
the sweeps add its levels up. A source whose levels are each a full-amount quote
(`full_amount` in `.qetl.venue.ladder_sources`) has no depth to add, so its
levels are left out of the books this job holds and the source is warned about
once. A source with no declared kind is kept, as before.

**`skew`.** A synthetic price multiplies legs quoted at different moments.
`superbook`'s own expiry does not prevent a two-second-old EURUSD being combined
with a fresh USDJPY, which manufactures an edge out of nothing but elapsed time.
Legs further apart than `.qpipe.job.cross_arbitrage.max_skew` are published with
`active=0b` and their `skew` filled in --- present so it can be seen, rather
than dropped. The two bounds are separate: `superbook`'s `max_age` limits how
old any leg can be, `max_skew` how far apart the legs can be.

## What it does not claim

Gross quoted edge only. No fees, no brokerage, no credit eligibility, no
settlement-date matching, no execution, and no attempt to size the trade beyond
the single configured notional (`.qpipe.job.cross_arbitrage.notional`, 1mm).
Nothing here is a trading signal.

Routes are shortest-path only. A longer route that happened to price better is
not searched for, because enumerating every route is combinatorial in the number
of currencies and a detector that reports several invites reading the best one.

## Running it

On demand, like the rest of the chain, and as a set:
`uqs start --profile arbitrage` starts `marketdata1`, `superbook1`, `arbitrage1`
and this process, checked against [the
budget](../architecture/stack.md#what-starts-and-why-not-all-of-it) before
anything starts. `crossarb1` also runs without `arbitrage1`.

## Why the triangle exists

The four original demo pairs are **all USD-legged**:

```
EURUSD  GBPUSD  USDJPY  AUDUSD
```

Every route between two non-USD currencies passes through USD exactly once and
never returns. There is no cycle, so there is no direct cross to compare a
synthetic against, and a detector built on that feed set would publish inactive
rows forever.

`EURJPY` was added to `.qf.demo.pairs` to close the triangle, starting at
`1.0850 × 149.50`. Each pair then wanders **independently**, so the three drift
apart and the synthetic and direct prices cross from time to time. That is what
gives the detector something to report --- and it is also why those reports are
an artefact of three unrelated paths, not a market. On real feeds the same code
answers a real question; on this one it is a demonstration that the pipeline
works.
