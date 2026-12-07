# wide_markout

Markouts of synthetic crypto fills against the HDB's `crypto_book`, read in its
**wide** layout: each list column (`bid_prices`, `bid_sizes`, `ask_prices`,
`ask_sizes`) split into one float column per level, `bid_prices_0` ...
`bid_prices_<n-1>`. Kept apart from the in-tree `crypto_markout` so it can be
checked on its own (#3131).

Two jobs compute the same markouts from the two input layouts, so each can be
checked against the other:

- `wide_markout_backfill` widens the books and reads
  `bid_prices_0`/`ask_prices_0`, into `wide_book_marks`;
- `nested_markout_backfill` reads the first item of each
  `bid_prices`/`ask_prices` list as stored, into `nested_book_marks`.

Everything after the level-0 read is shared, so for the same window the two
tables must hold the same rows. The test holds them to it, and a run over
`output/uqs/hdb` (2026.09.22 10:00 and 2026.09.21 18:00) gave 720 identical
rows.

A third job, `book_marks_by_fill_backfill`, writes the same markouts one row per
fill instead of one row per fill and horizon: `book_marks_by_fill` has
`ref_time_<h>`, `ref_mid_<h>`, `markout_<h>` (bps) and `status_<h>` for each
horizon `h` in milliseconds: `neg_500` (500 ms before the fill), `1000`, `10000`
and `60000`.

## Install and run

```bash
uqs job install sidecars/wide_markout --dry-run      # the plan (an install needs an instance, see docs/guides/sidecar-bundles.md)
export UQF_SOURCE_CRED_HDB_WIDE_BOOK=localhost:<hdb1's port>
uqs job backfill wide_markout_backfill --source-version v1 --from 2026-09-22T10:00 --to 2026-09-22T11:00
uqs job backfill nested_markout_backfill --source-version v1 --from 2026-09-22T10:00 --to 2026-09-22T11:00
UQF_WIDE_MARKOUT_STRICT=1 uqs job backfill wide_markout_backfill --source-version v1 --from 2026-09-22T10:00 --to 2026-09-22T11:00
```

Without a credential the worker runs on the fixture in `hdb_wide_book.q`.

  | Job                                                          | Kind     | Reads                                                | Writes               |
  | ---                                                          | ---      | ---                                                  | ---                  |
  | `wide_markout_backfill` (wide_markout_backfill1)             | backfill | the `hdb_wide_book` source (the HDB's `crypto_book`) | `wide_book_marks`    |
  | `nested_markout_backfill` (nested_markout_backfill1)         | backfill | the `hdb_wide_book` source (the HDB's `crypto_book`) | `nested_book_marks`  |
  | `book_marks_by_fill_backfill` (book_marks_by_fill_backfill1) | backfill | the `hdb_wide_book` source (the HDB's `crypto_book`) | `book_marks_by_fill` |

## What a run does

For each aligned hour:

1. **Widen** the hour's books, and the books just around it, to one column per
   level. The number of levels is the deepest book's; a shallower book's missing
   levels are null. `.qpipe.transform.wide_markout.widen` does this for any
   table with the four list columns.
2. **Place synthetic fills**: one per `(sym, venue)` per minute, alternating buy
   and sell along the hour's grid. The side depends only on the minute, so a
   fill keeps its side (and its `fill_id` its markout) whichever other pairs the
   hour holds. A buy pays the level-0 ask and a sell receives the level-0 bid of
   the book in force, which must be at most 5 seconds old
   (`.qf.mkt.reference_max_age`), two-sided and not crossed. They are synthetic
   because the HDB has no real fill on a day that also has books.
3. **Mark each fill** at −500 ms (before the fill), 1s, 10s and 1m against the
   level-0 mid of the book in force then:
   `markout_bps = 1e4 * side * (ref_mid - price) / price`, positive when the
   market moved in the fill's favor.

The clock is the plant's `time` on both sides: `crypto_book.source_time` is null
for Binance, and the fills are synthetic.

## When no market data is found

A markout is never dropped and never borrowed from another book. It is published
with a null `markout_bps` and a `status`:

  | status      | meaning                                                                                               |
  | ---         | ---                                                                                                   |
  | `ok`        | the markout is there                                                                                  |
  | `unpriced`  | the minute had no fresh, two-sided, uncrossed book, so there is no fill: price and reference are null |
  | `stale`     | the newest book at the horizon is more than 5 seconds old, or there is none (a null `ref_time`)       |
  | `one_sided` | the book at the horizon has no level-0 bid or ask                                                     |
  | `crossed`   | the book at the horizon has its level-0 bid above its ask, so its mid is no price                     |

**Strict mode**: with `UQF_WIDE_MARKOUT_STRICT=1` in the worker's environment,
any row that is not `ok` fails the window's quality check. The window publishes
nothing, records no coverage (so the next run tries it again), and the failure
says how many markouts found no market data, by status, and names the first
fills and horizons:

```
strict mode: 360 markout(s) found no market data (unpriced 360); first: synth-binance_spot-BTC-USDT-2026.09.19D20:00:00.000000000 at 0D00:00:01.000000000 (unpriced), ...
```

From q, `.qpipe.transform.wide_markout.require_market_data rows` signals the
same refusal on any batch.

A window is not run until the HDB holds books through its end plus the longest
horizon (`complete_through`), so a fill near the newest data is not reported as
missing market data that has simply not arrived yet. The newest book is read
from the newest partition that holds one (`.qetl.mapped.newest_stamp`), capped
at the midnight before that partition's day (`.qetl.mapped.held_cap`): a book
stamped before the newest can still be in the next date's partition. A window's
books are selected one partition at a time by date alone, so neither read grows
with the history the HDB holds.

## Tested

`test_wide_markout.q`: the widening against the nested lists, the markouts
against values worked by hand, every status, strict mode's exact message, the
source's query, and the worker over the fixture's hour in both modes. Run with
`uv run python scripts/dev/bundle_suite.py sidecars/wide_markout`.
