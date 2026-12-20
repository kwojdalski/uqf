# lob

Publishes the order-book features of `.qf.mkt.lob_*` (`src/market_data/lob*.q`)
to one long table, `lob_measure`, from the stack's `market_data` books: live,
and re-derived from the HDB. The features, the table, the cadence and the
default specs are in
[docs/reference/lob-features.md](../../docs/reference/lob-features.md).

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
`hdb_lob_book.q`), which does no order-book arithmetic.

## Time

One publication over an hour of books (a book every 100 ms, 10 levels a side)
takes about 1.9 s at a five minute point (all three windows) and 0.16 s at a
half minute point, on a laptop; the test holds them to 6 s and 1.5 s.
