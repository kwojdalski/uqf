/ test_dropcopy_decoder.q - the drop-copy decoder job (.qt.qpipe.job.dropcopy_decoder, #3091).
/ .
/ The Kafka ingest's guarantees are tested in test_kafka_ingest.q and test_kafka_flow.q; what this job adds
/ is what a FIX record MEANS. So the cases here drive the real synthetic source into the real decoder and
/ hold the rows to what the source's own reports said - an independent reference, since the source builds
/ its reports before it writes a single byte of FIX - and then break the records, because a feed that stops at the
/ first bad message, or one that drops it without a trace, is the failure that matters.

.qt.qpipe.job.dropcopy_decoder.registry_saved:()
.qt.qpipe.job.dropcopy_decoder.counts_saved:()
.qt.qpipe.job.dropcopy_decoder.beforeNamespace_save:{[]
    `.qt.qpipe.job.dropcopy_decoder.registry_saved set .qetl.kafka.topic.registry;
    `.qt.qpipe.job.dropcopy_decoder.counts_saved set .qetl.fix.counts;}
.qt.qpipe.job.dropcopy_decoder.afterNamespace_restore:{[]
    `.qetl.kafka.topic.registry set .qt.qpipe.job.dropcopy_decoder.registry_saved;
    `.qetl.fix.counts set .qt.qpipe.job.dropcopy_decoder.counts_saved;
    .qt.fixture.dropcopy.restore[];}

/ The reports the synthetic source wrote for n book updates, as it generated them before encoding: its ids in the run's session.
.qt.qpipe.job.dropcopy_decoder.reference:{[n]
    b:update n:til count b from b:.qt.fixture.dropcopy.book n;
    ev:(,/) {.qpipe.job.dropcopy_synth.parent[`xsim;`BTC;x`source_time;first x`bid_prices;first x`ask_prices;x`n]} each b;
    .qpipe.job.dropcopy_synth.in_session[.qpipe.job.dropcopy_synth.session_of first b`source_time;ev]}

/ A table with its float columns rounded to a nanounit: a decimal written to ten places and read back is the nearest double, not always the one the arithmetic gave.
.qt.qpipe.job.dropcopy_decoder.rounded:{[tbl]
    fc:exec c from meta tbl where t="f";
    @[tbl;fc;{1e-9*floor 0.5+1e9*x}]}

/ Where one partition's offsets skip: the positions after a jump of more than one.
.qt.qpipe.job.dropcopy_decoder.gaps:{[offsets] 1_where 1<deltas asc offsets}

.qt.qpipe.job.dropcopy_decoder.test_a_synthetic_run_becomes_order_events_with_no_gaps:{[t]
    env:.qt.fixture.dropcopy.messages 3;
    d:.qt.fixture.dropcopy.decode env;
    ev:d`events;
    .qunit.assertEquals[count ev;count env;"one order_events row for each message"];
    .qunit.assertEquals[count d`dead;0;"nothing is dead-lettered"];
    .qunit.assertEquals[asc ev`offset;til count env;"the offsets are 0..n-1: no gap, no repeat"];
    .qunit.assertEquals[.qt.qpipe.job.dropcopy_decoder.gaps ev`offset;`long$();"and so no jump anywhere"]};

.qt.qpipe.job.dropcopy_decoder.test_every_row_is_what_the_source_reported:{[t]
    ev:(.qt.fixture.dropcopy.decode .qt.fixture.dropcopy.messages 3)`events;
    ref:.qt.qpipe.job.dropcopy_decoder.reference 3;
    cs:cols ref;
    .qunit.assertEquals[count ev;count ref;"as many rows as reports"];
    .qunit.assertEquals[.qt.qpipe.job.dropcopy_decoder.rounded cs#ev;.qt.qpipe.job.dropcopy_decoder.rounded ref;"every payload column, in order, as the source wrote it"]};

.qt.qpipe.job.dropcopy_decoder.test_the_provenance_names_the_record:{[t]
    env:.qt.fixture.dropcopy.messages 2;
    ev:(.qt.fixture.dropcopy.decode env)`events;
    .qunit.assertEquals[ev`topic;env`topic;"the topic"];
    .qunit.assertEquals[ev`offset;env`offset;"the offset"];
    .qunit.assertEquals[ev`broker_time;env`broker_time;"the broker's time: the report's SendingTime for the synthetic source"]};

/ #3472: the decoder publishes after the record arrived, so the row's own `time` (the plant's, later) is not the receipt. receipt_time is
/ the kafka_message record's `time`, on the first delivery and when a replayed batch is decoded after a restart.
.qt.qpipe.job.dropcopy_decoder.test_receipt_time_is_the_records_time_whenever_the_decoder_publishes:{[t]
    env:.qt.fixture.dropcopy.messages 2;
    ev:(.qt.fixture.dropcopy.decode env)`events;
    .qunit.assertEquals[ev`receipt_time;env`time;"receipt_time is the record's `time`, record for record"];
    late:update time:time+0D00:00:07 from env;
    ev2:(.qt.fixture.dropcopy.decode late)`events;
    .qunit.assertEquals[ev2`receipt_time;late`time;"whatever the record's time, the decoder's own clock never enters"];
    none:.qt.fixture.dropcopy.decode delete time from env;
    .qunit.assertEquals[(none`events)`receipt_time;(count env)#0Np;"a record with no `time` has a null receipt, never an invented one"]};

.qt.qpipe.job.dropcopy_decoder.test_a_redelivered_record_is_decoded_once:{[t]
    env:.qt.fixture.dropcopy.messages 2;
    .qt.fixture.dropcopy.ready `dropcopy_decoder;
    .qpipe.job.dropcopy_decoder.on_batch[`kafka_message;env];
    .qpipe.job.dropcopy_decoder.on_batch[`kafka_message;env];
    .qunit.assertEquals[count .qt.fixture.dropcopy.rows_of `order_events;count env;"the second delivery adds nothing"]};

/ Decode env, capturing the log lines the decoder writes.
.qt.qpipe.job.dropcopy_decoder.input:()
.qt.qpipe.job.dropcopy_decoder.out:()
.qt.qpipe.job.dropcopy_decoder.drive:{[] `.qt.qpipe.job.dropcopy_decoder.out set .qt.fixture.dropcopy.decode .qt.qpipe.job.dropcopy_decoder.input;}
.qt.qpipe.job.dropcopy_decoder.decode_logged:{[env]
    `.qt.qpipe.job.dropcopy_decoder.input set env;
    lines:.qt.support.captured_log[0b;.qt.qpipe.job.dropcopy_decoder.drive];
    (lines;.qt.qpipe.job.dropcopy_decoder.out)}

.qt.qpipe.job.dropcopy_decoder.test_a_malformed_message_is_counted_logged_dead_lettered_and_the_feed_goes_on:{[t]
    env:.qt.fixture.dropcopy.messages 1;
    bad:update payload:?[offset=1;ssr[;"|10=";"|10=9"] each payload;payload] from env;
    `.qetl.fix.counts set (`symbol$())!`long$();
    r:.qt.qpipe.job.dropcopy_decoder.decode_logged bad;
    lines:r 0;
    out:r 1;
    .qunit.assertEquals[count out`events;(count env)-1;"every message but the bad one is a row: the feed went on past it"];
    .qunit.assertEquals[(out`dead)`offset;enlist 1j;"the bad one is on record as a dead letter, by its offset"];
    .qunit.assertEquals[(out`dead)`reason;enlist `malformed;"as malformed"];
    .qunit.assertTrue[(first (out`dead)`detail) like "fix: bad_checksum: *";"with the refusal's name as its detail"];
    .qunit.assertEquals[(out`dead)`payload;enlist first (bad`payload) where bad[`offset]=1;"and the message exactly as received"];
    .qunit.assertEquals[.qetl.fix.counts;`accepted`bad_checksum!((count env)-1;1j);"counted by name"];
    warned:lines where `WARNING=lines[;0];
    .qunit.assertEquals[count warned;1;"logged once, at WARNING"];
    .qunit.assertEquals[(last first warned)`reason;`bad_checksum;"naming the refusal"]};

.qt.qpipe.job.dropcopy_decoder.test_a_record_that_is_not_fix_at_all_is_dead_lettered:{[t]
    env:.qt.fixture.dropcopy.messages 1;
    junk:update payload:enlist "not a fix message", offset:offset+100 from 1#env;
    out:.qt.fixture.dropcopy.decode env,junk;
    .qunit.assertEquals[(out`dead)`reason;enlist `malformed;"malformed"];
    .qunit.assertTrue[(first (out`dead)`detail) like "fix: *";"named by a refusal"];
    .qunit.assertEquals[count out`events;count env;"the rest decode"]};

.qt.qpipe.job.dropcopy_decoder.test_the_job_owns_the_three_drop_copy_topics:{[t]
    .qunit.assertEquals[asc .qetl.kafka.topic.owned `dropcopy_decoder;asc `uqf.dropcopy.crypto`uqf.dropcopy.file`uqf.dropcopy.synthetic;"a Kafka topic, a tailed log and the synthetic source"];
    .qunit.assertEquals[distinct exec output from .qetl.kafka.topic.registry where owner=`dropcopy_decoder;enlist `order_events;"all onto order_events"];
    .qunit.assertTrue[all (exec format from .qetl.kafka.topic.registry where owner=`dropcopy_decoder)=`fix;"read by the fix wire format"]};

.qt.qpipe.job.dropcopy_decoder.test_another_jobs_topic_is_not_decoded_here:{[t]
    env:.qt.fixture.dropcopy.messages 1;
    other:update topic:`uqf.client.flow from env;
    out:.qt.fixture.dropcopy.decode other;
    .qunit.assertEquals[(count out`events;count out`dead);0 0;"a topic another job owns is neither decoded nor dead-lettered here"]};

/ What tests/q/test_job_output_contracts.q drives: the synthetic source's records and one that is not FIX, so both order_events and the dead letters are published, held to the plant's shapes.
.qt.qpipe.job.dropcopy_decoder.contract_driver:{[]
    env:.qt.fixture.dropcopy.messages 1;
    junk:update offset:offset+100, payload:enlist "not a fix message" from 1#env;
    .qetl.job.stream.reset `dropcopy_decoder;
    .qpipe.job.dropcopy_decoder.on_batch[`kafka_message;env,junk];
    .qetl.job.stream.reset `dropcopy_decoder}

/ For tests/q/test_twins.q: no renaming, and where live equals batch is held.
.qt.qpipe.job.dropcopy_decoder.twin_renames:()!()
.qt.qpipe.job.dropcopy_decoder.twin_test:"tests/q/test_hdb_order_events_backfill.q: the live decoder and the worker over the same records, row for row"

/ Not scripted in tests/q/test_replay_equivalence.q.
.qt.qpipe.job.dropcopy_decoder.replay_excluded:"no time-based rule; replayed raw rows are held for on_replayed (test_a_restart_decodes_exactly_the_records_that_were_not_decoded)"

/ --- a restart --------------------------------------------------------------

/ The log a restarted decoder replays: five records, what the job published for them, then five more that arrived while it was down.
.qt.qpipe.job.dropcopy_decoder.restart_log:{[]
    env:.qt.fixture.dropcopy.messages 1;
    done:.qt.fixture.dropcopy.arrived (.qt.fixture.dropcopy.decode env 0 1 2 3 4)`events;
    ((`kafka_message;env 0 1 2 3 4);(`order_events;done);(`kafka_message;env 5 6 7 8 9))}

/ A transport that hands the job its log as a replay, and nothing else.
.qt.qpipe.job.dropcopy_decoder.replay_transport:{[replayed]
    `connect`publisher`subscribe`timer!(
        {[] };
        {[] .qt.fixture.dropcopy.recorder};
        {[replayed;tbls;h;replay] if[replay; {[h;m] h . m}[h] each replayed];}[replayed];
        {[n;p;f] })}

.qt.qpipe.job.dropcopy_decoder.test_a_restart_decodes_exactly_the_records_that_were_not_decoded:{[t]
    entries:.qt.qpipe.job.dropcopy_decoder.restart_log[];
    .qt.fixture.dropcopy.ready `dropcopy_decoder;
    .qetl.job.stream.start[`dropcopy_decoder;.qt.qpipe.job.dropcopy_decoder.replay_transport entries];
    ev:.qt.fixture.dropcopy.rows_of `order_events;
    .qunit.assertEquals[ev`offset;5 6 7 8 9j;"the five that arrived while it was down, and not the five it had published"];
    .qunit.assertEquals[(count .qpipe.job.dropcopy_decoder.held;count .qpipe.job.dropcopy_decoder.done);0 0;"nothing is left held"]};
