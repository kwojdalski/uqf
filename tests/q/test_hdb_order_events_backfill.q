/ test_hdb_order_events_backfill.q - the order_events twin (.qt.qpipe.job.hdb_order_events_backfill, #3091).
/ .
/ The property a twin is held to: the live job and the batch agree ROW FOR ROW on the same records. Here the records
/ are the synthetic source's own, with the awkward ones added - a message that is not FIX, a bad checksum, a
/ redelivery, a record of another job's topic - because those are where a decoder and its twin part company: the
/ live job drops a redelivery by its marks and the batch by its coordinates, and both must dead-letter, not write,
/ what cannot be read.

.qt.qpipe.job.hdb_order_events_backfill.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";}
.qt.qpipe.job.hdb_order_events_backfill.afterNamespace_restore:{[] .qt.fixture.dropcopy.restore[];}

/ Every column but the plant's own stamp, sorted by the record's coordinates.
.qt.qpipe.job.hdb_order_events_backfill.same_rows:{[rows] `topic`partition`offset xasc (cols[rows] except `time)#rows}

/ The records with some of the awkward ones added.
.qt.qpipe.job.hdb_order_events_backfill.awkward:{[]
    env:.qt.fixture.dropcopy.messages 2;
    n:count env;
    junk:update offset:offset+n, payload:enlist "not a fix message" from 1#env;
    bad:update offset:offset+n+1, payload:ssr[;"|10=";"|10=9"] each payload from 1#env;
    other:update topic:`uqf.client.flow, offset:offset+n+2 from 1#env;
    again:env 3 4;
    env,junk,bad,other,again}

.qt.qpipe.job.hdb_order_events_backfill.test_the_batch_agrees_with_the_live_job_row_for_row:{[t]
    env:.qt.qpipe.job.hdb_order_events_backfill.awkward[];
    live:(.qt.fixture.dropcopy.decode env)`events;
    batch:.qpipe.job.hdb_order_events_backfill.rebuild env;
    .qunit.assertEquals[count live;count[env]-5;"the live job reads every record but the junk, the bad one, the other topic's and the two repeats"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_order_events_backfill.same_rows batch;.qt.qpipe.job.hdb_order_events_backfill.same_rows live;"the twin's rows are the live job's, column for column"]};

.qt.qpipe.job.hdb_order_events_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    env:.qt.qpipe.job.hdb_order_events_backfill.awkward[];
    live:(.qt.fixture.dropcopy.decode env)`events;
    .qunit.assertEquals[.qt.qpipe.job.hdb_order_events_backfill.same_rows .qpipe.job.hdb_order_events_backfill.rebuild env;.qt.qpipe.job.hdb_order_events_backfill.same_rows live;"live equals batch (the name is the one test_twins.q looks for; the series here is the decoded rows)"]};

.qt.qpipe.job.hdb_order_events_backfill.test_the_rows_carry_the_records_receipt_time:{[t]
    env:.qt.fixture.dropcopy.messages 1;
    batch:.qpipe.job.hdb_order_events_backfill.rebuild env;
    .qunit.assertEquals[batch`time;env`time;"`time` is the record's own stamp, in the record's order"];
    .qunit.assertEquals[batch`receipt_time;env`time;"`receipt_time` is the same stamp: our receipt of the raw record"];
    .qunit.assertEquals[cols batch;cols .qetl.plant.shape `order_events;"in order_events' columns"]};

/ #3472: the live decoder publishes a row LATER than its record arrived (here 2ms: `time` is the broker's time and four milliseconds, the record's
/ `time` its broker time and two), and the twin stamps `time` with the record's own receipt. The receipt a latency is measured to must not move.
.qt.qpipe.job.hdb_order_events_backfill.test_live_and_twin_measure_the_same_receipt_and_the_same_latency:{[t]
    env:.qt.qpipe.job.hdb_order_events_backfill.awkward[];
    live:.qt.fixture.dropcopy.arrived (.qt.fixture.dropcopy.decode env)`events;
    twin:.qpipe.job.hdb_order_events_backfill.rebuild env;
    key_:`topic`partition`offset;
    lv:key_ xasc live;
    tw:key_ xasc twin;
    .qunit.assertEquals[lv`receipt_time;tw`receipt_time;"the same receipt_time, record for record"];
    .qunit.assertEquals[lv`receipt_time;lv[`broker_time]+0D00:00:00.002;"the record's own time, not the decoder's"];
    .qunit.assertEquals[lv[`time]-lv`receipt_time;(count lv)#0D00:00:00.002;"live `time` is the decoder's publication, 2ms after the receipt"];
    .qunit.assertEquals[tw`time;tw`receipt_time;"the twin's `time` stays the record's own receipt"];
    lat:{[x] x:.qetl.job.stream.bars.assign[.qpipe.transform.order_latency.width;`time;`time`receipt_time`venue`source_time`sending_time#x];
        .qpipe.transform.order_latency.events x};
    lr:lat lv;
    tr:lat tw;
    .qunit.assertEquals[(cols[lr] except `time)#lr;(cols[tr] except `time)#tr;"venue_to_receipt and sending_to_receipt: the same bars, live and rebuilt"];
    v:first select from lr where metric=`venue_to_receipt;
    .qunit.assertEquals[v`max_latency;max (lv`receipt_time)-lv`source_time;"venue_to_receipt is receipt_time minus source_time"]};

.qt.qpipe.job.hdb_order_events_backfill.test_a_window_with_nothing_to_decode_is_empty_not_an_error:{[t]
    shape:.qetl.plant.shape `order_events;
    .qunit.assertEquals[.qpipe.job.hdb_order_events_backfill.rebuild 0#.qpipe.source.hdb_dropcopy_message.fixture[];shape;"no records"];
    other:update topic:`uqf.client.flow from .qpipe.source.hdb_dropcopy_message.fixture[];
    .qunit.assertEquals[.qpipe.job.hdb_order_events_backfill.rebuild other;shape;"only another job's topic"];
    junk:update payload:count[.qpipe.source.hdb_dropcopy_message.fixture[]]#enlist "x" from .qpipe.source.hdb_dropcopy_message.fixture[];
    .qunit.assertEquals[.qpipe.job.hdb_order_events_backfill.rebuild junk;shape;"only records that cannot be read"]};

/ --- the worker, on its fixture ------------------------------------------

.qt.qpipe.job.hdb_order_events_backfill.spec_for:{[from_ts;to_ts] `source_version`range_from`range_to!(`v1;from_ts;to_ts)}

.qt.qpipe.job.hdb_order_events_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_DROPCOPY_MESSAGE;""];
    .qetl.job.bounded.state.release_lock `hdb_order_events_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_order_events_backfill;
    `order_events set 0#.qetl.plant.shape `order_events;}

.qt.qpipe.job.hdb_order_events_backfill.tearDown_release:{[]
    .qpipe.job.hdb_order_events_backfill.cleanup[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    delete order_events from `.;}

.qt.qpipe.job.hdb_order_events_backfill.test_the_worker_writes_the_fixtures_rows_and_a_second_run_replaces_them:{[t]
    .qpipe.job.hdb_order_events_backfill.init .qt.qpipe.job.hdb_order_events_backfill.spec_for[2026.10.09D00:00;2026.10.10D00:00];
    r:.qpipe.job.hdb_order_events_backfill.run[];
    .qunit.assertEquals[(r`state;count order_events);(`completed;3);"three records decode: a new order, its fill, a reject"];
    .qunit.assertEquals[order_events`exec_id;("E1";"E2";"E3");"in the order they were received"];
    .qetl.job.bounded.state.clear_checkpoint `hdb_order_events_backfill;
    .qetl.job.bounded.state.release_lock `hdb_order_events_backfill;
    .qt.support.reset_coverage_ledger[];
    .qpipe.job.hdb_order_events_backfill.init .qt.qpipe.job.hdb_order_events_backfill.spec_for[2026.10.09D00:00;2026.10.10D00:00];
    .qpipe.job.hdb_order_events_backfill.run[];
    .qunit.assertEquals[count order_events;3;"writing the window again replaces its rows, it does not add to them"]};

.qt.qpipe.job.hdb_order_events_backfill.test_the_worker_is_the_decoders_twin_keyed_by_the_records_coordinates:{[t]
    d:.qetl.job.bounded.def `hdb_order_events_backfill;
    .qunit.assertEquals[(d`twin_of;d`dataset;d`target_key);(`dropcopy_decoder;`order_events;`topic`partition`offset`broker_time);"declared as the decoder's twin, keyed by (topic;partition;offset;broker_time)"]};

/ A producer that restarted numbers its offsets from 0 again: the synthetic source before a restart (parent 0 at 10:00) and after it
/ (parent 1 at 11:00). The decoder keeps both runs, told apart by the broker's time; so must the twin's key, and each row its own record's stamp.
.qt.qpipe.job.hdb_order_events_backfill.test_a_restarted_producers_records_keep_their_own_rows_and_stamps:{[t]
    run:{[t0;n] update time:broker_time+0D00:00:00.002 from .qpipe.job.dropcopy_synth.envelope[.qpipe.job.dropcopy_synth.parent[`xsim;`BTC;t0;62000f;62001f;n];0]};
    km:select time, topic, partition, offset, broker_time, payload from run[2026.10.09D10:00;0],run[2026.10.09D11:00;1];
    r:.qpipe.job.hdb_order_events_backfill.rebuild km;
    .qunit.assertEquals[count r;count km;"every record is a row, the second run's offsets repeating the first's"];
    k:(.qetl.job.bounded.def `hdb_order_events_backfill)`target_key;
    w:.qetl.io.resolve[`upsert;0#r;r;`row_key`target!(k;`order_events)];
    .qunit.assertEquals[count w;count km;"and the write's upsert by the twin's key keeps them all"];
    .qunit.assertEquals[r`time;r[`broker_time]+0D00:00:00.002;"each row stamped with its own record's receipt time"]};

/ --- the source's query, against a stand-in HDB -----------------------------

.qt.qpipe.job.hdb_order_events_backfill.sent:()

/ A handle that runs each query here, recording what it was sent.
.qt.qpipe.job.hdb_order_events_backfill.hdb:{[msg] .qt.qpipe.job.hdb_order_events_backfill.sent,:enlist 1_msg; value msg}

/ Run f with the HDB's kafka_message in place, date-partitioned, and put back what was there.
.qt.qpipe.job.hdb_order_events_backfill.with_kafka_message:{[tbl;f]
    had:$[`kafka_message in key `.; (1b;get `kafka_message); (0b;::)];
    `kafka_message set tbl;
    r:@[f;::;{[e] `threw,e}];
    $[first had; `kafka_message set last had; ![`.;();0b;enlist `kafka_message]];
    r}

.qt.qpipe.job.hdb_order_events_backfill.test_a_window_reads_the_drop_copy_records_half_open_on_time:{[t]
    fx:.qpipe.source.hdb_dropcopy_message.fixture[];
    both:fx,update topic:`uqf.client.flow from 1#fx;
    tbl:update date:`date$time, msg_key:count[both]#enlist "" from both;
    r:.qt.qpipe.job.hdb_order_events_backfill.with_kafka_message[tbl;{.qpipe.source.hdb_dropcopy_message.query[.qt.qpipe.job.hdb_order_events_backfill.hdb;2026.10.09D10:00:00.103000000;2026.10.09D10:00:02.002000000]}];
    .qunit.assertEquals[r`time;(.qpipe.source.hdb_dropcopy_message.fixture[])[`time] 0 1 2 3 4;"the window's records, the lower bound in and the upper out"];
    .qunit.assertFalse[`uqf.client.flow in r`topic;"and only drop-copy topics"];
    .qunit.assertEquals[cols r;.qpipe.source.hdb_dropcopy_message.columns;"the columns the source declares"]};

/ A site's own drop-copy topic, declared for the decoder under any name, is read too: the
/ query asks for the topics the decoder owns, not a uqf.dropcopy.* prefix (#3199).
.qt.qpipe.job.hdb_order_events_backfill.test_a_topic_declared_for_the_decoder_is_read_whatever_its_name:{[t]
    reg:.qetl.kafka.topic.registry;
    .qetl.kafka.topic.define[`venue.xsim.execreports;`mapping`output`format`job!(`dropcopy_fix_map;`order_events;`fix;`dropcopy_decoder)];
    fx:update topic:`venue.xsim.execreports from 1#.qpipe.source.hdb_dropcopy_message.fixture[];
    r:.qt.qpipe.job.hdb_order_events_backfill.with_kafka_message[update date:`date$time, msg_key:count[fx]#enlist "" from fx;{.qpipe.source.hdb_dropcopy_message.query[.qt.qpipe.job.hdb_order_events_backfill.hdb;2026.10.09D00:00;2026.10.10D00:00]}];
    `.qetl.kafka.topic.registry set reg;
    .qunit.assertEquals[r`topic;enlist `venue.xsim.execreports;"the venue's topic is in the window"]};

/ #3341 (ETLSRC3-3): the source read the topics the plan says the decoder claims, the worker kept only the ones
/ this process declared - so a claimed topic declared by a bundle not loaded here was fetched, dropped and the window
/ covered with no rows. One topic set now, and a record the decoder has no declaration for is refused by name.
.qt.qpipe.job.hdb_order_events_backfill.test_a_claimed_topic_this_process_has_no_declaration_for_is_refused_not_dropped:{[t]
    had:`topics in key `.qetl.load;
    plan:$[had; .qetl.load.topics; (`symbol$())!`symbol$()];
    .qetl.load.topics:plan,(enlist `site.venue.fix)!enlist `dropcopy_decoder;
    fx:update topic:`site.venue.fix from .qpipe.source.hdb_dropcopy_message.fixture[] where topic=`uqf.dropcopy.synthetic;
    .qunit.assertThrows[.qpipe.job.hdb_order_events_backfill.rebuild;fx;
        "hdb_order_events_backfill: the window holds records of site.venue.fix, which dropcopy_decoder claims but this process has no declaration for - load the bundle or site file that declares the topic";
        "refused, naming the topic, rather than covered with no rows"];
    $[had; .qetl.load.topics:plan; ![`.qetl.load;();0b;enlist `topics]];}

.qt.qpipe.job.hdb_order_events_backfill.test_the_live_inputs_satisfy_the_contract_as_the_fixture_does:{[t]
    fx:.qpipe.source.hdb_dropcopy_message.fixture[];
    r:.qt.qpipe.job.hdb_order_events_backfill.with_kafka_message[update date:`date$time, msg_key:count[fx]#enlist "" from fx;{.qpipe.source.hdb_dropcopy_message.query[.qt.qpipe.job.hdb_order_events_backfill.hdb;2026.10.09D00:00;2026.10.10D00:00]}];
    .qunit.assertTrue[.qetl.source.validate[`hdb_dropcopy_message;r];"the query's rows are the source's declared columns and types"];
    .qunit.assertEquals[r;select from fx where topic in .qpipe.job.dropcopy_decoder.topics[];"and, over the fixture's day, the fixture's records of the topics the decoder owns"]};

/ The facts hook is handed the transformed rows only: it reports the rows a window became, as it says, and claims no count of records it
/ never saw (#3264 ETLSRC-17).
.qt.qpipe.job.hdb_order_events_backfill.test_the_facts_report_the_rows_the_window_became:{[t]
    f:.qpipe.job.hdb_order_events_backfill.facts .qpipe.job.hdb_order_events_backfill.rebuild .qpipe.source.hdb_dropcopy_message.fixture[];
    .qunit.assertEquals[f;(enlist `rows)!enlist 3;"three rows, from six records"]};
