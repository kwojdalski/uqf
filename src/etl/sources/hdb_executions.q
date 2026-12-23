/ hdb_executions.q - the fills the executions job published, from the local HDB (.qpipe.source.hdb_executions).
/ .
/ The live bars job (src/etl/streaming/exec_bars.q) builds bars from fills as
/ they stream past, in memory that dies with its process: a minute it was down
/ for has no bar. This source is what hdb_exec_bars_backfill reads instead -
/ the HDB's `executions`, which end of day saved - and the worker aggregates
/ them with the transform the live job applies.
/ .
/ The window is on source_time, the clock the live bars are cut on, not the
/ plant's `time` the HDB is partitioned and sorted by. A fill is stamped at the
/ plant after the source stamped it, so a fill just before midnight can sit in
/ the next date's partition: the query reads the dates the window maps to through the calendar in force, and a neighbor
/ partition only when its own range of the filter column reaches into the window (.qetl.io.partition_span, .qetl.io.hdb_dates): a lag of
/ either sign up to a day is found without being assumed, one beyond a day is missed, as the old blanket day missed it.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_EXECUTIONS=localhost:<hdb1's port> in the
/ shell `uqs job backfill` runs from. Without it, the fixture below is used.

\d .

.qpipe.source.hdb_executions.source_name:`hdb_executions

.qpipe.source.hdb_executions.columns:`source_time`sym`venue`fill_id`size`price
.qpipe.source.hdb_executions.types:"pssCff"

.qpipe.source.hdb_executions.time_column:`source_time

/ The table carries a fill id only where the venue gave one, so two fills of a
/ sym at one instant share this key; the worker writes by its own target_key.
.qpipe.source.hdb_executions.row_key:`sym`source_time

/ .u.upd stamps `time` in UTC, and the source's own stamps are UTC.
.qpipe.source.hdb_executions.tz:`UTC

/ The window's fills, from the HDB. Parameterised, half-open on source_time;
/ the table is date-partitioned, so the partition is constrained first, only the
/ dates the window can be filed under, for the reason in the header.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the fills, by source_time
.qpipe.source.hdb_executions.query:{[h;range_from;range_to]
    .qetl.source.ipc_span[h;{[from_ts;to_ts;span;prune]
        ds:prune[`executions;`source_time;from_ts;to_ts;span];
        `source_time xasc select source_time, sym, venue, fill_id, size, price from `executions
            where date in ds, source_time>=from_ts, source_time<to_ts
      };range_from;range_to]}

/ The instant through which the HDB holds the fills: the newest source stamp, capped by the newest partition's date (.qetl.mapped.held_cap,
/ #3342) - a row stamped before it can still be in the next date's partition, so a window past it is not claimed yet. -0Wp when the HDB holds none.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the fills are present
/ @eg .qpipe.source.hdb_executions.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:25.000000000
.qpipe.source.hdb_executions.complete_through:{[h]
    .qetl.source.ipc_call[h;{[a] f:@[value;".qetl.mapped.newest_stamp";{[e] '"complete_through: the HDB process has no uqf tree loaded (.qetl.mapped.newest_stamp is undefined) - load src/etl/core/mapped_books.q there"}]; f[a;`source_time]};enlist `executions]}

/ The fixture's fills, which are the bars example of exec_bars.q: EURUSD in
/ two minutes (one fill exactly on the boundary) and one USDJPY fill.
/ @return fills on 2026.10.09
/ @eg count .qpipe.source.hdb_executions.fixture[]  ->  5
.qpipe.source.hdb_executions.fixture:{[]
    ([] source_time:2026.10.09D10:00:05 2026.10.09D10:00:50 2026.10.09D10:00:20 2026.10.09D10:01:00 2026.10.09D10:00:30;
        sym:`EURUSD`EURUSD`EURUSD`EURUSD`USDJPY;
        venue:5#`fx;
        fill_id:("fx1";"fx2";"fx3";"fx4";"fx5");
        size:1e6 3e6 2e6 1e6 5e5;
        price:1.10 1.12 1.11 1.20 150.0)}

.qetl.source.define[.qpipe.source.hdb_executions.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`complete_through!
    (.qpipe.source.hdb_executions.source_name;`executions;.qpipe.source.hdb_executions.time_column;.qpipe.source.hdb_executions.row_key;.qpipe.source.hdb_executions.columns;.qpipe.source.hdb_executions.types;.qpipe.source.hdb_executions.query;.qpipe.source.hdb_executions.fixture;.qpipe.source.hdb_executions.tz;.qpipe.source.hdb_executions.complete_through)];

\d .
