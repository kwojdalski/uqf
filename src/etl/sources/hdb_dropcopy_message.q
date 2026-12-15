/ hdb_dropcopy_message.q - the drop-copy records the plant recorded, from the HDB (.qpipe.source.hdb_dropcopy_message, #3091).
/ .
/ The live decoder (dropcopy_decoder1) reads each record off kafka_message as it arrives and publishes
/ order_events. A record that arrived while it was down, or that a later change to the dialect would
/ now read differently, has no order_events row. This source is what hdb_order_events_backfill reads
/ instead: the HDB's `kafka_message`, the raw envelope end of day saved, the FIX message exactly as
/ received. The worker decodes it with the SAME decoder the live job does.
/ .
/ The window is on `time`, the plant's receipt stamp the HDB is partitioned and sorted by, so the
/ partition is constrained first: the dates the window touches, no more. The query asks only for
/ the topics dropcopy_decoder claims (.qetl.kafka.topic.claims: the generated plan's claims and
/ this process's own declarations - a site's own venue topic too, whatever it is named, #3199),
/ read without loading the decoder job, so a source check stays job-free; the worker keeps those.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_DROPCOPY_MESSAGE=localhost:<hdb1's port> in the shell
/ `uqs job backfill` runs from. Without it, the fixture below is used.

\d .

.qpipe.source.hdb_dropcopy_message.source_name:`hdb_dropcopy_message

/ What the decoder reads: the coordinates, the broker's time and the message. The key is not read.
.qpipe.source.hdb_dropcopy_message.columns:`time`topic`partition`offset`broker_time`payload
.qpipe.source.hdb_dropcopy_message.types:"psjjpC"

/ The column the window is taken on.
.qpipe.source.hdb_dropcopy_message.time_column:`time

/ A Kafka record's coordinates; the broker's time tells a restarted partition's record from the one it shares an offset with.
.qpipe.source.hdb_dropcopy_message.row_key:`topic`partition`offset`broker_time

/ .u.upd stamps `time` in UTC.
.qpipe.source.hdb_dropcopy_message.tz:`UTC

/ The topics dropcopy_decoder claims, from the topic registry and the generated plan - not from the job.
/ @return a symbol vector
/ @eg `uqf.dropcopy.synthetic in .qpipe.source.hdb_dropcopy_message.topics[]  ->  1b
.qpipe.source.hdb_dropcopy_message.topics:{[] c:.qetl.kafka.topic.claims[]; where c=`dropcopy_decoder}

/ The window's drop-copy records, from the HDB: the records of the topics the decoder claims.
/ Parameterised, half-open on `time`.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the records, by time
.qpipe.source.hdb_dropcopy_message.query:{[h;range_from;range_to]
    owned:.qpipe.source.hdb_dropcopy_message.topics[];
    .qetl.source.ipc_call[h;{[from_ts;to_ts;owned;span;prune]
        ds:prune[`kafka_message;`time;from_ts;to_ts;span];
        `time xasc select time, topic, partition, offset, broker_time, payload from `kafka_message
            where date in ds, time>=from_ts, time<to_ts, topic in owned
      };(range_from;range_to;owned;.qetl.io.partition_span[range_from;range_to];.qetl.io.hdb_dates)]}

/ The fixture's records on 2026.10.09: a new order and its fill (the fill delivered twice), a rejected
/ order, a record that is not a FIX message, and a record of a topic the decoder does not own.
/ @return the records as the HDB holds them
/ @eg count .qpipe.source.hdb_dropcopy_message.fixture[]  ->  6
.qpipe.source.hdb_dropcopy_message.fixture:{[]
    base:`venue`sym`order_id`cl_ord_id`parent_id`side`order_qty`price!(`xsim;`BTC;"V1";"C1";"P1";1j;0.5;62000f);
    new:base,`source_time`sending_time`exec_id`exec_type`ord_status`cum_qty`leaves_qty!(2026.10.09D10:00:00.100000000;2026.10.09D10:00:00.101000000;"E1";`new;`new;0f;0.5);
    fill:base,`source_time`sending_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty`leaves_qty`avg_px!(2026.10.09D10:00:00.400000000;2026.10.09D10:00:00.401000000;"E2";`fill;`filled;0.5;62000f;0.5;0f;62000f);
    rej:`venue`sym`order_id`cl_ord_id`parent_id`side`order_qty`price`source_time`sending_time`exec_id`exec_type`ord_status`text!(`xsim;`ETH;"V2";"C2";"P1";1j;2f;3000f;2026.10.09D10:00:00.700000000;2026.10.09D10:00:00.701000000;"E3";`rejected;`rejected;"price outside the band");
    m:{.qetl.fix.encode[`fix;"|";x]} each (new;fill;fill;rej);
    bt:2026.10.09D10:00:00.101000000 2026.10.09D10:00:00.401000000 2026.10.09D10:00:00.401000000 2026.10.09D10:00:00.701000000;
    good:([] time:bt+0D00:00:00.002; topic:4#`uqf.dropcopy.synthetic; partition:4#0j; offset:0 1 1 2j; broker_time:bt; payload:m);
    good,([] time:2026.10.09D10:00:01.002000000 2026.10.09D10:00:02.002000000; topic:`uqf.dropcopy.synthetic`uqf.dropcopy.other; partition:0 0j; offset:3 0j;
        broker_time:2026.10.09D10:00:01.000000000 2026.10.09D10:00:02.000000000; payload:("not a fix message";m 0))}

/ Register on load, so the declaration and the implementation cannot drift.
.qetl.source.define[.qpipe.source.hdb_dropcopy_message.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz!
    (.qpipe.source.hdb_dropcopy_message.source_name;`kafka_message;.qpipe.source.hdb_dropcopy_message.time_column;.qpipe.source.hdb_dropcopy_message.row_key;.qpipe.source.hdb_dropcopy_message.columns;.qpipe.source.hdb_dropcopy_message.types;.qpipe.source.hdb_dropcopy_message.query;.qpipe.source.hdb_dropcopy_message.fixture;.qpipe.source.hdb_dropcopy_message.tz)];

\d .
