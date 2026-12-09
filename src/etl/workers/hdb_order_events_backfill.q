/ hdb_order_events_backfill.q - rebuild order_events from the HDB's drop-copy records (.qpipe.job.hdb_order_events_backfill, #3091).
/ .
/ The bounded twin of the live dropcopy_decoder job. For each window, the hdb_dropcopy_message source reads
/ the HDB's kafka_message, this worker keeps the records of the topics the decoder claims, drops the
/ redeliveries, and decodes what is left with the decoder's own function (.qetl.kafka.process: the same
/ `fix` wire format, the same dialect, the same mapping), into the SAME `order_events` table. The target key is
/ (topic;partition;offset;broker_time), the coordinate the decoder drops redeliveries by: a producer that restarted
/ (a recreated topic, the synthetic source after a restart) numbers its offsets from 0 again, and only the broker's
/ time tells its records from the ones before. Writing a window the live job also decoded replaces those rows.
/ .
/ WHAT IT SHARES, AND SO CANNOT DRIFT FROM: the dialect, the decoder and the mapping. tests/q/test_hdb_order_events_backfill.q
/ feeds the live job and this worker the same records and requires the same rows.
/ .
/ WHERE IT DIFFERS, on purpose. A record it cannot decode is counted and logged by the decoder as always, but
/ it is not written to kafka_dead_letter here: that table is the live job's. The rows' `time` is the record's
/ receipt stamp on kafka_message, where the live job's is the plant's stamp of the decoded row a moment later.
/ `receipt_time` (#3472) is NOT where they differ: both set it from the same kafka_message `time` (.qetl.kafka.process), so the
/ same records give the same receipt_time, and the same order_latency, live and rebuilt. `time` stays as it was.

\d .

/ The rows a window of records becomes: the records of the topics the decoder claims - the source's own
/ set (.qpipe.source.hdb_dropcopy_message.topics) - once each, decoded. A record of a claimed topic whose
/ declaration this process did not load (a bundle's or site's topic, #3199) is refused, not dropped: the
/ decoder has no mapping for it, and dropping it would cover the window with its rows missing (#3341).
/ @param rows kafka_message rows: time, topic, partition, offset, broker_time, payload
/ @return order_events' columns, `time` the record's own
/ @throws error naming a claimed topic the window holds records of and this process has no declaration for
/ @eg count .qpipe.job.hdb_order_events_backfill.rebuild .qpipe.source.hdb_dropcopy_message.fixture[]  ->  3
.qpipe.job.hdb_order_events_backfill.rebuild:{[rows]
    shape:.qetl.plant.shape `order_events;
    claimed:.qpipe.source.hdb_dropcopy_message.topics[];
    lacking:(distinct (rows`topic) inter claimed) except .qpipe.job.dropcopy_decoder.topics[];
    if[count lacking;
        '"hdb_order_events_backfill: the window holds records of ",(", " sv string lacking),
            ", which dropcopy_decoder claims but this process has no declaration for - load the bundle or site file that declares the topic"];
    env:update msg_key:count[rows]#enlist "" from rows;  / `time` stays on it: process reads it as the receipt
    mine:.qetl.kafka.first_per_coordinate env where env[`topic] in claimed;
    if[0=count mine; :shape];
    r:.qetl.kafka.process mine;
    if[not `order_events in key r`out; :shape];
    stamp:`topic`partition`offset`broker_time xkey select topic, partition, offset, broker_time, time from mine;
    / receipt_time is already set by .qetl.kafka.process from the same `time`; `time` is the record's own here
    out:(r[`out]`order_events) lj stamp;
    `time xasc (cols shape) xcols out}

/ What a window wrote: how many rows its records became. The hook is handed the transformed rows only, so the records read are not
/ counted here - the run's rows_fetched says how many there were (#3264).
/ @param batch the transformed rows
/ @return a dict of facts: rows, or the empty window
/ @eg .qpipe.job.hdb_order_events_backfill.facts .qpipe.job.hdb_order_events_backfill.rebuild .qpipe.source.hdb_dropcopy_message.fixture[]  ->  (enlist `rows)!enlist 3
.qpipe.job.hdb_order_events_backfill.facts:{[batch]
    if[0=count batch; :(enlist `window)!enlist "empty window"];
    (enlist `rows)!enlist count batch}

\d .

/ The same rows as the live decoder's example: a new order, its fill, a rejected order. The fill's redelivery, the
/ record that is not FIX and the record of another topic add no row.
.qetl.transform.define[`hdb_order_events_rebuild;`inputs`output`fn`examples!(
    enlist[`kafka_message]!enlist .qetl.plant.columns[`kafka_message;`time`topic`partition`offset`broker_time`payload];
    .qetl.plant.shape `order_events;
    .qpipe.job.hdb_order_events_backfill.rebuild;
    enlist `inputs`expected!(
        enlist[`kafka_message]!enlist .qpipe.source.hdb_dropcopy_message.fixture[];
        ([] time:2026.10.09D10:00:00.103000000 2026.10.09D10:00:00.403000000 2026.10.09D10:00:00.703000000;
            source_time:2026.10.09D10:00:00.100000000 2026.10.09D10:00:00.400000000 2026.10.09D10:00:00.700000000;
            sending_time:2026.10.09D10:00:00.101000000 2026.10.09D10:00:00.401000000 2026.10.09D10:00:00.701000000;
            venue:3#`xsim; sym:`BTC`BTC`ETH; order_id:("V1";"V1";"V2"); cl_ord_id:("C1";"C1";"C2"); orig_cl_ord_id:("";"";""); parent_id:("P1";"P1";"P1");
            exec_id:("E1";"E2";"E3"); exec_type:`new`fill`rejected; ord_status:`new`filled`rejected; side:3#1j;
            order_qty:0.5 0.5 2f; price:62000 62000 3000f; last_qty:0n 0.5 0n; last_px:0n 62000 0n; cum_qty:0 0.5 0n; leaves_qty:0.5 0 0n; avg_px:0n 62000 0n;
            fee:3#0n; fee_ccy:3#`; text:("";"";"price outside the band");
            topic:3#`uqf.dropcopy.synthetic; partition:3#0j; offset:0 1 2j;
            broker_time:2026.10.09D10:00:00.101000000 2026.10.09D10:00:00.401000000 2026.10.09D10:00:00.701000000;
            receipt_time:2026.10.09D10:00:00.103000000 2026.10.09D10:00:00.403000000 2026.10.09D10:00:00.703000000)))];

/ `twin_of` names the live job this worker repairs; its dataset is order_events, keyed (topic, partition, offset, broker_time).
.qetl.job.bounded.define[`hdb_order_events_backfill;
    `source`outputs`width`transform`facts`twin_of`procname`note`target_key!
        (`hdb_dropcopy_message;enlist `order_events;1D;`hdb_order_events_rebuild;.qpipe.job.hdb_order_events_backfill.facts;`dropcopy_decoder;
         `hdb_order_events_backfill1;
         "bounded: rebuilds order_events from the HDB's kafka_message with the decoder dropcopy_decoder1 applies live: the same FIX dialect and mapping";
         `topic`partition`offset`broker_time)];
