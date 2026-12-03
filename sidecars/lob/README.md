# lob

Publishes the order-book features of `.qf.mkt.lob_` (`src/market_data/lob*.q`)
to one long table, `lob_measure`, from the stack's `market_data` books: live,
and re-derived from the HDB.

## Install and run

```bash
uqs job install sidecars/lob --dry-run      # the plan (an install needs an instance, see docs/guides/sidecar-bundles.md)
uqs start lob_measure1                      # live; on demand, it buffers an hour of books
uqs job backfill hdb_lob_measure_backfill --source-version v1 --from 2026-09-17T10:00 --to 2026-09-17T11:00
```

  | Job                          | Kind      | Reads                                               | Writes        |
  | ---                          | ---       | ---                                                 | ---           |
  | `lob_measure` (lob_measure1) | streaming | `market_data` (rolling, `source_time`)              | `lob_measure` |
  | `hdb_lob_measure_backfill`   | backfill  | the `hdb_lob_book` source (the HDB's `market_data`) | `lob_measure` |

Both apply one transform (`.qpipe.transform.lob_measure.book_stats`, in
`hdb_lob_book.q`). It does no order-book arithmetic: every value is
`.qf.mkt.lob_measure[name;window;params]`, a state feature's value per book
computed once over the longest window and reduced under each window's start.

## The table

One row per (`sym`, `venue`, `window`, `as_of`, `measure`, `variant`, `agg`),
`venue` being the `market_data` source: `val`, the support (`cover`, the share
of the window with a fresh two-sided book; `n_books`, the books in force). A
value with no support has no row.

## Cadence

Windows are the last 30 seconds and 5 minutes, published every 30 seconds, and
the last hour, published every 5 minutes. The rolling kind has one period per
job, so the job runs on the 30 second grid and the transform publishes the hour
only when `as_of` is a multiple of 5 minutes: a decision by the instant alone,
so the live job and its twin agree. Lateness is 10 seconds.

The books standing when a window opens come from the rolling kind's look-back,
the books' `max_age` (5 seconds).

## The default specs

`.qpipe.transform.lob_measure.specs` declares 45 (measure; variant; agg) triples
covering all 30 features. `variant` labels the params that are not the feature's
defaults (null for the defaults): `l1`, `l10` (depth levels), `bps5`, `bps25`
(depth distance), `q5m` (size 5 million), `sell`, `q5m_sell`, `ask`. A new
variant is a row.

## Ladders

A source's ladder is additive or full amount (`.qetl.venue.ladder_sources`). A
source nobody declared refuses the publication by name.

## Time

One publication over an hour of books (a book every 100 ms, 10 levels a side)
takes about 1.9 s at a five minute point (all three windows) and 0.16 s at a
half minute point, on a laptop; the test holds them to 6 s and 1.5 s.
