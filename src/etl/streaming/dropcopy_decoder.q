/ dropcopy_decoder.q - FIX drop-copy records into `order_events` (.qpipe.job.dropcopy_decoder, #3091).
/ .
/ Reads `kafka_message`, where every drop-copy record arrives the same way whether it came from a
/ Kafka topic (kafka_feed1), a log file being tailed (dropcopy_file_feed1) or the synthetic crypto
/ source (dropcopy_synth1): an envelope of topic, partition, offset, broker time and the FIX message
/ as received. This job decodes each ExecutionReport (35=8) of the topics it owns into one
/ `order_events` row, and sends what it cannot decode to `kafka_dead_letter`.
/ .
/ WHY THE EXISTING KAFKA INGEST, AND NOT A DECODER OF ITS OWN. The ingest already answers the
/ questions a drop copy has: a record is judged against its (topic;partition;offset), a
/ redelivery is dropped, a restart rebuilds its marks from what it published, and a record
/ it cannot read is on record as a dead letter rather than gone. All this job adds is what
/ the payload MEANS: the `fix` wire format (core/fix_dialect.q), which reads tag=value text
/ through the dialect's declared tag map, and the one mapping below.
/ .
/ A FILE AND A SYNTHETIC SOURCE ARE TOPICS TOO. Their line or sequence number is the offset, so a
/ lost line is a gap in one partition's offsets - the "no gaps" check order_events can be held to -
/ and the same decoder, dead letters and HDB twin (hdb_order_events_backfill1) serve all three.
/ .
/ A MALFORMED MESSAGE does not stop the feed. A bad checksum, a bad length, a missing required tag
/ or an unknown ExecType is counted (.qetl.fix.counts), logged once with its name, dead-lettered with
/ reason `malformed` and the refusal as its detail, and the next record is read.
/ .
/ Does not start with the stack: it would hold a plant connection to decode nothing until a producer
/ runs. Start it with one.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1). That is the DECODED row's stamp; `receipt_time` carries the
/ kafka_message record's own `time`, our receipt of the raw record, so a decoder's delay never reaches order_latency (#3472).

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant (the runner) or a recorder (a test).
.qpipe.job.dropcopy_decoder.publish:.qetl.job.stream.unwired `dropcopy_decoder;

/ marks, held and done, as .qetl.kafka.decoder keeps them.
.qetl.kafka.decoder.init `dropcopy_decoder;

/ The columns the payload fills: order_events' own, without the plant's stamp, the record's provenance and its receipt (.qetl.kafka.process sets that from the record's `time`, #3472).
.qpipe.transform.dropcopy_fix_map.fields:(cols .qetl.plant.published `order_events) except `time,.qetl.kafka.receipt,.qetl.kafka.coordinates

/ The record as the decoder hands it over: coordinates, then the payload's fields.
.qpipe.transform.dropcopy_fix_map.message:(.qetl.plant.columns[`order_events;.qetl.kafka.coordinates]),'.qetl.plant.columns[`order_events;.qpipe.transform.dropcopy_fix_map.fields]

/ The mapping: each record is one row. The decoder has already read the FIX message through the dialect, so there is nothing left to refuse.
/ @param m the decoded records
/ @return message_index, then order_events' payload columns
/ @eg cols .qpipe.transform.dropcopy_fix_map.map .qpipe.transform.dropcopy_fix_map.message
.qpipe.transform.dropcopy_fix_map.map:{[m]
    (`message_index,.qpipe.transform.dropcopy_fix_map.fields)#update message_index:`long$i from m}

/ A new order and its first fill, as the decoder reads them from the default dialect.
.qetl.transform.define[`dropcopy_fix_map;`inputs`output`fn`examples!(
    enlist[`message]!enlist .qpipe.transform.dropcopy_fix_map.message;
    .qetl.kafka.topic.payload_schema `order_events;
    .qpipe.transform.dropcopy_fix_map.map;
    enlist `inputs`expected!(
        enlist[`message]!enlist ([] topic:2#`uqf.dropcopy.synthetic; partition:2#0j; offset:0 1j; broker_time:2#2026.10.01D10:00:00.000000000;
            source_time:2026.10.01D10:00:00.100000000 2026.10.01D10:00:00.400000000; sending_time:2026.10.01D10:00:00.120000000 2026.10.01D10:00:00.420000000;
            venue:2#`xsim; sym:2#`BTC; order_id:("V1";"V1"); cl_ord_id:("C1";"C1"); orig_cl_ord_id:("";""); parent_id:("P1";"P1");
            exec_id:("E1";"E2"); exec_type:`new`fill; ord_status:`new`filled; side:2#1j; order_qty:2#0.5; price:2#62000f;
            last_qty:0 0.5; last_px:0 62000.5; cum_qty:0 0.5; leaves_qty:0.5 0; avg_px:0 62000.5; fee:0 0.31; fee_ccy:``USDT; text:("";""));
        ([] message_index:0 1j; source_time:2026.10.01D10:00:00.100000000 2026.10.01D10:00:00.400000000; sending_time:2026.10.01D10:00:00.120000000 2026.10.01D10:00:00.420000000;
            venue:2#`xsim; sym:2#`BTC; order_id:("V1";"V1"); cl_ord_id:("C1";"C1"); orig_cl_ord_id:("";""); parent_id:("P1";"P1");
            exec_id:("E1";"E2"); exec_type:`new`fill; ord_status:`new`filled; side:2#1j; order_qty:2#0.5; price:2#62000f;
            last_qty:0 0.5; last_px:0 62000.5; cum_qty:0 0.5; leaves_qty:0.5 0; avg_px:0 62000.5; fee:0 0.31; fee_ccy:``USDT; text:("";""))))];

/ The topics this job owns: what a twin keeps of the HDB's records, and what a process that loads only the twin needs the job's file for.
/ @return a symbol vector
/ @eg `uqf.dropcopy.file in .qpipe.job.dropcopy_decoder.topics[]
.qpipe.job.dropcopy_decoder.topics:{[] .qetl.kafka.topic.owned `dropcopy_decoder}

/ Publish a decoder's dead letters.
/ @param x dead-letter rows
/ @private
.qpipe.job.dropcopy_decoder.publish_dead:{[x] .qpipe.job.dropcopy_decoder.publish[`kafka_dead_letter;x]}

/ Publish decoded rows onto the plant table a topic declared: one literal branch per output table.
/ @param t the plant table
/ @param x its rows
/ @private
.qpipe.job.dropcopy_decoder.publish_decoded:{[t;x]
    if[t=`order_events; :.qpipe.job.dropcopy_decoder.publish[`order_events;x]];
    '"dropcopy_decoder: has no publish for ",string[t]," - add it to publishes and to publish_decoded"}

/ Handle a batch: see .qetl.kafka.decoder.on_batch.
/ @param t the table the batch arrived on
/ @param x the rows, as a table
/ @return nothing
.qpipe.job.dropcopy_decoder.on_batch:{[t;x] .qetl.kafka.decoder.on_batch[`dropcopy_decoder;t;x]}

/ After the replay: handle what was never handled (.qetl.kafka.decoder.on_replayed).
/ @return the number of rows published onto output tables
.qpipe.job.dropcopy_decoder.on_replayed:{[] .qetl.kafka.decoder.on_replayed `dropcopy_decoder}

/ The topics this job owns. The real Kafka topic is the one a venue's drop copy is published on; the file and
/ the synthetic topic are what the two in-tree producers write, so one decoder serves a demo, a replayed log and a venue.
.qetl.kafka.topic.define[`uqf.dropcopy.crypto;`mapping`output`format`job!(`dropcopy_fix_map;`order_events;`fix;`dropcopy_decoder)];
.qetl.kafka.topic.define[`uqf.dropcopy.file;`mapping`output`format`job!(`dropcopy_fix_map;`order_events;`fix;`dropcopy_decoder)];
.qetl.kafka.topic.define[`uqf.dropcopy.synthetic;`mapping`output`format`job!(`dropcopy_fix_map;`order_events;`fix;`dropcopy_decoder)];

.qetl.job.stream.define[`dropcopy_decoder;`procname`subscribe_to`outputs`on_batch`replay`restore_from`on_replayed`memory`transform`note`state!(
    `dropcopy_decoder1;
    enlist `kafka_message;
    `order_events`kafka_dead_letter;
    .qpipe.job.dropcopy_decoder.on_batch;
    1b;
    `order_events`kafka_dead_letter;
    .qpipe.job.dropcopy_decoder.on_replayed;
    1;
    `dropcopy_fix_map;
    "decodes FIX drop-copy ExecutionReports on kafka_message (the uqf.dropcopy.* topics: a Kafka topic, a tailed log, the synthetic crypto source) into order_events, deduplicated on (topic;partition;offset), and dead-letters what it cannot read: a bad checksum or length, a missing required tag. Not started with the stack: it needs a drop-copy producer, so it starts with one";
    `marks`held`done)];

.qetl.kafka.decoder.check `dropcopy_decoder;
