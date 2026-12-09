/ test_kafka_decoder.q - who decodes a record (.qt.qetl.kafka.decoder, #1481).
/ .
/ Every case is a way for two decoder jobs to disagree about a record: both
/ publish it (a duplicate), both dead-letter it (two reasons for one record),
/ or neither does (a silent drop). The decoding itself is test_kafka_flow.q's.


/ The topic registry is shared: a case that declares a topic puts it back.
.qt.qetl.kafka.decoder.registry_saved:()
.qt.qetl.kafka.decoder.beforeNamespace_load:{[] `.qt.qetl.kafka.decoder.registry_saved set .qetl.kafka.topic.registry;}
.qt.qetl.kafka.decoder.afterNamespace_restore:{[] `.qetl.kafka.topic.registry set .qt.qetl.kafka.decoder.registry_saved;}

/ Envelope rows, one per topic, all at partition 0 offset 5 - the coordinates are identical on purpose.
.qt.qetl.kafka.decoder.rows:{[topics]
    n:count topics;
    ([] topic:topics; partition:n#0j; offset:n#5j; msg_key:n#enlist ""; broker_time:n#2026.10.20D09:00:00.000000000; payload:n#enlist "{}")}

/ Claim a topic for a job, with the shared example mapping.
.qt.qetl.kafka.decoder.claim:{[topic;job] .qetl.kafka.topic.define[topic;`mapping`output`job!(`kafka_client_flow;`client_flow;job)]}

.qt.qetl.kafka.decoder.test_a_job_answers_only_for_the_topics_it_owns:{[t]
    .qt.qetl.kafka.decoder.claim[`example.a;`job_a];
    .qt.qetl.kafka.decoder.claim[`example.b;`job_b];
    r:.qt.qetl.kafka.decoder.rows[`example.a`example.b];
    .qunit.assertEquals[(.qetl.kafka.decoder.mine[`job_a;r])`topic;enlist `example.a;"job_a keeps its own"];
    .qunit.assertEquals[(.qetl.kafka.decoder.mine[`job_b;r])`topic;enlist `example.b;"and job_b its own"]};

.qt.qetl.kafka.decoder.test_only_the_catch_all_takes_a_topic_nobody_claimed:{[t]
    r:.qt.qetl.kafka.decoder.rows[enlist `example.unclaimed];
    .qunit.assertEquals[count .qetl.kafka.decoder.mine[`kafka_flow;r];1;"kafka_flow dead-letters it"];
    .qunit.assertEquals[count .qetl.kafka.decoder.mine[`job_a;r];0;"another decoder leaves it alone"]};

.qt.qetl.kafka.decoder.test_the_catch_all_leaves_a_claimed_topic_to_its_owner:{[t]
    .qt.qetl.kafka.decoder.claim[`example.a;`job_a];
    r:.qt.qetl.kafka.decoder.rows[enlist `example.a];
    .qunit.assertEquals[count .qetl.kafka.decoder.mine[`kafka_flow;r];0;"kafka_flow does not dead-letter what job_a maps"]};

.qt.qetl.kafka.decoder.test_every_record_is_answered_for_by_exactly_one_job:{[t]
    .qt.qetl.kafka.decoder.claim[`example.a;`job_a];
    .qt.qetl.kafka.decoder.claim[`example.b;`job_b];
    r:.qt.qetl.kafka.decoder.rows[`example.a`example.b`uqf.client.flow`example.unclaimed];
    n:sum {[r;j] count .qetl.kafka.decoder.mine[j;r]}[r] each `kafka_flow`job_a`job_b;
    .qunit.assertEquals[n;count r;"four records, four answers: none dropped, none doubled"]};

.qt.qetl.kafka.decoder.test_a_second_job_cannot_declare_an_owned_topic:{[t]
    .qt.qetl.kafka.decoder.claim[`example.a;`job_a];
    .qunit.assertThrows[.qt.qetl.kafka.decoder.claim[`example.a];`job_b;"*example.a is owned by job_a, not job_b*";
        "two jobs would both decode it"];
    .qunit.assertEquals[.qetl.kafka.topic.owned `job_a;enlist `example.a;"and the owner is unchanged"]};

/ A define with no job used to skip the ownership check (#1522) and upsert over the owner's entry.
.qt.qetl.kafka.decoder.test_a_define_with_no_job_cannot_take_over_an_owned_topic:{[t]
    .qt.qetl.kafka.decoder.claim[`example.a;`job_a];
    before:.qetl.kafka.topic.registry;
    .qunit.assertThrows[.qetl.kafka.topic.define[`example.a];`mapping`output!(`kafka_client_flow;`client_flow);"*example.a is owned by job_a, not a define with no job*";
        "an owner is named, and so is the lack of one"];
    .qunit.assertEquals[.qetl.kafka.topic.registry;before;"and the registry is untouched"];
    .qunit.assertEquals[.qetl.kafka.topic.owned `job_a;enlist `example.a;"job_a still owns it"];
    .qunit.assertThrows[.qetl.kafka.topic.define[`uqf.client.flow];`mapping`output!(`kafka_client_flow;`client_flow);"*owned by kafka_flow, not a define with no job*";
        "a topic the generated plan claims is protected the same way"];
    .qetl.kafka.topic.define[`example.free;`mapping`output!(`kafka_client_flow;`client_flow)];
    .qunit.assertEquals[.qetl.kafka.topic.define[`example.free;`mapping`output!(`kafka_client_flow;`client_flow)];`example.free;"two ownerless defines of one topic are still the test's own business"];
    .qunit.assertEquals[.qt.qetl.kafka.decoder.claim[`example.free;`job_c];`example.free;"and a job may claim an ownerless topic"]};

.qt.qetl.kafka.decoder.test_the_plan_agrees_with_the_declarations:{[t]
    / .qetl.load.topics is written from the files' text; the registry from running them.
    c:.qetl.load.topics;
    .qunit.assertEquals[(.qetl.kafka.topic.registry ([] topic:key c))`owner;value c;"the generated claims are the declared owners"]};

.qt.qetl.kafka.decoder.test_a_topic_the_plan_claims_cannot_be_taken_by_another_job:{[t]
    .qunit.assertThrows[.qt.qetl.kafka.decoder.claim[`uqf.client.flow];`job_a;"*owned by kafka_flow*";
        "the plan covers topics this process never loaded"]};

.qt.qetl.kafka.decoder.test_kafka_flow_is_a_whole_decoder:{[t]
    .qunit.assertEquals[.qetl.kafka.decoder.check `kafka_flow;`kafka_flow;"publishes what it decodes into, and the dead letters"]};

/ init gives a decoder job its state, empty and typed, in its own namespace:
/ two decoders never share marks, so neither drops the other's records as repeats.
.qt.qetl.kafka.decoder.test_init_gives_each_job_its_own_empty_state:{[t]
    .qunit.assertEquals[.qetl.kafka.decoder.init `qt_decoder_a;`qt_decoder_a;"returns the job"];
    .qetl.kafka.decoder.init `qt_decoder_b;
    ns:.qetl.job.stream.namespace each `qt_decoder_a`qt_decoder_b;
    got:{[ns] get each ` sv/: ns,/:.qetl.kafka.decoder.state_names} each ns;
    .qunit.assertEquals[first got;last got;"the same empty state for each"];
    .qunit.assertEquals[count each first got;0 0 0;"marks, held and done all empty"];
    .qunit.assertEquals[meta (first got) 1;meta .qetl.kafka.received 0#.qetl.kafka.envelope_empty;"held has the envelope's columns and the receipt `time`"];
    (` sv (first ns),`marks) set 1#.qetl.kafka.marks_empty;
    .qunit.assertEquals[count get ` sv (last ns),`marks;0;"and is the job's own"];
    {[ns] ![ns;();0b;.qetl.kafka.decoder.state_names]} each ns;}

/ kafka_flow and dropcopy_decoder both publish onto kafka_dead_letter and both read it back on a replay
/ (restore_from, #3162). Each counts as handled only the dead letters of its own topics, so neither marks
/ the other's records done - and a record of an unclaimed topic is kafka_flow's alone.
.qt.qetl.kafka.decoder.test_a_shared_dead_letter_table_is_read_back_by_topic_owner_only:{[t]
    dl:([] time:3#2026.10.20D09:00:00; topic:`uqf.dropcopy.synthetic`uqf.client.flow`example.unclaimed; partition:0 0 0j; offset:1 2 3j;
        msg_key:3#enlist ""; broker_time:3#2026.10.20D09:00:00; reason:`malformed`mapping`no_mapping; detail:3#enlist ""; payload:3#enlist "x");
    jobs:`dropcopy_decoder`kafka_flow;
    saved:{[j] get ` sv (.qetl.job.stream.namespace j),`done} each jobs;
    was:.qetl.job.stream.replaying;
    `.qetl.job.stream.replaying set 1b;
    {[dl;j] .qetl.kafka.decoder.put[j;`done;.qetl.kafka.coordinate_set 0#.qetl.kafka.envelope_empty];
        .qetl.kafka.decoder.on_batch[j;`kafka_dead_letter;dl]}[dl] each jobs;
    got:{[j] exec topic from 0!.qetl.kafka.decoder.var[j;`done]} each jobs;
    `.qetl.job.stream.replaying set was;
    {[j;d] .qetl.kafka.decoder.put[j;`done;d]}'[jobs;saved];
    .qunit.assertEquals[got 0;enlist `uqf.dropcopy.synthetic;"the drop-copy decoder takes its own dead letter only"];
    .qunit.assertEquals[asc got 1;`example.unclaimed`uqf.client.flow;"kafka_flow takes its own and the unclaimed one, never the drop copy's"]};
