/ test_stream_replay_guard.q - a batch that cannot be applied while a job catches
/ up from a log is quarantined and the catch-up carries on (#2195); a job that
/ is no longer subscribed says so at its next beat (#2201); and a logged
/ message is named by the schema its log was written under (#2195).
/ .
/ The fake transport delivers a log the way a runner does, as (table; rows)
/ through the handler start gives it, so what is tested is the shell's guard,
/ not a mock of it.

/ A log of four batches, the second of which on_batch rejects.
.qt.qetl.stream_replay_guard.log:{[]
    mk:{[s;q] ([] time:enlist .z.p; sym:enlist s; qty:enlist q)};
    ((`fills;mk[`EURUSD;1f]);(`fills;mk[`GBPUSD;0n]);(`fills;mk[`USDJPY;3f]);(`fills;mk[`AUDUSD;4f]))}

.qt.qetl.stream_replay_guard.define:{[]
    .qt.qetl.stream_replay_guard.undefine[];
    `.qpipe.job.rpg.book set ([] sym:`symbol$(); qty:`float$());
    `.qpipe.job.rpg.on_batch set {[t;x] if[any null x`qty; '"bad qty"]; `.qpipe.job.rpg.book insert (`sym`qty#x);};
    .qetl.job.stream.define[`rpg;`procname`subscribe_to`outputs`on_batch`replay`state!(`rpg1;enlist `fills;enlist `rpg_out;.qpipe.job.rpg.on_batch;1b;enlist `book)];
    `.qetl.job.stream.quarantined set 0#.qetl.job.stream.quarantined;
    .qetl.job.stream.quarantine_count:(enlist `rpg) _ .qetl.job.stream.quarantine_count;
    delete from `.qetl.stream_health.batches where job=`rpg;}

.qt.qetl.stream_replay_guard.undefine:{[]
    `.qetl.job.stream.jobs set (enlist `rpg) _ .qetl.job.stream.jobs;
    `.qetl.job.stream.procnames set (enlist `rpg1) _ .qetl.job.stream.procnames;
    `.qetl.job.stream.trapping set 0b;
    `.qetl.job.stream.replaying set 0b;}

/ A transport replaying `msgs` through the handler start gives it, a rejected message included.
.qt.qetl.stream_replay_guard.transport:{[msgs;subscribed]
    `connect`publisher`subscribe`timer`recovery`subscribed!(
        {[] };
        {[unused] {[t;x] count x}};
        {[msgs;tbls;h;replay] if[replay; {[h;m] h . m}[h] each msgs];}[msgs];
        {[n;p;f] };
        0b;
        subscribed)}

.qt.qetl.stream_replay_guard.test_a_poison_batch_is_quarantined_and_the_replay_continues:{[t]
    .qt.qetl.stream_replay_guard.define[];
    .qetl.job.stream.start[`rpg;.qt.qetl.stream_replay_guard.transport[.qt.qetl.stream_replay_guard.log[];{[] 1b}]];
    .qunit.assertEquals[exec sym from .qpipe.job.rpg.book;`EURUSD`USDJPY`AUDUSD;
        "the batches after the rejected one are applied, as they were live"];
    q:.qetl.job.stream.quarantined;
    .qunit.assertEquals[(count q;first q`table;first q`position;first q`error);(1;`fills;2;"bad qty");
        "one batch quarantined, with its table, its position in the log and the error"];
    .qunit.assertEquals[(first q`rows)`sym;enlist `GBPUSD;"the quarantine holds the rows"];
    .qunit.assertEquals[.qetl.stream_health.of[`rpg]`failed;1;"and the failure is counted, so the job does not read healthy"];
    .qunit.assertFalse[.qetl.job.stream.trapping;"trapping ends with the replay: a live failure raises as before"];
    .qt.qetl.stream_replay_guard.undefine[]};

/ The guard's header promises the next beat shows the job failing. The session
/ opened after the replay took the replay's failures as already seen, so every
/ beat wrote "failing":false and no gap was ever recorded (#2895).
.qt.qetl.stream_replay_guard.test_a_batch_quarantined_in_the_replay_reads_failing_at_the_first_beat:{[t]
    .qt.qetl.stream_replay_guard.define[];
    .qetl.job.stream.start[`rpg;.qt.qetl.stream_replay_guard.transport[.qt.qetl.stream_replay_guard.log[];{[] 1b}]];
    .qetl.uptime.beat[];
    got:.j.k first read0 hsym `$.qetl.status.status_dir[],"/stream_health_rpg.txt";
    open_:exec count i from .qetl.uptime.sessions[] where session in .qetl.uptime.mine, job=`rpg, last_seen>started_at;
    .qt.qetl.stream_replay_guard.undefine[];
    .qunit.assertTrue[got`failing;"the health file says failing, so uqs status does"];
    .qunit.assertEquals[open_;0;"and the session that began over the lost batch claims no time up"]};

.qt.qetl.stream_replay_guard.test_a_live_batch_that_fails_still_raises:{[t]
    .qt.qetl.stream_replay_guard.define[];
    .qetl.job.stream.start[`rpg;.qt.qetl.stream_replay_guard.transport[();{[] 1b}]];
    .qunit.assertThrows[{[x] .qetl.job.stream.tolerant[`rpg;.qetl.job.stream.handler`rpg;`fills;x]};.qt.qetl.stream_replay_guard.log[][1;1];"bad qty";
        "live, the error reaches the caller"];
    .qt.qetl.stream_replay_guard.undefine[]};

.qt.qetl.stream_replay_guard.test_a_job_that_restarts_against_the_same_log_starts_again:{[t]
    .qt.qetl.stream_replay_guard.define[];
    tr:.qt.qetl.stream_replay_guard.transport[.qt.qetl.stream_replay_guard.log[];{[] 1b}];
    .qetl.job.stream.start[`rpg;tr];
    `.qpipe.job.rpg.book set 0#.qpipe.job.rpg.book;
    .qetl.job.stream.start[`rpg;tr];
    .qunit.assertEquals[count .qpipe.job.rpg.book;3;"the second start replays the same poison message and comes up with the same state"];
    .qt.qetl.stream_replay_guard.undefine[]};

.qt.qetl.stream_replay_guard.test_an_unsubscribed_job_is_recorded_failing_at_its_beat:{[t]
    delete from `.qetl.stream_health.batches where job=`rpgw;
    .qunit.assertTrue[.qetl.job.stream.watch_subscription[`rpgw;enlist[`subscribed]!enlist {[] 1b}];"subscribed: nothing recorded"];
    .qunit.assertEquals[.qetl.stream_health.of[`rpgw]`failed;0;"healthy"];
    .qunit.assertFalse[.qetl.job.stream.watch_subscription[`rpgw;enlist[`subscribed]!enlist {[] 0b}];"inactive subscription reported"];
    .qunit.assertEquals[(.qetl.stream_health.of[`rpgw]`failed;.qetl.stream_health.of[`rpgw]`last_error);
        (1;"not subscribed: the tickerplant subscription is inactive");"counted as a failed beat, with the reason"];
    .qunit.assertTrue[.qetl.job.stream.watch_subscription[`rpgw;()!()];"a transport that cannot say is taken as subscribed"]};

/ --- naming a logged message from the schema its log was written under ----

.qt.qetl.stream_replay_guard.old:([] time:`timestamp$(); sym:`symbol$(); qty:`float$())
.qt.qetl.stream_replay_guard.new:([] time:`timestamp$(); sym:`symbol$(); qty:`float$(); venue:`symbol$())

.qt.qetl.stream_replay_guard.test_messages_are_named_by_the_schema_they_were_written_under:{[t]
    cands:(.qt.qetl.stream_replay_guard.old;.qt.qetl.stream_replay_guard.new);
    ts:enlist 2026.11.06D10:00:00;
    r1:.qtorq.name_columns[cands;0;(ts;enlist `EURUSD;enlist 1f)];
    .qunit.assertEquals[(r1 0;cols r1 1);(0;`time`sym`qty);"a message of three columns is the old schema's"];
    r2:.qtorq.name_columns[cands;r1 0;(ts;enlist `EURUSD;enlist 1f;enlist `lp)];
    .qunit.assertEquals[(r2 0;cols r2 1);(1;`time`sym`qty`venue);"four columns, the new schema's"];
    .qunit.assertThrows[.qtorq.name_columns[cands;0;];(ts;enlist 1f);"*no schema recorded*";
        "a shape no recorded schema describes is refused, never padded or truncated"];
    .qunit.assertThrows[.qtorq.name_columns[cands;1;];(ts;enlist `EURUSD;enlist 1f);"*no schema recorded*";
        "and the search never goes back past the schema already in force"]};

/ A resubscription's replay delivers only what is newer than the last message received.
.qt.qetl.stream_replay_guard.test_a_resubscription_replay_delivers_each_message_once:{[t]
    .qtorq.sub_cands[`fills]:enlist .qt.qetl.stream_replay_guard.old;
    .qtorq.sub_sch_at[`fills]:0;
    `.qt.qetl.stream_replay_guard.got set ();
    h:{[t;x] `.qt.qetl.stream_replay_guard.got set .qt.qetl.stream_replay_guard.got,exec qty from x};
    tm:{[n] 2026.11.06D10:00:00+(n*0D00:00:01)};
    msg:{[tm;n] (enlist tm n;enlist `EURUSD;enlist "f"$n)}[tm];
    `.qtorq.sub_hwm set (enlist `fills)!enlist tm 0;
    `.qtorq.sub_since set (`symbol$())!`timestamp$();
    .qtorq.sub_upd[`rpg;h;`fills;msg 1];
    `.qtorq.sub_since set .qtorq.sub_hwm;
    / the outage: the log holds 0 and 1 (received) and 2 and 3 (missed); 1 was received, so hwm is 1
    .qtorq.sub_upd[`rpg;h;`fills;msg 0];
    .qtorq.sub_upd[`rpg;h;`fills;msg 1];
    .qtorq.sub_upd[`rpg;h;`fills;msg 2];
    .qtorq.sub_upd[`rpg;h;`fills;msg 3];
    `.qtorq.sub_since set (`symbol$())!`timestamp$();
    .qunit.assertEquals[.qt.qetl.stream_replay_guard.got;1 2 3f;"the received message once, the missed ones once, the replayed duplicates not at all"];
    .qunit.assertEquals[.qtorq.sub_hwm`fills;tm 3;"and the high-water mark is the last message"]};

/ --- a failed resubscription is retried, with backoff (#2214) ---------------

/ The plant handle, a function standing in for one: it cannot answer the schema query, so the schema falls back to the current table.
.qt.qetl.stream_replay_guard.plant:{[q] $[10h=type q; '"no plant"; 0#.qt.qetl.stream_replay_guard.old]}

/ TorQ's .sub, as far as the tick touches it: the subscriptions table and a subscribe that fails on its first call
/ and then delivers the log (messages 0 to 3, 0 already received) and marks the subscription active.
.qt.qetl.stream_replay_guard.sub_double:{[]
    `.qt.qetl.stream_replay_guard.calls set 0;
    `.sub.SUBSCRIPTIONS set ([] procname:enlist `stp1; proctype:enlist `segmentedtickerplant; w:enlist 7i; table:enlist `fills; instruments:enlist `; createdtime:enlist 2026.11.06D10:00:00; active:enlist 0b);
    `.sub.subscribe set {[t;insts;setschema;replaylog;proc]
        `.qt.qetl.stream_replay_guard.calls set 1+.qt.qetl.stream_replay_guard.calls;
        if[1=.qt.qetl.stream_replay_guard.calls; '"plant not ready"];
        tm:{[n] 2026.11.06D10:00:00+(n*0D00:00:01)};
        {[tm;n] .qtorq.sub_upd[`rpg;{[t;x] `.qt.qetl.stream_replay_guard.got set .qt.qetl.stream_replay_guard.got,exec qty from x};`fills;(enlist tm n;enlist `EURUSD;enlist "f"$n)]}[tm] each 0 1 2 3;
        update active:1b from `.sub.SUBSCRIPTIONS;
        `ok};}

.qt.qetl.stream_replay_guard.test_a_failed_resubscription_is_retried_until_it_succeeds_and_delivers_once:{[t]
    .qt.qetl.stream_replay_guard.define[];
    saved:@[get;`.sub.subscribe;{::}];
    savedsubs:@[get;`.sub.SUBSCRIPTIONS;{::}];
    .qt.qetl.stream_replay_guard.sub_double[];
    `.qt.qetl.stream_replay_guard.got set ();
    `.qtorq.sub_cands set (`symbol$())!();
    `.qtorq.sub_sch_at set (`symbol$())!`long$();
    `.qtorq.sub_job set `rpg;
    `.qtorq.sub_handle set `.qt.qetl.stream_replay_guard.h;
    `.qt.qetl.stream_replay_guard.h set .qt.qetl.stream_replay_guard.plant;
    `.qtorq.sub_failures set (`symbol$())!`long$();
    `.qtorq.sub_next_try set (`symbol$())!`timestamp$();
    / message 0 was received before the outage
    `.qtorq.sub_hwm set (enlist `fills)!enlist 2026.11.06D10:00:00;
    beat:{[] .qetl.job.stream.watch_subscription[`rpgw;enlist[`subscribed]!enlist {[] all exec active from .sub.SUBSCRIPTIONS}]};
    delete from `.qetl.stream_health.batches where job=`rpgw;
    / the tick after the plant came back: the resubscription throws
    .qunit.assertEquals[.qtorq.sub_retry_tick[];enlist `fills;"an inactive subscription on an open handle is attempted"];
    .qunit.assertEquals[.qt.qetl.stream_replay_guard.calls;1;"once"];
    .qunit.assertFalse[beat[];"the beat reports the job failing while the resubscription has not succeeded"];
    .qunit.assertEquals[.qtorq.sub_failures`fills;1;"one failure recorded"];
    / backoff: the very next tick does not hammer the plant
    .qunit.assertEquals[.qtorq.sub_retry_tick[];`symbol$();"nothing is due inside the backoff"];
    .qunit.assertEquals[.qt.qetl.stream_replay_guard.calls;1;"so no second attempt yet"];
    / the backoff doubles, up to its cap
    .qtorq.sub_note_failure `fills;
    .qunit.assertEquals[.qtorq.sub_next_try[`fills]>.z.p+0D00:00:20;1b;"a second failure waits longer than a period"];
    .qtorq.sub_next_try[`fills]:.z.p-0D00:00:01;
    .qunit.assertEquals[.qtorq.sub_retry_tick[];enlist `fills;"once the backoff has elapsed it is attempted again"];
    .qunit.assertEquals[.qt.qetl.stream_replay_guard.calls;2;"the second attempt"];
    .qunit.assertTrue[beat[];"and the beat reports the subscription again"];
    .qunit.assertEquals[.qt.qetl.stream_replay_guard.got;1 2 3f;"the outage's messages are delivered exactly once"];
    .qunit.assertEquals[(count .qtorq.sub_failures;count .qtorq.sub_next_try);0 0;"success clears the backoff"];
    .qunit.assertEquals[.qtorq.sub_retry_tick[];`symbol$();"an active subscription is left alone"];
    / a closed handle is TorQ's .servers.retry's to reopen, not the tick's
    update active:0b from `.sub.SUBSCRIPTIONS;
    `.qt.qetl.stream_replay_guard.h set 999i;
    .qunit.assertEquals[.qtorq.sub_retry_tick[];`symbol$();"nothing is attempted over a closed handle"];
    $[saved~(::); delete subscribe from `.sub; `.sub.subscribe set saved];
    $[savedsubs~(::); delete SUBSCRIPTIONS from `.sub; `.sub.SUBSCRIPTIONS set savedsubs];
    .qt.qetl.stream_replay_guard.undefine[]};

/ Two inactive subscriptions, `gone and `fills, after a plant restart, with TorQ's .sub as the tick
/ touches it: a subscribe that fails for `gone and, for `fills, records the subscription the way TorQ's
/ updatesubscriptions does - deleting EVERY inactive row before it adds its own. `plant` stands in for
/ the plant handle. Runs `f` and puts TorQ's .sub back.
.qt.qetl.stream_replay_guard.two_tables:{[plant;f]
    saved:@[get;`.sub.subscribe;{::}];
    savedsubs:@[get;`.sub.SUBSCRIPTIONS;{::}];
    `.sub.SUBSCRIPTIONS set ([] procname:`stp1`stp1; proctype:2#`segmentedtickerplant; w:7 7i; table:`gone`fills; instruments:2#`; createdtime:2#2026.11.06D10:00:00; active:00b);
    `.sub.subscribe set {[t;insts;setschema;replaylog;proc]
        if[t~`gone; '"transient"];
        delete from `.sub.SUBSCRIPTIONS where not active;
        `.sub.SUBSCRIPTIONS insert (proc`procname;proc`proctype;7i;t;`;.z.p;1b);
        `ok};
    `.qtorq.sub_cands set (`symbol$())!();
    `.qtorq.sub_sch_at set (`symbol$())!`long$();
    `.qtorq.sub_job set `rpg;
    `.qtorq.sub_handle set `.qt.qetl.stream_replay_guard.h;
    `.qt.qetl.stream_replay_guard.h set plant;
    `.qtorq.sub_failures set (`symbol$())!`long$();
    `.qtorq.sub_next_try set (`symbol$())!`timestamp$();
    `.qtorq.sub_hwm set (`symbol$())!`timestamp$();
    r:@[f;::;{[e] `threw,e}];
    $[saved~(::); delete subscribe from `.sub; `.sub.subscribe set saved];
    $[savedsubs~(::); delete SUBSCRIPTIONS from `.sub; `.sub.SUBSCRIPTIONS set savedsubs];
    r}

.qt.qetl.stream_replay_guard.test_a_failed_resubscription_is_still_retried_after_another_tables_succeeds:{[t]
    .qt.qetl.stream_replay_guard.define[];
    r:.qt.qetl.stream_replay_guard.two_tables[.qt.qetl.stream_replay_guard.plant;{[]
        .qtorq.sub_retry_tick[];
        (exec table from .sub.SUBSCRIPTIONS where not active;exec table from .sub.SUBSCRIPTIONS where active;.qtorq.sub_failures)}];
    .qunit.assertEquals[r 0;enlist `gone;"the failed table keeps its inactive row, so the next tick retries it"];
    .qunit.assertEquals[r 1;enlist `fills;"the other table is subscribed"];
    .qunit.assertEquals[r 2;(enlist `gone)!enlist 1;"and the failure is recorded for its backoff"];
    .qt.qetl.stream_replay_guard.undefine[]};

.qt.qetl.stream_replay_guard.test_a_table_the_plant_cannot_answer_for_fails_alone:{[t]
    .qt.qetl.stream_replay_guard.define[];
    / no stpmeta, and no table `gone on the restarted plant: its current-table fallback throws too
    plant:{[q] $[10h=type q; '"no plant"; `gone~last q; '"gone"; 0#.qt.qetl.stream_replay_guard.old]};
    `.sub.subscribe set {[t;insts;setschema;replaylog;proc] `ok};
    r:.qt.qetl.stream_replay_guard.two_tables[plant;{[]
        a:.qtorq.sub_retry_tick[];
        (a;exec table from .sub.SUBSCRIPTIONS where active;.qtorq.sub_failures)}];
    .qunit.assertEquals[r 0;`gone`fills;"the tick attempts both tables"];
    .qunit.assertEquals[r 1;enlist `fills;"the table after the one that failed is still resubscribed"];
    .qunit.assertEquals[r 2;(enlist `gone)!enlist 1;"the table the plant cannot answer for is a failure with backoff"];
    .qt.qetl.stream_replay_guard.undefine[]};

.qt.qetl.stream_replay_guard.test_a_job_without_replay_starts_its_mark_at_the_plants_clock:{[t]
    saved:@[get;`.eodtime.dailyadj;{::}];
    savedcp:@[get;`.proc.cp;{::}];
    / a plant west of UTC on -localtime (.proc.cp is .z.P), stamping in a data time zone two hours on
    `.proc.cp set {.z.p-0D05:00};
    `.eodtime.dailyadj set 0D02:00;
    / the plant handle, a function evaluating the query where the plant would
    .qtorq.sub_start_hwm[{[q] value q};enlist `quote];
    hwm:.qtorq.sub_hwm`quote;
    $[saved~(::); ![`.eodtime;();0b;enlist `dailyadj]; `.eodtime.dailyadj set saved];
    $[savedcp~(::); ![`.proc;();0b;enlist `cp]; `.proc.cp set savedcp];
    `.qtorq.sub_hwm set (`symbol$())!`timestamp$();
    .qunit.assertTrue[hwm within (.z.p-0D03:01;.z.p-0D02:59);"the mark is the plant's stamp clock, not this process's"]};

/ The runner's own status directory, so a quarantine file and an uptime session are written somewhere writable.
.qt.qetl.stream_replay_guard.beforeNamespace_isolate_status:{[] setenv[`UQF_STATUS_DIR;"build/test-status-stream-replay-guard"];}

/ The schemas the plant recorded with the day's logs are what replayed messages are named by.
.qt.qetl.stream_replay_guard.test_the_recorded_schemas_of_the_days_logs_are_loaded_oldest_first:{[t]
    root:"build/test-stream-replay-guard";
    day:root,"/stp1_2026.11.06";
    system"mkdir -p ",day;
    ds:{[tm] enlist[`fills]!enlist tm};
    (hsym `$day,"/stpmeta") set ([] seq:1 2i; logname:`:a`:b; tbls:(enlist `fills;enlist `fills);
        schema:(ds .qt.qetl.stream_replay_guard.old;ds .qt.qetl.stream_replay_guard.new));
    plant:{[root;day;q] $[10h=type q; (hsym `$root;`stp1;hsym `$day); 0#.qt.qetl.stream_replay_guard.new]}[root;day];
    .qtorq.sub_load_schemas[plant;enlist `fills];
    .qunit.assertEquals[count each cols each .qtorq.sub_cands[`fills];3 4;"one schema per log, in the order the plant opened them"];
    .qunit.assertEquals[.qtorq.sub_sch_at`fills;0;"and the search starts at the first"];
    / a plant that cannot say falls back to its current table, as before
    .qtorq.sub_load_schemas[{[q] $[10h=type q; '"no plant"; 0#.qt.qetl.stream_replay_guard.new]};enlist `fills];
    .qunit.assertEquals[count each cols each .qtorq.sub_cands[`fills];enlist 4;"the plant's current table when the logs' schemas cannot be read"]};

/ #3153 STREAM-12: every quarantined batch was kept whole in memory and the job's
/ whole quarantine rewritten to disk with each one - unbounded memory, quadratic
/ I/O, on exactly the day a systematic error fails every batch. Past the cap a
/ batch is counted and logged, not listed (#3261: a row per batch still grew
/ without bound), and the file is left alone.
.qt.qetl.stream_replay_guard.test_a_quarantine_past_its_cap_keeps_no_more_rows:{[t]
    .qt.qetl.stream_replay_guard.define[];
    cap:.qetl.job.stream.quarantine_cap;
    `.qetl.job.stream.quarantine_cap set 2;
    f:hsym `$.qetl.status.status_dir[],"/stream_quarantine_rpg";
    b:([] qty:1 2 3f);
    lines:.qt.support.captured_log[0b] {[b;unused] `.qt.qetl.stream_replay_guard.counted set .qetl.job.stream.quarantine[`rpg;`fills;;"bad qty";b] each 1 2 3 4}[b];
    on_disk:get f;
    held:exec rows from .qetl.job.stream.quarantined where job=`rpg;
    `.qetl.job.stream.quarantine_cap set cap;
    .qt.qetl.stream_replay_guard.undefine[];
    .qunit.assertEquals[.qt.qetl.stream_replay_guard.counted;1 2 3 4;"every batch is counted"];
    .qunit.assertEquals[count each held;3 3;"only the first two are kept, with their rows"];
    .qunit.assertEquals[count on_disk;2;"and the file is as it was at the cap"];
    .qunit.assertEquals[count where (lines[;2]) like "quarantine full*";1;"which is said once"]};
