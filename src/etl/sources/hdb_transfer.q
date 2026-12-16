/ hdb_transfer.q - trades read from a kdb+ HDB on this machine (.qpipe.source.hdb_transfer).
/ .
/ The source half of the HDB-to-HDB example: a date-partitioned `trades`
/ table in another kdb+ database, read straight from its files by the
/ `local` transport - no q process serving it. The worker
/ (hdb_transfer_backfill) adds each trade's notional and writes the rows to
/ trades_copy. scripts/examples/hdb_transfer_example.q builds a source HDB
/ and runs the whole thing end to end; docs/scaffolding/hdb-transfer.md
/ walks through it.

\d .

.qpipe.source.hdb_transfer.source_name:`hdb_transfer

/ The columns this adapter READS - not everything the source has. Declaring
/ one the worker never touches means an upstream change to an unused column
/ breaks the run.
.qpipe.source.hdb_transfer.columns:`time`trade_id`sym`price`size`side
.qpipe.source.hdb_transfer.types:"pjsfjj"  / side is long: buy 1, sell -1 (#3088)


/ The column the window is taken on.
.qpipe.source.hdb_transfer.time_column:`time

/ What identifies a row uniquely. Only correct if the source guarantees it:
/ a source that reuses ids after a purge silently merges unrelated rows.
/ The source's trade ids are unique across the whole table.
.qpipe.source.hdb_transfer.row_key:`trade_id

/ A claim, not a default. An unstated zone is the shape of the bug - every
/ later reader assumes UTC while the source hands over local wall-clock time.
.qpipe.source.hdb_transfer.tz:`UTC

.qpipe.source.hdb_transfer.transport:`local

/ What UQF_SOURCE_CRED_HDB_TRANSFER looks like: the source HDB's root
/ directory, the one holding the sym file and the date partitions.
.qpipe.source.hdb_transfer.credential_example:"/data/source_hdb"

/ `h` is the HDB directory, read from its files with no process in between.
/ Send the query with .qetl.source.local[h;{[read;from_ts;to_ts] ...};range_from;range_to]:
/ read[`table`columns`time!(...);from_ts;to_ts] returns the rows of [from_ts;to_ts)
/ on the `time` column, only the columns named, symbols decoded against the
/ HDB's own sym file - mapped, so only those rows are copied, and read under
/ a read claim on each partition (source_local_hdb.q).
/ .
/ Half-open [range_from;range_to) - a DIFFERENT rule: >= on the lower
/ bound and < on the upper, so a boundary row is published exactly once.
.qpipe.source.hdb_transfer.query:{[h;range_from;range_to]
    / The source HDB spells a side buy/sell; it becomes the library's +1/-1 here, at ingest (#3088).
    @[;`side;.qetl.coerce.to_side[`hdb_transfer]] .qetl.source.local[h;{[read;from_ts;to_ts]
        / the declared columns, without the partition's date
        (`time`trade_id`sym`price`size`side)#read[`table`columns`time!(`trades;`time`trade_id`sym`price`size`side;`time);from_ts;to_ts]};
        range_from;range_to]}

/ How far the source HDB vouches for its trades: through its newest date
/ partition. A date it has not received yet is not "closed data" - claimed
/ empty, it would never be copied once it arrived (#2867).
/ @param h the source HDB's root, as the local transport hands it over
/ @return the start of the day after the newest date holding trades
/ @throws error when no partition holds trades
.qpipe.source.hdb_transfer.complete_through:{[h] `timestamp$1+(.qetl.source.local_latest_part[h;`trades])`date}

/ Must satisfy the same contract as the live source, and be DETERMINISTIC:
/ a fixture that changes between runs makes a failing assertion impossible
/ to attribute. Used when no credential is configured - a stated demo path,
/ never a fallback for a failed connection.
/ .
.qpipe.source.hdb_transfer.fixture:{[]
    ([] time:2026.01.05D09:00 2026.01.05D09:30 2026.01.05D14:00 2026.01.06D10:15;
        trade_id:1 2 3 4;
        sym:`EURUSD`USDJPY`EURUSD`GBPUSD;
        price:1.0842 151.20 1.0851 1.2655;
        size:1000000 500000 250000 750000;
        side:1 -1 -1 1)}

/ The physical table, as the live check reads it: the source HDB spells a side buy/sell,
/ which `query` maps to the declared long (#3088).
.qpipe.source.hdb_transfer.raw:enlist[`trades]!enlist ([] time:`timestamp$(); trade_id:`long$(); sym:`symbol$(); price:`float$(); size:`long$(); side:`symbol$())

/ Register on load, so the declaration and the implementation cannot drift.
.qetl.source.define[.qpipe.source.hdb_transfer.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport`credential_example`complete_through`raw!
    (.qpipe.source.hdb_transfer.source_name;`trades;.qpipe.source.hdb_transfer.time_column;.qpipe.source.hdb_transfer.row_key;.qpipe.source.hdb_transfer.columns;.qpipe.source.hdb_transfer.types;.qpipe.source.hdb_transfer.query;.qpipe.source.hdb_transfer.fixture;.qpipe.source.hdb_transfer.tz;.qpipe.source.hdb_transfer.transport;.qpipe.source.hdb_transfer.credential_example;.qpipe.source.hdb_transfer.complete_through;.qpipe.source.hdb_transfer.raw)];

\d .
