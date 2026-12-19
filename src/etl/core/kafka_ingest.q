/ kafka_ingest.q - the transport-agnostic half of Kafka ingestion
/ (.qetl.kafka): envelope, decode-and-route, deduplication marks, and the
/ publish-then-commit cycle. Nothing here knows librdkafka exists.
/ .
/ The pieces, in the order a record meets them:
/ .
/   from_messages  a consumer's messages -> ENVELOPE rows (kafka_message)
/   cycle          poll, publish the envelope, THEN commit - the transport is
/                  four functions handed in, so a fake drives it in a test
/   process        envelope rows -> rows for each declared plant table, plus
/                  the dead letters (the topics' mappings: kafka_topics.q)
/   fresh/advance  the (topic;partition) high-water marks that make a
/                  redelivery harmless
/ .
/ WHAT THE COMMIT ORDER GUARANTEES, EXACTLY
/ .
/ cycle commits a partition's offset only after .qetl publish of the record
/ RETURNED. Over the TorQ transport that call is a synchronous .u.upd to the
/ segmented tickerplant, so "returned" means the STP ran its update handler
/ without error - which is the publisher's to prove, because the STP's error
/ mode (its default) swallows a failing update and answers success. The TorQ
/ publisher (.qtorq.publish, #2192) therefore throws when the plant refused the
/ batch: it counts as a publish that threw, below. The batch is RETRIED, not
/ quarantined - it stays in the backlog and publish_errors rises each cycle -
/ because a refusal of the fixed envelope is the plant's state (a schema skew
/ mid-deploy), not the records', and it clears when the plant does. In its default batch mode (`defaultbatch`) that handler has
/ also handed the record to its log file's write handle; in `memorybatch` it
/ has not even done that, and in either mode the write is the operating
/ system's to flush, not an fsync. So the claim is "the tickerplant had the
/ record when we committed", NOT "the record survives a host crash". What
/ the ordering buys is the direction of the failure:
/ .
/   crash/error after publish, before commit  ->  Kafka redelivers; the
/     envelope reaches kafka_message twice; kafka_flow's marks drop the
/     second copy BEFORE it can reach a normalized table.
/   a commit that fails or is refused after a rebalance  ->  the same.
/   a publish that throws  ->  nothing is committed, the polled records stay
/     in this process's backlog and are published again next cycle.
/ .
/ None of these loses a record, and none duplicates normalized output. The one
/ case that CAN lose a record is the platform's: an STP that acknowledged and
/ then lost its log before a host flush. That is outside what a consumer can
/ know, and is why kafka_message keeps every delivery rather than only the
/ first - the raw table is the audit trail the normalized ones are checked
/ against.
/ .
/ THE TRANSPORT, a dictionary of functions (all take an argument, because a
/ niladic function under a protected call misreports success on KDB-X):
/   poll[n]       up to n messages as a table of the consumer's columns
/                 mtype topic partition offset msgtime data key
/   publish[t;x]  publish rows onto plant table t; throws unless the plant
/                 has them
/   commit[t;o]   commit, SYNCHRONOUSLY, dict partition(int) -> next offset
/                 (long) for topic t; throws on failure
/   assigned[u]   the partitions this consumer holds now, a table of topic
/                 and partition - or :: when the transport cannot say

\d .

/ ----------------------------------------------------------------- SHAPES

/ The envelope as it is published on kafka_message (no `time`: the plant stamps it).
.qetl.kafka.envelope_columns:`topic`partition`offset`msg_key`broker_time`payload
.qetl.kafka.envelope_empty:([] topic:`symbol$(); partition:`long$(); offset:`long$(); msg_key:(); broker_time:`timestamp$(); payload:())

/ The envelope as a decoder reads it: the published columns plus the plant's `time`, which is our receipt of the record.
/ @param rows envelope rows, with or without a `time`
/ @return the envelope's columns then `time`, a null time where the rows had none (a receipt is never invented)
/ @eg cols .qetl.kafka.received .qetl.kafka.envelope_empty
.qetl.kafka.received:{[rows]
    if[not `time in cols rows; rows:update time:(count rows)#0Np from rows];
    (.qetl.kafka.envelope_columns,`time)#rows}

/ The dead letter as it is published on kafka_dead_letter.
.qetl.kafka.dead_empty:([] topic:`symbol$(); partition:`long$(); offset:`long$(); msg_key:(); broker_time:`timestamp$(); reason:`symbol$(); detail:(); payload:())

/ The functions a transport supplies, in the order a feed lists them.
.qetl.kafka.transport_keys:`poll`publish`commit`assigned

/ Most envelope rows a consumer holds unpublished before it stops polling.
.qetl.kafka.backlog_cap:50000

/ Most messages one poll asks for.
.qetl.kafka.poll_max:5000

/ Commit attempts a partition may fail in a row before its offset is dropped
/ (the broker redelivers from the last good commit, which the marks absorb).
.qetl.kafka.commit_tries:5

/ Private: a protected call that says whether it threw.
/ @param f a function
/ @param args its argument list (never empty)
/ @return (1b; result) or (0b; the error text)
/ @private
.qetl.kafka.try:{[f;args] .[{[f;a] (1b;f . a)};(f;args);{(0b;x)}]}

/ ------------------------------------------------------------ THE ENVELOPE

/ Envelope rows from a consumer's messages.
/ .
/ Only data messages: a message with an mtype is the client reporting
/ something (a partition end, an unknown topic), not a record. The record's
/ coordinates are the broker's own and are read off the message - never out of
/ the payload, which a producer controls. The payload and key are kept as the
/ characters received, undecoded.
/ @param msgs a table of the consumer's message columns
/ @return the envelope rows, in the order received
/ @eg count .qetl.kafka.from_messages flip `mtype`topic`partition`offset`msgtime`data`key!(enlist `;enlist `t;enlist 0i;enlist 5;enlist 2026.10.20D09:00:00;enlist 0x7b7d;enlist `byte$())  ->  1
.qetl.kafka.from_messages:{[msgs]
    if[not 98h=type msgs; '"from_messages: expects a table of messages"];
    d:select from msgs where null mtype;
    if[0=count d; :.qetl.kafka.envelope_empty];
    ([] topic:`symbol$d`topic; partition:`long$d`partition; offset:`long$d`offset;
        msg_key:{"c"$(),x} each d`key; broker_time:`timestamp$d`msgtime;
        payload:{"c"$(),x} each d`data)}

/ The client's own reports in a poll: the messages that are not records.
/ @param msgs a table of the consumer's message columns
/ @return those rows
/ @eg count .qetl.kafka.events ([] mtype:enlist `PARTITION_EOF; topic:enlist `t)  ->  1
.qetl.kafka.events:{[msgs] select from msgs where not null mtype}

/ ------------------------------------------------------ MARKS AND DEDUPE

/ The marks: the highest offset published, per topic and partition, and the broker_time of that record (what tells a restarted partition's new records from a redelivery of old ones - see restarted). The fence is the top offset and newest time of the generation a restart left behind (see fence): a row at or below it and no newer is that generation's redelivered tail, however late it arrives.
.qetl.kafka.marks_empty:([topic:`symbol$(); partition:`long$()] offset:`long$(); broker_time:`timestamp$(); fence_offset:`long$(); fence_time:`timestamp$())

/ The rows above their partition's mark.
/ .
/ THE NULL IS LOAD-BEARING. A (topic;partition) never seen indexes to a null
/ offset, null long compares below every value, and so an unseen partition
/ keeps every row - including offset 0, which `0^mark` would drop. And the
/ topic is part of the key: two topics' offset 5 on partition 0 are different
/ records.
/ @param marks the marks table
/ @param rows envelope rows
/ @return the rows whose offset is above the mark of their (topic;partition)
/ @eg count .qetl.kafka.above_marks[.qetl.kafka.marks_empty; ([] topic:enlist `a; partition:enlist 0; offset:enlist 0)]  ->  1
.qetl.kafka.above_marks:{[marks;rows]
    if[0=count rows; :rows];
    k:([] topic:rows`topic; partition:rows`partition);
    rows where rows[`offset]>(marks k)`offset}

/ The rows with a repeated (topic;partition;offset;broker_time) reduced to the first.
/ .
/ broker_time is part of the coordinate because a restarted partition (#1519)
/ reuses offsets for different records: keyed on the offset alone, a batch that
/ held both runs kept the old record at each reused offset and dropped the new
/ one, with no dead letter and no log (#1659).
/ @param rows envelope rows
/ @return the rows, in their original order
/ @eg count .qetl.kafka.first_per_coordinate ([] topic:2#`a; partition:2#0; offset:2#5)  ->  1
.qetl.kafka.first_per_coordinate:{[rows]
    if[0=count rows; :rows];
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    t:([] topic:rows`topic; partition:rows`partition; offset:rows`offset; broker_time:bt);
    rows asc value exec first i by topic,partition,offset,broker_time from t}

/ Private: per row, whether it belongs to a run that restarts WITHIN the batch.
/ .
/ Rows are in arrival order. A run ends where a partition's offset falls below
/ the row before it, so a redelivered tail of several records (3 4 after 5 6) is
/ one run, not a run per record. A later run is a restart only when its rows at
/ or below the highest offset before it are newer than every run before it (or
/ their times are unknown) - restarted's rule, with the runs before standing for
/ the mark: a redelivery from an earlier commit that runs on into new records
/ (5..9 after 7 8) is not a restart because 9 is new. A restart run's offsets
/ are not comparable with the mark of the run before it, which is why they are
/ not judged against it (#1659).
/ @param rows envelope rows in arrival order
/ @return a boolean per row, true for the rows of a restart run
/ @private
.qetl.kafka.restart_runs:{[rows]
    if[0=count rows; :`boolean$()];
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    t:([] topic:rows`topic; partition:rows`partition; offset:rows`offset; broker_time:bt);
    t:update back:offset<prev offset by topic,partition from t;
    t:update run:sums back by topic,partition from t;
    g:0!select top:max offset, newest:max broker_time by topic,partition,run from t;
    g:update prev_max:prev maxs top, prev_new:prev maxs newest by topic,partition from g;
    t:t lj `topic`partition`run xkey select topic,partition,run,prev_max,prev_new from g;
    / a null prev_new (the first run) or -0Wp (no time before) is no time to compare with
    t:update ov:offset<=prev_max, known:(not null broker_time) and prev_new>-0Wp, newer:broker_time>prev_new from t;
    r:0!select older:(all known where ov) and not any newer where ov by topic,partition,run from t;
    r:update restart:(run>0) and not older from r;
    (`topic`partition`run xkey r)[([] topic:t`topic; partition:t`partition; run:t`run)]`restart}

/ Private: the rows to publish or decode out of a batch: above their mark, or in a run that restarts inside the batch.
/ .
/ A batch carrying the old tail and then the restarted records does not trip
/ restarted (not every row is below the mark), and above_marks alone drops the
/ new records; so the restart runs skip the mark, and every row is deduplicated
/ by (topic;partition;offset;broker_time) (#1659).
/ @param marks the marks table
/ @param rows envelope rows in arrival order
/ @return the rows to handle, in arrival order
/ @private
.qetl.kafka.admit:{[marks;rows]
    if[0=count rows; :rows];
    k:([] topic:rows`topic; partition:rows`partition);
    h:marks k;
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    / a row of a restart run at or below the mark and not newer than it is still a redelivery
    seen:(rows[`offset]<=h`offset) and (not null bt) and (not null h`broker_time) and bt<=h`broker_time;
    .qetl.kafka.first_per_coordinate[rows where ((.qetl.kafka.restart_runs[rows]) and not seen) or rows[`offset]>h`offset]}

/ Private: for each partition with a restart run in the rows, the mark its last restart leaves: the top of the rows from that run on.
/ @param rows envelope rows in arrival order
/ @return a keyed marks-shaped table, empty when no partition restarts
/ @private
.qetl.kafka.restart_tops:{[rows]
    if[0=count rows; :.qetl.kafka.marks_empty];
    flag:.qetl.kafka.restart_runs[rows];
    if[not any flag; :.qetl.kafka.marks_empty];
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    t:([] topic:rows`topic; partition:rows`partition; offset:rows`offset; broker_time:bt);
    t:update back:offset<prev offset by topic,partition from t;
    t:update run:sums back by topic,partition from t;
    t:update flag:flag from t;
    last_restart:select lr:max run by topic,partition from t where flag;
    t:t lj last_restart;
    / the rows before the partition's first restart are the old generation, fenced as fence leaves it (E5).
    / shortcut: a second restart's generation in the same log is not fenced, only the first's; upgrade with a generation id in the marks
    first_restart:select fr:min run by topic,partition from t where flag;
    old:select fence_offset:max offset, fence_time:.qetl.kafka.newest max broker_time by topic,partition from (t lj first_restart) where run<fr;
    t:select from t where run>=lr;
    (`topic`partition xkey 0!select offset:max offset, broker_time:.qetl.kafka.newest max broker_time by topic,partition from t) lj old}

/ Private: advance, then set each partition that restarted inside the rows to the top of its last restart run (the one case a mark moves down).
/ @param marks the marks table
/ @param rows the envelope rows just handled, in arrival order
/ @return the new marks
/ @private
.qetl.kafka.advance_runs:{[marks;rows]
    .qetl.kafka.with_tops[.qetl.kafka.advance[marks;rows];.qetl.kafka.restart_tops[rows]]}

/ Private: the marks set to the tops a restart run leaves, each partition keeping the fence it has, widened by the one the rows show (PeachQ and KDB-X disagree on what an upsert of fewer columns does to the rest).
/ @private
.qetl.kafka.with_tops:{[m;tops]
    if[0=count tops; :m];
    h:m key tops;
    m upsert update fence_offset:(h`fence_offset)|fence_offset, fence_time:(h`fence_time)|fence_time from tops}

/ The marks raised to the highest offset in rows, with the NEWEST broker_time the partition has seen; never lowered.
/ .
/ The newest, not the top record's: Kafka's default timestamp is the producer's CreateTime, which does not rise with
/ the offset when two producers write one partition, so a redelivery of an earlier record can be NEWER than the
/ top record's and was read as a restarted partition - published twice, the mark moved back (#3506). Nothing in the
/ same generation is newer than the newest time seen; a restart's records are written after all of it.
/ .
/ A batch that arrives out of order must not pull a mark BACKWARDS, which would
/ re-admit every record between the two.
/ @param marks the marks table
/ @param rows envelope rows
/ @return the new marks
/ @eg exec offset from .qetl.kafka.advance[.qetl.kafka.marks_empty; ([] topic:2#`a; partition:2#0; offset:3 7)]  ->  enlist 7
.qetl.kafka.advance:{[marks;rows]
    if[0=count rows; :marks];
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    t:([] topic:rows`topic; partition:rows`partition; offset:rows`offset; broker_time:bt);
    m:0!select offset:max offset, broker_time:.qetl.kafka.newest max broker_time by topic,partition from t;
    before:marks select topic,partition from m;
    po:before`offset;
    pb:before`broker_time;
    keep:po>m`offset;
    marks upsert `topic`partition xkey update offset:?[keep;po;offset], broker_time:?[keep;pb;pb|broker_time], fence_offset:before`fence_offset, fence_time:before`fence_time from m}

/ Private: a time from `max` over timestamps with nulls out: max of nothing but nulls is -0Wp, which is not null and
/ would read as a time before everything.
/ @private
.qetl.kafka.newest:{[x] ?[x=-0Wp;0Np;x]}

/ Rows whose (topic;partition;offset) is not in a set of coordinates.
/ .
/ A coordinate is the same record only if its broker_time agrees: a restarted
/ partition (#1519) reuses offsets for different records. A coordinate in the
/ set with a null broker_time stands for any record at that offset (a set built
/ from rows that carried no timestamp).
/ .
/ A SET, not a mark, because a restart's recovery cannot assume the processed
/ records were contiguous: a crash between two tables' publishes leaves a gap
/ below the highest offset, and a mark would call the gap done.
/ @param rows envelope rows
/ @param done a keyed table of topic, partition, offset, broker_time with a `seen` column
/ @return the rows not in done
/ @eg count .qetl.kafka.not_in[([] topic:enlist `a; partition:enlist 0; offset:enlist 5); .qetl.kafka.coordinate_set 0#.qetl.kafka.envelope_empty]  ->  1
.qetl.kafka.not_in:{[rows;done]
    if[0=count rows; :rows];
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    k:([] topic:rows`topic; partition:rows`partition; offset:rows`offset; broker_time:bt);
    any_time:update broker_time:0Np from k;
    hit:(not null (done k)`seen) or not null (done any_time)`seen;
    rows where not hit}

/ The coordinates of rows, as a set for not_in.
/ .
/ A coordinate includes the record's broker_time (null when the rows have
/ none): a partition whose offsets restarted (#1519) reuses coordinates, and the
/ timestamp is what tells the restarted record from the one it shares an offset
/ with.
/ @param rows any table carrying topic, partition and offset, and optionally broker_time
/ @return a keyed table of those coordinates with seen=1
/ @eg count .qetl.kafka.coordinate_set ([] topic:2#`a; partition:2#0; offset:2#5)  ->  1
.qetl.kafka.coordinate_set:{[rows]
    if[0=count rows; :([topic:`symbol$();partition:`long$();offset:`long$();broker_time:`timestamp$()] seen:`long$())];
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    t:([] topic:rows`topic; partition:rows`partition; offset:rows`offset; broker_time:bt);
    select seen:1 by topic,partition,offset,broker_time from t}

/ ---------------------------------------------------------- DECODE AND ROUTE

/ Private: dead-letter rows for envelope rows.
/ @param rows the envelope rows
/ @param reason why: no_mapping, empty_payload, malformed or mapping
/ @param details one string per row
/ @private
.qetl.kafka.dead_rows:{[rows;reason;details]
    if[0=count rows; :.qetl.kafka.dead_empty];
    ([] topic:rows`topic; partition:rows`partition; offset:rows`offset; msg_key:rows`msg_key;
        broker_time:rows`broker_time; reason:(count rows)#reason; detail:details; payload:rows`payload)}

/ Private: one topic's records through its mapping.
/ @param t the topic
/ @param rows its envelope rows
/ @return dict of `out` (the mapping's rows) and `dead` (dead letters)
/ @private
.qetl.kafka.decode_topic:{[t;rows]
    d:.qetl.kafka.topic.def t;
    inp:.qetl.kafka.topic.input_of["decode";d`mapping];
    schema:.qetl.kafka.topic.refine[d`output;inp`schema];
    dec:.qetl.kafka.decoders d`format;
    out:.qetl.plant.published d`output;
    res:{[dec;schema;p] .qetl.kafka.try[dec;(schema;p)]}[dec;schema] each rows`payload;
    ok:$[count res; res[;0]; `boolean$()];
    bad:rows where not ok;
    dead:.qetl.kafka.dead_rows[bad;`malformed;res[;1] where not ok];
    if[count bad;
        none:0=count each bad`payload;
        dead:update reason:?[none;`empty_payload;reason] from dead];
    good:rows where ok;
    if[0=count good; :`out`dead!(0#out;dead)];
    gv:res[;1] where ok;
    fvals:{[gv;k] gv[;k]}[gv] each til count schema;
    tbl:(select topic,partition,offset,broker_time from good),'flip (key schema)!fvals;
    mapf:{[d;inp;t] .qetl.kafka.propagate[d;t;.qetl.kafka.apply_mapping[d`mapping;inp;t]]}[d;inp`input];
    r:.qetl.kafka.try[mapf;enlist tbl];
    if[first r; :`out`dead!(last r;dead)];
    / One refused row must not take its neighbours with it: map them singly.
    singles:{[mapf;tbl;i] .qetl.kafka.try[mapf;enlist tbl enlist i]}[mapf;tbl] each til count tbl;
    mapped:singles[;0];
    refused:good where not mapped;
    dead:dead,.qetl.kafka.dead_rows[refused;`mapping;singles[;1] where not mapped];
    `out`dead!((,/) enlist[0#out],singles[;1] where mapped;dead)}

/ Append the provenance contract to what a mapping returned: the one place a decoded row gets its topic, partition, offset and broker_time (and row_index).
/ .
/ The mapping returns the payload's columns, led by message_index: which record
/ of the batch each row came from (#1520). The four provenance columns are
/ copied from THAT record - never from the row's position, which a mapping that
/ sorts, groups or drops a duplicate would have moved - and broker_time is the
/ Kafka record's timestamp, null if the record had none; nothing here ever
/ replaces a null or fills a payload column. A one-to-one topic must return
/ exactly one row per record (message_index a permutation of the positions; the
/ rows may be in any order). An expanding one returns message_index
/ non-decreasing and gets row_index, the row's position within its record,
/ from it.
/ @param d the topic's declaration (mapping, output, expand)
/ @param src the records the mapping read: a table with the provenance columns, a row each
/ @param mapped the mapping's result, message_index first
/ @return the rows of the output table, in its published column order
/ @throws error when the mapping returns no message_index or a non-long one, a one-to-one mapping returns another number of rows than records or a message_index that is not each record once, an expanding one's message_index is not a non-decreasing run of positions in src, or the result is not the output table's shape
/ @eg count .qetl.kafka.propagate[`mapping`output`expand!(`kafka_client_flow;`client_flow;0b);([] topic:enlist `t; partition:enlist 0j; offset:enlist 5j; broker_time:enlist 2026.10.20D09:00:00.000000000);([] message_index:enlist 0j; sym:enlist `EURUSD; side:enlist 1; qty:enlist 1f; price:enlist 1f; client:enlist `A; deal_id:enlist 1j)]  ->  1
.qetl.kafka.propagate:{[d;src;mapped]
    who:"mapping ",string[d`mapping],": ";
    n:count src;
    pub:.qetl.plant.published d`output;
    mk:.qetl.kafka.message_index;
    if[(not d`expand) and not n=count mapped;
        'who,"returned ",string[count mapped]," row(s) for ",string[n]," record(s) - a mapping that expands a record into several rows is declared with expand"];
    if[not mk in cols mapped; 'who,"returned no ",string[mk]," - a mapping says which record each row came from"];
    idx:mapped mk;
    if[not 7h=type idx; 'who,string[mk]," must be a long"];
    rows:(cols[mapped] except mk)#mapped;
    if[d`expand;
        / A record that expanded to nothing publishes nothing.
        if[0=count mapped; :0#pub];
        if[not (all idx<n) and all 0<=deltas idx; 'who,string[mk]," must be positions of the records, non-decreasing"];
        num:(til count idx)-idx?idx];
    if[not d`expand;
        if[not (asc idx)~til n; 'who,string[mk]," must name each of the ",string[n]," record(s) exactly once"]];
    res:rows,'.qetl.kafka.coordinates#src idx;
    if[d`expand; res:res,'([] row_index:num)];
    / the receipt is the framework's, set by .qetl.kafka.process (#3472): null until then
    if[.qetl.kafka.receipt in cols pub; res:res,'([] receipt_time:(count res)#0Np)];
    res:cols[pub]#res;
    p:.qetl.transform.problems[pub;res;1b];
    if[count p; 'who,"does not produce ",string[d`output],": ","; " sv p];
    res}

/ Private: apply a topic's mapping to its decoded table.
/ @private
.qetl.kafka.apply_mapping:{[mapping;inp;tbl] .qetl.transform.apply[mapping;(enlist inp)!enlist tbl]}

/ Envelope rows into rows for the plant tables their topics declare, and the
/ dead letters of those that could not be mapped.
/ .
/ Pure: it publishes nothing and keeps nothing, so the same rows give the
/ same answer on a replay.
/ @param rows envelope rows; a `time` column, if the plant added one, is the record's receipt and fills `receipt_time` of an output that has the column (#3472)
/ @return dict of `out` (plant table -> rows, only tables that got rows) and `dead` (dead-letter rows)
/ @eg count .qetl.kafka.process[.qetl.kafka.envelope_empty]`dead  ->  0
.qetl.kafka.process:{[rows]
    rows:.qetl.kafka.received rows;
    / A record without its own coordinates cannot be keyed, deduplicated or traced.
    nocoord:(null rows`topic) or (null rows`partition) or null rows`offset;
    nometa:rows where nocoord;
    rows:rows where not nocoord;
    declared:.qetl.kafka.topic.defined[];
    unknown:rows where not rows[`topic] in declared;
    dead:.qetl.kafka.dead_rows[unknown;`no_mapping;{"no mapping is declared for topic ",string x} each unknown`topic];
    dead:dead,.qetl.kafka.dead_rows[nometa;`malformed;(count nometa)#enlist "the record has no topic, partition or offset"];
    known:rows where rows[`topic] in declared;
    topics:distinct known`topic;
    parts:{[known;t] .qetl.kafka.decode_topic[t;select from known where topic=t]}[known] each topics;
    dead:dead,(,/) enlist[.qetl.kafka.dead_empty],parts[;`dead];
    names:{(.qetl.kafka.topic.def x)`output} each topics;
    outs:(distinct names)!{[names;parts;n] (,/) (parts[;`out]) where names=n}[names;parts] each distinct names;
    outs:(key outs)!.qetl.kafka.stamp_receipt[known] each value outs;
    `out`dead!((where 0<count each outs)#outs;dead)}

/ Private: a decoded table with `receipt_time` set from the records it came from, the one place a decoded row gets it.
/ Keyed by the record's coordinates, as the marks are; a table without the column is returned as it is.
/ @param known the envelope rows that were decoded, with their `time`
/ @param out one output table's rows
/ @return the rows, `receipt_time` the `time` of the record each came from
/ @private
.qetl.kafka.stamp_receipt:{[known;out]
    if[not .qetl.kafka.receipt in cols out; :out];
    if[0=count out; :out];
    k:.qetl.kafka.coordinates;
    stamp:k xkey 0!select receipt_time:first time by topic,partition,offset,broker_time from known;
    (cols out) xcols ((cols[out] except .qetl.kafka.receipt)#out) lj stamp}

/ ------------------------------------------------------------- THE CYCLE

/ A fresh consumer state: no marks, no pending commits, nothing unpublished.
/ @return the state dictionary
/ @eg count .qetl.kafka.state_new[]`backlog  ->  0
.qetl.kafka.state_new:{[]
    `marks`pending`backlog`stats!(
        .qetl.kafka.marks_empty;
        ([topic:`symbol$(); partition:`long$()] resume:`long$(); tries:`long$());
        .qetl.kafka.envelope_empty;
        `polled`published`duplicates`commits`commit_errors`publish_errors`poll_errors`events`revoked!9#0)}

/ Private: the state with a stat raised.
/ @private
.qetl.kafka.bump:{[st;k;n] st[`stats;k]:n+st[`stats;k]; st}

/ Private: merge the offsets to commit for rows into the pending commits.
/ @private
.qetl.kafka.plan_commit:{[st;rows]
    if[0=count rows; :st];
    p:select resume:1+max offset, tries:0 by topic,partition from rows;
    before:((st`pending) key p)`resume;
    p:update resume:resume|before from p;
    / A partition that restarted inside the batch resumes after its LAST restart run's top, as
    / its mark does (#1659), and replaces whatever the older run owed: 1 + the old tail's top
    / would tell the broker to skip new-run records not yet delivered (#2361).
    tops:.qetl.kafka.restart_tops[rows];
    if[count tops; p:p upsert select resume:1+max offset, tries:0 by topic,partition from 0!tops];
    st[`pending]:(st`pending) upsert p;
    st}

/ Private: poll and hold what came back.
/ @private
.qetl.kafka.take:{[tr;st]
    r:.qetl.kafka.try[tr`poll;enlist .qetl.kafka.poll_max];
    if[not first r;
        .qetl.log.ch.err[`source;"poll failed";enlist[`error]!enlist last r];
        :.qetl.kafka.bump[st;`poll_errors;1]];
    msgs:last r;
    ev:.qetl.kafka.events[msgs];
    if[count ev;
        / Once per cause (kafka_diagnostics.q): a client report that repeats every poll was a log line every poll.
        {.qetl.kafka.diag.report_topic[x`mtype;$[10h=type r:x`data; r; 4h=type r; "c"$r; ""];$[`topic in key x; x`topic; `]]} each ev;
        st:.qetl.kafka.bump[st;`events;count ev]];
    env:.qetl.kafka.from_messages[msgs];
    if[count env; .qetl.kafka.diag.note_delivered distinct env`topic];
    st[`backlog]:(st`backlog),env;
    .qetl.kafka.bump[st;`polled;count env]}

/ The partitions whose offsets have restarted: those whose rows all sit BELOW their mark and are not older than it, or whose every row at or below the mark is newer than it.
/ .
/ A held partition whose rows are all below its mark has had its log truncated
/ or its topic recreated (#1504): its new records would be counted as
/ duplicates, never published, and then committed. A redelivery overlaps the
/ mark (it reaches it, or goes past it), so it is not taken for a restart.
/ A redelivery WHOLLY below the mark (a rebalance that re-reads several
/ batches) does not overlap it, and is told apart by time: the records of a
/ redelivery were written no later than the record the mark stands for, while a
/ restarted partition's new records come after it. Only when the timestamps say
/ "not newer" (both known) is the batch a redelivery; unknown times take the
/ restart reading, as before.
/ .
/ A new generation's first batch can also REACH the mark (a recreated topic
/ whose first page runs 0..N with N at or past it): then not every row is
/ below, and its records at or below the mark were dropped as duplicates and
/ committed (#2320). Time tells them apart again: no record of the generation
/ the mark stands for is newer than the mark's time (the newest the partition
/ has seen), so when ANY row at or below the mark is newer (every such row's
/ time known), the rows hold a new generation - also when the old generation's
/ redelivered tail follows the new records in the same batch, which redelivered
/ then refuses.
/ .
/ The feed (reset_restarted) and every decoder (decoder.fresh, #1519) apply
/ this one rule, so a restarted record is neither lost at the feed nor at a
/ decoder, and a redelivery is not decoded twice.
/ @param marks the marks table
/ @param rows envelope rows
/ @return a table of topic and partition, one row for each restarted partition
/ @eg .qetl.kafka.restarted[([topic:enlist `a; partition:enlist 0j] offset:enlist 4j; broker_time:enlist 2026.10.20D09:00:04.000000000); ([] topic:2#`a; partition:2#0j; offset:0 1j; broker_time:2026.10.20D10:00:00.000000000+0 1000000000)]`partition  ->  enlist 0j
.qetl.kafka.restarted:{[marks;rows]
    if[0=count rows; :select topic,partition from 0#rows];
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    held:marks ([] topic:rows`topic; partition:rows`partition);
    mbt:$[`broker_time in cols held; held`broker_time; (count rows)#0Np];
    t:([] topic:rows`topic; partition:rows`partition; offset:rows`offset; broker_time:bt; before:held`offset; mbt:mbt);
    / a null mark compares below every offset, so an unseen partition has no row at or below it
    t:update reach:offset<=before, later:(not null mbt) and (not null broker_time) and broker_time>mbt from t;
    / a row at or below the mark written after the mark's record (the newest the partition has seen) is a new
    / generation's, even when the old generation's redelivered tail follows it in the batch
    t:update known:(not null mbt) and not null broker_time from t;
    m:0!select top:max offset, newest:max broker_time, before:first before, mbt:first mbt, gen:(any reach) and (all known where reach) and any later where reach by topic,partition from t;
    / max of nothing but nulls is -0Wp, not null
    older:(not null m`mbt) and (m[`newest]>-0Wp) and m[`newest]<=m`mbt;
    select topic,partition from m where ((top<before) and not older) or gen}

/ A marks-shaped or done-shaped keyed table without the rows of some partitions.
/ @param keyed a keyed table whose key starts with topic, partition
/ @param pairs a table of topic and partition
/ @return the table, rekeyed as it was
/ @eg count .qetl.kafka.forget[.qetl.kafka.marks_empty;([] topic:enlist `a; partition:enlist 0j)]  ->  0
.qetl.kafka.forget:{[keyed;pairs]
    k:keys keyed;
    t:0!keyed;
    k xkey t where not .qetl.kafka.pair_key[t`topic;t`partition] in .qetl.kafka.pair_key[pairs`topic;pairs`partition]}

/ Private: the marks of the restarted partitions put behind a fence: no mark, so the new generation's records are admitted, and the old generation's top offset and newest time kept to refuse its redelivered tail whenever it arrives (#3262's rule held past the batch that restarted).
/ @param marks the marks table
/ @param back the restarted partitions (a table of topic and partition)
/ @return the marks, those partitions fenced
/ @private
.qetl.kafka.fence:{[marks;back]
    t:0!marks;
    hit:.qetl.kafka.pair_key[t`topic;t`partition] in .qetl.kafka.pair_key[back`topic;back`partition];
    t:update fence_offset:?[hit;fence_offset|offset;fence_offset], fence_time:?[hit;fence_time|broker_time;fence_time], offset:?[hit;0N;offset], broker_time:?[hit;0Np;broker_time] from t;
    `topic`partition xkey t}

/ Private: per row, whether it is a redelivery of the old generation of a partition that restarted: at or below the partition's old mark and not newer than the mark's record.
/ .
/ A batch can carry the old generation's redelivered tail AND the restarted
/ records (#3262): restarted rightly names the partition, and its mark is
/ forgotten so the new records are published - but the old tail would then be
/ published again with them. Such a row is told apart by restarted's own time
/ rule: it sits at or below the old mark and was written no later than the
/ mark's record (both times known). Only the partitions in back are judged.
/ @param marks the marks table BEFORE the restarted partitions were forgotten
/ @param back the restarted partitions (a table of topic and partition)
/ @param rows envelope rows
/ @return a boolean per row, true for a redelivered row of a restarted partition
/ @private
.qetl.kafka.redelivered:{[marks;back;rows]
    if[0=count rows; :`boolean$()];
    bt:$[`broker_time in cols rows; rows`broker_time; (count rows)#0Np];
    held:marks ([] topic:rows`topic; partition:rows`partition);
    mbt:$[`broker_time in cols held; held`broker_time; (count rows)#0Np];
    inback:.qetl.kafka.pair_key[rows`topic;rows`partition] in .qetl.kafka.pair_key[back`topic;back`partition];
    / a partition restarted by an earlier batch is fenced: its old generation's tail is stale whenever it arrives
    fenced:(not null held`fence_offset) and (rows[`offset]<=held`fence_offset) and (not null bt) and (not null held`fence_time) and bt<=held`fence_time;
    fenced or inback and (rows[`offset]<=held`offset) and (not null bt) and (not null mbt) and bt<=mbt}

/ Private: forget the mark and the pending commit of a partition whose offsets have restarted (see restarted).
/ .
/ The pending commit goes too: it is a position in the OLD generation, and
/ plan_commit keeps the higher of it and the new one, so an earlier commit that
/ failed and was kept would commit the new generation past records never read
/ (#2321).
/ @param st the state
/ @param b the backlog (envelope rows)
/ @return the state, with those partitions' marks and pending commits dropped
/ @private
.qetl.kafka.reset_restarted:{[st;b]
    back:.qetl.kafka.restarted[st`marks;b];
    if[0=count back; :st];
    .qetl.log.ch.warn[`source;"partition offsets went backwards - its mark is reset and the new records are published";enlist[`partitions]!enlist count back];
    st[`marks]:.qetl.kafka.fence[st`marks;back];
    st[`pending]:.qetl.kafka.forget[st`pending;back];
    st}

/ Private: publish the backlog onto kafka_message; on success raise the marks
/ and owe the commits, on failure change nothing.
/ @private
.qetl.kafka.publish_backlog:{[tr;st]
    b:st`backlog;
    if[0=count b; :st];
    before:st`marks;
    held_st:st;
    st:.qetl.kafka.reset_restarted[st;b];
    / the old generation's redelivered tail of a restarted partition is not new (#3262)
    stale:.qetl.kafka.redelivered[before;.qetl.kafka.restarted[before;b];b];
    fresh:.qetl.kafka.admit[st`marks;b where not stale];
    r:.qetl.kafka.try[{[tr;f] if[count f; tr[`publish][`kafka_message;f]]; count f};(tr;fresh)];
    if[not first r;
        .qetl.log.ch.err[`ipc;"publish failed - nothing will be committed";`rows`error!(count fresh;last r)];
        / the state as it was BEFORE the restarted partitions' marks were forgotten: the retry judges the same backlog
        / against the same marks, so the old generation's redelivered tail is still told from the new records (#3506)
        :.qetl.kafka.bump[held_st;`publish_errors;1]];
    st[`marks]:.qetl.kafka.advance_runs[st`marks;fresh];
    / a refused old-generation row's offset is no position in the new generation: committing it skips unread records
    st:.qetl.kafka.plan_commit[st;b where not stale];
    st[`backlog]:0#b;
    st:.qetl.kafka.bump[st;`published;count fresh];
    .qetl.kafka.bump[st;`duplicates;(count b)-count fresh]}

/ Private: a (topic;partition) pair as one symbol, for membership tests.
/ @private
.qetl.kafka.pair_key:{[t;p] {`$(string x),"/",string y}'[(),t;(),p]}

/ Private: the rows of a keyed table whose topic and partition satisfy a test,
/ rekeyed. q has no keyed-table delete by key that every interpreter agrees on.
/ @private
.qetl.kafka.keep:{[keyed;mask] `topic`partition xkey (0!keyed) where mask}

/ Private: drop the pending commits of the partitions the consumer no longer holds; their marks stay.
/ @private
.qetl.kafka.revoke:{[tr;st]
    if[not `assigned in key tr; :st];
    r:.qetl.kafka.try[tr`assigned;enlist 0b];
    if[not first r; :st];
    a:last r;
    if[not 98h=type a; :st];
    held:.qetl.kafka.pair_key[a`topic;a`partition];
    pend:0!st`pending;
    mine:.qetl.kafka.pair_key[pend`topic;pend`partition] in held;
    if[not all mine;
        .qetl.log.ch.warn[`source;"partitions revoked - their uncommitted offsets are dropped; the broker redelivers and the marks absorb it";enlist[`partitions]!enlist sum not mine];
        st[`pending]:.qetl.kafka.keep[st`pending;mine];
        st:.qetl.kafka.bump[st;`revoked;sum not mine]];
    / The marks are KEPT (#3262): a partition reassigned to this consumer is
    / redelivered from its last commit, and only the mark tells those records
    / apart from new ones. A new generation is still caught by restarted.
    st}

/ Private: commit one topic's pending offsets.
/ @private
.qetl.kafka.commit_topic:{[tr;st;t]
    pend:0!st`pending;
    p:select partition,resume from pend where topic=t;
    offs:(`int$p`partition)!p`resume;
    r:.qetl.kafka.try[tr`commit;(t;offs)];
    if[first r;
        st[`pending]:.qetl.kafka.keep[st`pending;not pend[`topic]=t];
        :.qetl.kafka.bump[st;`commits;count p]];
    .qetl.log.ch.warn[`ipc;"offset commit failed - kept for the next cycle";`topic`error!(t;last r)];
    pend:update tries:tries+1 from pend where topic=t;
    spent:pend[`tries]>=.qetl.kafka.commit_tries;
    if[any spent;
        .qetl.log.ch.err[`ipc;"offset commit given up on - the broker redelivers and the marks absorb it";`topic`partitions!(t;sum spent)]];
    st[`pending]:`topic`partition xkey pend where not spent;
    .qetl.kafka.bump[st;`commit_errors;1]}

/ Private: commit every pending offset, a topic at a time.
/ @private
.qetl.kafka.commit_pending:{[tr;st]
    if[0=count st`pending; :st];
    .qetl.kafka.commit_topic[tr]/[st;exec distinct topic from st`pending]}

/ Publish what is held, then commit it - the half of a cycle that needs no poll.
/ .
/ This is also what an orderly shutdown runs: whatever was polled and not yet
/ published goes out, and whatever was published and not yet committed is
/ committed, before the client leaves its group.
/ @param tr the transport
/ @param st the state
/ @return the new state
/ @eg count (.qetl.kafka.flush[()!();.qetl.kafka.state_new[]])`backlog  ->  0
.qetl.kafka.flush:{[tr;st]
    st:.qetl.kafka.publish_backlog[tr;st];
    st:.qetl.kafka.revoke[tr;st];
    .qetl.kafka.commit_pending[tr;st]}

/ One turn of the consumer: poll (unless too much is unpublished), publish,
/ then commit what was published. In that order and no other.
/ @param tr the transport
/ @param st the state
/ @return the new state
/ @eg count (.qetl.kafka.cycle[`poll`publish`commit!({[n] ([] mtype:`symbol$())};{[t;x] 0};{[t;o] 1b});.qetl.kafka.state_new[]])`backlog  ->  0
.qetl.kafka.cycle:{[tr;st]
    if[.qetl.kafka.backlog_cap>count st`backlog; st:.qetl.kafka.take[tr;st]];
    .qetl.kafka.flush[tr;st]}

\d .
