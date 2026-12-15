/ hdb_order_stamps.q - the stamps of the order events the plant recorded, from the HDB (.qpipe.source.hdb_order_stamps, #3093).
/ .
/ The live order_latency_events job builds each hour's latency bar in memory that dies with its process: an hour it was
/ down for has no bar. This source is what hdb_order_latency_events_backfill reads instead - the HDB's `order_events`,
/ but only the columns a latency needs: the plant's `time` (the window), `receipt_time` (what the latency is measured to,
/ #3472) and the two stamps it is measured from.
/ .
/ The window is on the plant's `time`, the clock the live bars are cut on and the one the HDB is partitioned by,
/ so the twin's bars equal the live job's. A stack that rolls away from UTC midnight files a report under a neighboring
/ date (#2193), so the query reads only the dates the window can be filed under, through that calendar (.qetl.io.partition_span, skew 0D: the filter is the partition column), and cuts the window exactly on `time` (#3519).
/ .
/ Live: export UQF_SOURCE_CRED_HDB_ORDER_STAMPS=localhost:<hdb1's port> in the shell `uqs job backfill` runs from.
/ Without it, the fixture below is used.

\d .

.qpipe.source.hdb_order_stamps.source_name:`hdb_order_stamps

/ The receipt time, the venue stamps, and the coordinates that name a report (one Kafka record).
.qpipe.source.hdb_order_stamps.columns:`time`receipt_time`source_time`sending_time`venue`topic`partition`offset`exec_id
.qpipe.source.hdb_order_stamps.types:"ppppssjjC"

/ The column the window is taken on.
.qpipe.source.hdb_order_stamps.time_column:`time

/ A report is one Kafka record, as in hdb_order_events.
.qpipe.source.hdb_order_stamps.row_key:`topic`partition`offset`exec_id

/ The plant's stamps are UTC.
.qpipe.source.hdb_order_stamps.tz:`UTC

/ The window's reports, from the HDB. Parameterised, half-open on time; the table is date-partitioned on that same time, so
/ the partition is constrained to the window's dates first.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the reports' stamps, by time
.qpipe.source.hdb_order_stamps.query:{[h;range_from;range_to]
    .qetl.source.ipc_span[h;{[from_ts;to_ts;span]
        `time xasc select time, receipt_time, source_time, sending_time, venue, topic, partition, offset, exec_id from `order_events
            where date within span, time>=from_ts, time<to_ts
      };range_from;range_to;0D]}

/ The fixture's reports, the worked example of order_latency_events.q: three reports of xsim in the 10:00 hour, one
/ with no SendingTime and one stamped after it was received.
/ @return order_events' stamps on 2026.10.09
/ @eg count .qpipe.source.hdb_order_stamps.fixture[]  ->  3
.qpipe.source.hdb_order_stamps.fixture:{[]
    ([] time:2026.10.09D10:00:00.010 2026.10.09D10:00:00.020 2026.10.09D10:00:00.030;
        receipt_time:2026.10.09D10:00:00.010 2026.10.09D10:00:00.020 2026.10.09D10:00:00.030;
        source_time:2026.10.09D10:00:00.000 2026.10.09D10:00:00.017 2026.10.09D10:00:00.040;
        sending_time:(2026.10.09D10:00:00.005;0Np;2026.10.09D10:00:00.026);
        venue:3#`xsim; topic:3#`uqf.dropcopy.synthetic; partition:3#0j; offset:0 1 2j; exec_id:("X1";"X2";"X3"))}

.qetl.source.define[.qpipe.source.hdb_order_stamps.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz!
    (.qpipe.source.hdb_order_stamps.source_name;`order_events;.qpipe.source.hdb_order_stamps.time_column;.qpipe.source.hdb_order_stamps.row_key;.qpipe.source.hdb_order_stamps.columns;.qpipe.source.hdb_order_stamps.types;.qpipe.source.hdb_order_stamps.query;.qpipe.source.hdb_order_stamps.fixture;.qpipe.source.hdb_order_stamps.tz)];

\d .
