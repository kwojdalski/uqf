/ hdb_ended_orders.q - the orders that ended, from the HDB's order_lifecycle (.qpipe.source.hdb_ended_orders, #3093).
/ .
/ The live order_latency_orders job builds each hour's bar in memory that dies with its process. This source is what
/ hdb_order_latency_orders_backfill reads instead: the HDB's `order_lifecycle`, only the rows of orders that ENDED
/ (the open rows measure nothing yet), and only the columns a latency needs.
/ .
/ The window is on the plant's `time`, the clock the live bars are cut on and the HDB is partitioned by: an order belongs to the
/ hour its ended row was received in, whether the live job published it or hdb_order_lifecycle_backfill wrote it (whose
/ `time` is the order's done_time).
/ .
/ Live: export UQF_SOURCE_CRED_HDB_ENDED_ORDERS=localhost:<hdb1's port> in the shell `uqs job backfill` runs from.
/ Without it, the fixture below is used.

\d .

.qpipe.source.hdb_ended_orders.source_name:`hdb_ended_orders

/ The receipt time, the order's identity and the three stamps the metrics are measured between.
.qpipe.source.hdb_ended_orders.columns:`time`venue`cl_ord_id`final_status`created_time`ack_time`first_fill_time
.qpipe.source.hdb_ended_orders.types:"psCsppp"

/ The column the window is taken on.
.qpipe.source.hdb_ended_orders.time_column:`time

/ An order has one ended row: its (venue; first ClOrdID) names it, as the lifecycle's own key does.
.qpipe.source.hdb_ended_orders.row_key:`venue`cl_ord_id`final_status`time

/ The plant's stamps are UTC.
.qpipe.source.hdb_ended_orders.tz:`UTC

/ The window's ended orders, from the HDB. Parameterised, half-open on time; the date partition is constrained first.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the ended orders' stamps, by time
.qpipe.source.hdb_ended_orders.query:{[h;range_from;range_to]
    .qetl.source.ipc_span[h;{[from_ts;to_ts;span;prune]
        ds:prune[`order_lifecycle;`time;from_ts;to_ts;span];
        `time xasc select time, venue, cl_ord_id, final_status, created_time, ack_time, first_fill_time from `order_lifecycle
            where date in ds, time>=from_ts, time<to_ts, not final_status=`open
      };range_from;range_to]}

/ The fixture's orders, the worked example of order_latency_orders.q without its open row (the source does not return one):
/ a filled order, one canceled unfilled, one rejected before an ack, and one acknowledged before it was created.
/ @return the ended orders' stamps on 2026.10.09
/ @eg count .qpipe.source.hdb_ended_orders.fixture[]  ->  4
.qpipe.source.hdb_ended_orders.fixture:{[]
    ([] time:4#2026.10.09D10:30:00; venue:4#`xsim; cl_ord_id:("O1";"O2";"O3";"O5");
        final_status:`filled`canceled`rejected`filled;
        created_time:2026.10.09D10:00:00.000 2026.10.09D10:00:00.000 2026.10.09D10:00:00.000 2026.10.09D10:00:00.010;
        ack_time:(2026.10.09D10:00:00.002;2026.10.09D10:00:00.004;0Np;2026.10.09D10:00:00.005);
        first_fill_time:(2026.10.09D10:00:00.052;0Np;0Np;2026.10.09D10:00:00.105))}

.qetl.source.define[.qpipe.source.hdb_ended_orders.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz!
    (.qpipe.source.hdb_ended_orders.source_name;`order_lifecycle;.qpipe.source.hdb_ended_orders.time_column;.qpipe.source.hdb_ended_orders.row_key;.qpipe.source.hdb_ended_orders.columns;.qpipe.source.hdb_ended_orders.types;.qpipe.source.hdb_ended_orders.query;.qpipe.source.hdb_ended_orders.fixture;.qpipe.source.hdb_ended_orders.tz)];

\d .
