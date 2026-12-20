/ hdb_order_events.q - the order events the plant recorded, from the HDB (.qpipe.source.hdb_order_events, #3092).
/ .
/ The live order_lifecycle job holds each order's story in memory that a restart rebuilds from the
/ day's log: an hour it was down for has no rows, and a change to the state machine's rules does not
/ reach what it published before. This source is what hdb_order_lifecycle_backfill reads instead - the
/ HDB's `order_events` - and the worker runs it through the SAME machine
/ (src/etl/transforms/order_lifecycle.q).
/ .
/ Two inputs, because an order's story starts before the window that ends it:
/ .
/   `order_events         the window's reports, [range_from; range_to) on `time`, the plant's stamp: the
/                         live job ends its day when the plant does, so a report the venue stamped
/                         before midnight that reached the plant after it is the next day's, there as
/                         here - the primary input, which owns the window
/   `order_events_before  the reports of the days before it, so an order that opened earlier is
/                         known when its fill arrives - a supporting input: context, never cut to the window
/ .
/ The reach is `reach`: an order still working longer than that before the window is not known to
/ the twin, and its later reports are recorded as unknown_order violations.
/ .
/ The window is on the plant's `time`, the column the HDB is partitioned by, so the query reads the
/ window's dates and no other.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_ORDER_EVENTS=localhost:<hdb1's port> in the shell `uqs job backfill`
/ runs from. Without it, the fixture below is used.

\d .

.qpipe.source.hdb_order_events.source_name:`hdb_order_events

/ What the machine reads, and the coordinates that order two reports sent at the same instant.
.qpipe.source.hdb_order_events.columns:`time`source_time`topic`partition`offset`venue`sym`order_id`cl_ord_id`orig_cl_ord_id`parent_id`exec_id`exec_type`ord_status`side`order_qty`price`last_qty`last_px`cum_qty`avg_px`text
.qpipe.source.hdb_order_events.types:"ppsjjssCCCCCssjffffffC"

/ The column the window is taken on: the plant's stamp, which cuts the live job's days.
.qpipe.source.hdb_order_events.time_column:`time

/ A report is one Kafka record: its coordinates and its exec_id name it. broker_time, which tells a restarted partition's records apart in
/ hdb_dropcopy_message's key, is not a column read here; the exec_id, the venue's own id of the report, does that work (#3264).
.qpipe.source.hdb_order_events.row_key:`topic`partition`offset`exec_id

/ The venue's stamps are UTC.
.qpipe.source.hdb_order_events.tz:`UTC

/ The supporting input: the reports of the days before the window, read by the transform as `order_events_before`.
.qpipe.source.hdb_order_events.supporting:enlist[`order_events_before]!enlist .qetl.plant.columns[`order_events;.qpipe.source.hdb_order_events.columns]

/ How far before a window its reports are read: the longest an order may work and still be known.
/ @return a timespan
/ @eg .qpipe.source.hdb_order_events.reach[]  ->  7D
.qpipe.source.hdb_order_events.reach:{[] 7D}

/ The window's reports, and the reach's worth before it. The tables are date-partitioned on `time`, so the
/ partition is constrained first.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `order_events`order_events_before!(the window's reports; the reports before it)
.qpipe.source.hdb_order_events.query:{[h;range_from;range_to]
    f:{[from_ts;to_ts;span;prune]
        ds:prune[`order_events;`time;from_ts;to_ts;span];
        `time xasc select time, source_time, topic, partition, offset, venue, sym, order_id, cl_ord_id, orig_cl_ord_id, parent_id, exec_id, exec_type, ord_status, side, order_qty, price, last_qty, last_px, cum_qty, avg_px, text from `order_events
            where date in ds, time>=from_ts, time<to_ts};
    `order_events`order_events_before!(.qetl.source.ipc_span[h;f;range_from;range_to];
        .qetl.source.ipc_span[h;f;range_from-.qpipe.source.hdb_order_events.reach[];range_from])}

/ One order's reports from a few steps: its constants, then (ms offset; ClOrdID; OrigClOrdID; ExecID; exec type; status; last qty; last px; cum qty; text) a step.
/ The plant stamps each report 3 ms after the venue did.
/ @param base dict of t0, venue, sym, order_id, parent_id, side, qty, px
/ @param steps a list of steps
/ @return order_events rows, in the columns this source declares
/ @private
.qpipe.source.hdb_order_events.order:{[base;steps]
    n:count steps;
    st:base[`t0]+`timespan$(1000000*steps[;0]);
    ([] time:st+0D00:00:00.003; source_time:st; topic:n#`uqf.dropcopy.synthetic; partition:n#0j; offset:n#0j;
        venue:n#base`venue; sym:n#base`sym; order_id:n#enlist base`order_id; cl_ord_id:steps[;1]; orig_cl_ord_id:steps[;2]; parent_id:n#enlist base`parent_id;
        exec_id:steps[;3]; exec_type:steps[;4]; ord_status:steps[;5]; side:n#base`side; order_qty:n#base`qty; price:n#base`px;
        last_qty:steps[;6]; last_px:steps[;7]; cum_qty:steps[;8]; avg_px:n#0n; text:steps[;9])}

/ The fixture: six orders, all on xsim, over 2026.10.08 and 2026.10.09. A fills fully, B
/ part-fills then is canceled, C is replaced (C1 to C2) then fills under C2, D is rejected, E opens on the
/ 8th and part-fills on the 9th, and F opens on the 9th; E and F are still working when the 9th ends.
/ @return `order_events`order_events_before!(the 9th's reports; the 8th's)
/ @eg count .qpipe.source.hdb_order_events.fixture[]`order_events  ->  12
.qpipe.source.hdb_order_events.fixture:{[]
    b:{[t0;order_id;parent_id;sym;side;qty;px] `t0`venue`sym`order_id`parent_id`side`qty`px!(t0;`xsim;sym;order_id;parent_id;side;qty;px)};
    a:.qpipe.source.hdb_order_events.order[b[2026.10.09D09:00:00;"VA";"P1";`BTC;1j;1f;62000f]](
        (0;"CA";"";"A1";`new;`new;0n;0n;0f;"");(40;"CA";"";"A2";`partial_fill;`partially_filled;0.4;62000f;0.4;"");(90;"CA";"";"A3";`fill;`filled;0.6;62000f;1f;""));
    bb:.qpipe.source.hdb_order_events.order[b[2026.10.09D09:10:00;"VB";"P1";`BTC;1j;1f;62000f]](
        (0;"CB";"";"B1";`new;`new;0n;0n;0f;"");(50;"CB";"";"B2";`partial_fill;`partially_filled;0.5;62000f;0.5;"");(200;"CB";"";"B3";`canceled;`canceled;0n;0n;0.5;""));
    c:.qpipe.source.hdb_order_events.order[b[2026.10.09D09:20:00;"VC";"P1";`BTC;1j;1f;62000f]](
        (0;"C1";"";"C1x";`new;`new;0n;0n;0f;"");(30;"C2";"C1";"C2x";`replaced;`replaced;0n;0n;0f;"");(90;"C2";"";"C3x";`fill;`filled;1f;62000.5;1f;""));
    d:.qpipe.source.hdb_order_events.order[b[2026.10.09D09:30:00;"VD";"P2";`ETH;-1j;2f;3000f]](
        enlist (0;"CD";"";"D1";`rejected;`rejected;0n;0n;0f;"price outside the band"));
    e:.qpipe.source.hdb_order_events.order[b[2026.10.08D23:00:00;"VE";"P2";`ETH;-1j;2f;3000f]](
        enlist (0;"CE";"";"E1";`new;`new;0n;0n;0f;""));
    e2:.qpipe.source.hdb_order_events.order[b[2026.10.09D09:40:00;"VE";"P2";`ETH;-1j;2f;3000f]](
        enlist (0;"CE";"";"E2";`partial_fill;`partially_filled;0.5;3000f;0.5;""));
    f:.qpipe.source.hdb_order_events.order[b[2026.10.09D09:50:00;"VF";"P2";`ETH;-1j;2f;3000f]](
        enlist (0;"CF";"";"F1";`new;`new;0n;0n;0f;""));
    w:`time xasc a,bb,c,d,e2,f;
    `order_events`order_events_before!(update offset:i from w;update offset:i from e)}

/ Register on load, so the declaration and the implementation cannot drift.
.qetl.source.define[.qpipe.source.hdb_order_events.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`read_margin!
    (.qpipe.source.hdb_order_events.source_name;`order_events;.qpipe.source.hdb_order_events.time_column;.qpipe.source.hdb_order_events.row_key;.qpipe.source.hdb_order_events.columns;.qpipe.source.hdb_order_events.types;.qpipe.source.hdb_order_events.query;.qpipe.source.hdb_order_events.fixture;.qpipe.source.hdb_order_events.tz;.qpipe.source.hdb_order_events.supporting;{[] .qpipe.source.hdb_order_events.reach[]})];

\d .
