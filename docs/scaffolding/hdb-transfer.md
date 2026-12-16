# Worked example: from one kdb+ database to another

A complete [backfill](backfill.md), from the scaffold to a filled database: a
job that reads trades out of one kdb+ HDB on this machine, adds each trade's
notional, and writes them into a second HDB. One script runs all of it, with no
TorQ and no running stack:

```bash
q scripts/examples/hdb_transfer_example.q          # from the repository root
q scripts/examples/hdb_transfer_example.q -keep    # keep both databases to look at
```

## What it does

1. **Builds a source database.** Three days of trades go into a directory under
   `build/`, which is gitignored and removed afterwards unless you pass `-keep`.
   The table is date-partitioned and splayed, and its symbols are enumerated
   against the database's own `sym` file, like any kdb+ HDB.
2. **Points the job at it.** For a `local` source, the credential *is* the HDB's
   directory, so the script sets `UQF_SOURCE_CRED_HDB_TRANSFER` to the source
   database's path. Where rows go is the runner's choice: the script installs
   `.qetl.io.hdb` on a second, empty directory, partitioned by the source's time
   column.
3. **Runs it three times:**
   - **the first two days:** both are written;
   - **the same range again:** nothing is fetched, because every window is
     already in the coverage ledger;
   - **all three days:** only the third day is fetched.
4. **Reads the destination back from disk** and checks it against the source row
   for row. It exits 1 on any difference, which is why the worked-examples test
   (`tests/qrun/test_worked_examples.py`) runs it.

```
== 3. run it
  first two days:        completed
  same range again:      idle  (every window already covered - nothing fetched)
  all three days:        completed  (only the third day was missing)
  ok    completed, then idle, then completed
  ok    rows written: 310 then 0 then 170 - the re-run wrote nothing, the last only the new day

== 4. read the destination back from disk
(trades and notional by date and quote currency: JPY for USDJPY, USD for the
 other three pairs - notional is in each pair's quote currency, so it is never
 summed across them)
  ok    every source trade arrived: 480
  ok    each row as the source holds it, its side as +1/-1
  ok    notional = price * size on every row
  ok    one partition per day in the destination
```

With `-keep`, the destination is an ordinary HDB: `q <its path>` loads it, and
`select count i by date from trades_copy` shows the three days.

## How the job was made

```bash
uqs job new hdb_transfer --kind backfill --transport local --outputs trades_copy \
    --schema 'trade_id:long,sym:symbol,price:float,size:long,side:long,notional:float'
```

That wrote the skeleton: a source, a worker, the `trades_copy` table in
`plant_tables.q`, a catalog entry and a failing test. The parts written by hand:

  | file                                                                                       | what was filled in                                                                                                                                                                                                                                                                     |
  | -------------------------------------------------------------------------------------      | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------                    |
  | [`src/etl/sources/hdb_transfer.q`](../../src/etl/sources/hdb_transfer.q)                   | the columns it reads (no `notional`: the worker adds it); `trade_id` as the row key; the query, which reads the window's partitions with `.qetl.source.local` and keeps `time>=from` and `time<to`; a deterministic fixture                                                            |
  | [`src/etl/workers/hdb_transfer_backfill.q`](../../src/etl/workers/hdb_transfer_backfill.q) | the transform `with_notional` (price × size, in the quote currency, so USDJPY's is in yen), with an example `.qetl.transform` runs; facts recording rows, pairs and notional per quote currency for each window                                                                        |
  | [`tests/q/test_hdb_transfer_backfill.q`](../../tests/q/test_hdb_transfer_backfill.q)       | the window's half-open edge, the declared shape, the transform and the facts                                                                                                                                                                                                           |

## Pointing it at a real database

- **On the stack.** Set the credential to your HDB's root directory, then run it
  like any backfill. The process writes into the stack's own HDB, exactly as
  `torq_backfill.q` does:

  ```bash
  export UQF_SOURCE_CRED_HDB_TRANSFER=/data/source_hdb
  uqs job backfill hdb_transfer_backfill --from 2026-01-05 --to 2026-01-08 --source-version v1 --wait
  ```

- **Without the stack.** `scripts/jobs/run_backfill.q` runs the same worker in
  one q process. Its `-hdb` flag names the destination directory, and
  `UQF_STATUS_DIR` the status directory that belongs with it:

  ```bash
  UQF_SOURCE_CRED_HDB_TRANSFER=/data/source_hdb UQF_STATUS_DIR=/data/destination_status \
      q scripts/jobs/run_backfill.q \
      -worker hdb_transfer_backfill -version v1 -from 2026.01.05D00:00 -to 2026.01.08D00:00 \
      -hdb /data/destination_hdb
  ```

  The status directory holds the coverage ledger, which says which windows this
  destination already holds; a run plans only what it lacks. Give each
  destination its own: with the stack's ledger, the command above would find the
  range the stack command filled already covered and copy nothing into
  `/data/destination_hdb`. `-hdb` without `UQF_STATUS_DIR` is refused for that
  reason. Without `-hdb` the rows stay in the process and are gone at exit, and
  the run records its coverage in a private directory it names, so it never
  answers for a real fill.

The source needs a `trades` table with `time`, `trade_id`, `sym`, `price`,
`size` and `side`. Change the query's `select`, the source's `columns`, and the
table in `plant_tables.q` together for a different shape. The source contract
refuses a mismatch by name.

## What the `local` transport reads, and when to use IPC instead

`local` is a lightweight reader for HDB files on this machine, for ad hoc
analysis, one-off transfers and bounded backfills. No process serves the files,
and nothing is loaded into the worker: the source's symbols are decoded against
the source HDB's own domain files, never the destination's.

- **Layouts.** Date partitions directly under the root, or across the segments a
  `par.txt` names (a segmented HDB), with the `sym` file at the root. A relative
  segment is taken from the root, as kdb+ does. A segment that is missing or
  unreadable fails at connect, naming it. An HDB partitioned by month, year or
  int is refused with a message that says so, rather than read as empty.
- **Columns.** ``read[`trades;from;to]`` reads every column of each partition.
  ``read[(`trades;`time`sym`price);from;to]`` reads only those.
  ``read[`table`columns`time!(`trades;`time`sym`price;`time);from;to]`` also
  keeps only the rows of `[from, to)` on `time`, and adding `syms` (with
  `sym_column`, `sym` by default) keeps only those symbols' rows. `date_skew`
  reads that many dates either side, for a window column on another clock than
  the partitions', and `finished` refuses a partition a writer appended to and
  has not sorted yet (for the stack's own HDB). A requested column the table
  lacks is refused by name.
- **Memory.** Column files are memory-mapped, and only the rows a read selects
  are copied out of them, with symbols decoded afterwards. A window column with
  `s#` on disk is binary-searched; without it, the reader passes over that one
  column. So a windowed read's memory is the window's rows, not the partition's.
  A compressed column is decompressed into the worker when it is mapped, and on
  PeachQ a nested column is read whole. Checking a source's schema
  (`validate_live`) reads the newest partition's `.d` file and one row.
- **Claims.** Each read takes a read claim on every partition it touches from
  the HDB's coordinator, so it waits for a writer of those partitions (end of
  day, a compression, a backfill) and never sees one half-written. The claim is
  given back before the read returns. The claims are recorded beside the HDB
  root, so its parent directory must be writable; `--no-lock` reads without.
- **Attributes.** What a read returns is decoded and razed, so `p#`, `s#` and
  `g#` from disk are not kept.

**When to prefer IPC.** If you query a large HDB repeatedly and selectively
(many narrow windows, filters the partition layout can't serve), run an HDB
process over it and use an `ipc` source. That process can apply the filters
itself and keep the data mapped between queries.
