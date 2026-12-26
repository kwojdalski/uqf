/ test_uptime.q - .qetl.uptime: when a streaming job was up, and the gaps
/ between (#630).


.qt.qetl.uptime.dir:"build/test-uptime"
.qt.qetl.uptime.t0:2026.09.13D00:00:00.000000000
.qt.qetl.uptime.h:{[n] .qt.qetl.uptime.t0+(n*0D01:00)}

/ A clean table and directory per test, and THIS process's sessions
/ forgotten, so no test beats another's rows.
.qt.qetl.uptime.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.uptime.dir];
    system"rm -rf ",.qt.qetl.uptime.dir;
    system"mkdir -p ",.qt.qetl.uptime.dir;
    delete etl_stream_uptime from `.;
    `.qetl.uptime.mine set 0#0Ng;
    `.qetl.uptime.own set 0#.qetl.uptime.own;
    `.qetl.uptime.failed_seen set (`symbol$())!`long$();
    delete from `.qetl.stream_health.batches;
    }

.qt.qetl.uptime.tearDown_fresh:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    delete etl_stream_uptime from `.;
    `.qetl.uptime.mine set 0#0Ng;
    `.qetl.uptime.own set 0#.qetl.uptime.own;
    `.qetl.uptime.failed_seen set (`symbol$())!`long$();
    delete from `.qetl.stream_health.batches;
    }

/ A session that ran from hour a to hour b.
.qt.qetl.uptime.session:{[job;a;b]
    .qetl.uptime.init_table[];
    `etl_stream_uptime insert (first 1?0Ng;job;`proc1;`host1;1i;.qt.qetl.uptime.h[a];.qt.qetl.uptime.h[b]);}

.qt.qetl.uptime.gaps:{[job;a;b] .qetl.uptime.gaps[job;.qt.qetl.uptime.h[a];.qt.qetl.uptime.h[b]]}

/ --- recording -------------------------------------------------------------

.qt.qetl.uptime.test_a_session_records_who_and_when_and_is_on_disk:{[t]
    id:.qetl.uptime.begin[`crypto_markout];
    r:first select from .qetl.uptime.sessions[] where session=id;
    .qunit.assertEquals[(r`job;r`host;r`pid;(r`started_at)=r`last_seen);(`crypto_markout;.z.h;.z.i;1b);
        "the job, this host and pid, just started"];
    delete etl_stream_uptime from `.;
    .qetl.uptime.attach[];
    .qunit.assertEquals[count select from .qetl.uptime.sessions[] where session=id;1;
        "a fresh reader finds it - uqs job gaps reads after the process is gone"]};

.qt.qetl.uptime.test_a_beat_moves_only_this_processes_sessions:{[t]
    .qt.qetl.uptime.session[`posbook;0;1];
    .qetl.job.bounded.state.durable_set[.qetl.uptime.path[];.qetl.uptime.sessions[]];
    id:.qetl.uptime.begin[`crypto_markout];
    before:exec first last_seen from .qetl.uptime.sessions[] where session=id;
    system"sleep 0.01";
    .qunit.assertEquals[.qetl.uptime.beat[];1;"one session is this process's"];
    s:.qetl.uptime.sessions[];
    .qunit.assertTrue[before<exec first last_seen from s where session=id;"its last_seen moved"];
    .qunit.assertEquals[exec last_seen from s where job=`posbook;enlist .qt.qetl.uptime.h 1;
        "another process's session is left alone"]};

/ A host suspended for a night left one session running over it, which read as time up.
.qt.qetl.uptime.test_a_session_that_went_without_beats_for_hours_ends_at_the_last:{[t]
    id:.qetl.uptime.begin[`crypto_markout];
    slept:.z.p-0D09;
    update started_at:slept-0D01, last_seen:slept from `etl_stream_uptime where session=id;
    .qetl.job.bounded.state.durable_set[.qetl.uptime.path[];.qetl.uptime.sessions[]];
    .qetl.uptime.beat[];
    s:`started_at xasc .qetl.uptime.sessions[];
    .qunit.assertEquals[(count s;first s`last_seen);(2;slept);"it ends at its last beat"];
    .qunit.assertTrue[(last s`started_at)>slept+0D08;"and another begins now"];
    .qunit.assertEquals[count .qetl.uptime.gaps[`crypto_markout;slept;.z.p];1;"the night is a gap"];
    h:.j.k first read0 hsym `$.qt.qetl.uptime.dir,"/stream_health_crypto_markout.txt";
    .qunit.assertEquals[h`failing;0b;"but no batch failed"]};

/ A session the table lost (a reload fell back to the .bak the newest write was missing from, or retention removed it)
/ is put back by the next beat, under its own job: before, the beat moved nothing, silently, and the job read as down.
.qt.qetl.uptime.test_a_beat_puts_back_a_session_the_table_lost:{[t]
    a:.qetl.uptime.begin[`posbook];
    b:.qetl.uptime.begin[`crypto_markout];
    .qetl.job.bounded.state.durable_set[.qetl.uptime.path[];select from .qetl.uptime.sessions[] where session<>b];
    system"sleep 0.01";
    .qunit.assertEquals[.qetl.uptime.beat[];2;"both sessions are beaten"];
    r:select from .qetl.uptime.sessions[] where session=b;
    .qunit.assertEquals[(count r;first r`job);(1;`crypto_markout);"the lost session is back, under its own job"];
    .qunit.assertTrue[(first r`last_seen)>first r`started_at;"and beaten from its start"]};

/ A job that keeps failing renews its session every beat: the process's own record keeps the live session, not every one.
.qt.qetl.uptime.test_renewals_do_not_grow_the_processes_own_sessions:{[t]
    .qetl.uptime.begin[`crypto_markout];
    .qetl.stream_health.record[`crypto_markout;0b;"boom"];
    do[200; .qetl.stream_health.record[`crypto_markout;0b;"boom"]; .qetl.uptime.beat[]];
    .qunit.assertEquals[(count .qetl.uptime.own;count .qetl.uptime.mine);1 1;"one session, one record of it"]};

.qt.qetl.uptime.test_a_beat_with_no_session_writes_nothing:{[t]
    .qunit.assertEquals[.qetl.uptime.beat[];0;"nothing opened here, nothing to beat"]};

/ --- gaps ------------------------------------------------------------------

.qt.qetl.uptime.test_a_job_never_up_is_one_gap_the_whole_range:{[t]
    .qunit.assertEquals[.qt.qetl.uptime.gaps[`crypto_markout;0;24];([] range_from:enlist .qt.qetl.uptime.h 0; range_to:enlist .qt.qetl.uptime.h 24);
        "no session at all: everything is a gap"]};

.qt.qetl.uptime.test_the_hole_between_two_sessions_is_the_gap:{[t]
    .qt.qetl.uptime.session[`crypto_markout;0;10];
    .qt.qetl.uptime.session[`crypto_markout;11;24];
    .qunit.assertEquals[.qt.qetl.uptime.gaps[`crypto_markout;0;24];([] range_from:enlist .qt.qetl.uptime.h 10; range_to:enlist .qt.qetl.uptime.h 11);
        "the hour it was down"]};

.qt.qetl.uptime.test_overlapping_and_touching_sessions_leave_no_gap:{[t]
    / a restart that overlapped the old process, and one that took over exactly at its last beat
    .qt.qetl.uptime.session[`crypto_markout;0;12];
    .qt.qetl.uptime.session[`crypto_markout;10;18];
    .qt.qetl.uptime.session[`crypto_markout;18;24];
    .qunit.assertEquals[count .qt.qetl.uptime.gaps[`crypto_markout;0;24];0;"up throughout"]};

.qt.qetl.uptime.test_the_edges_of_the_range_are_gaps_too:{[t]
    .qt.qetl.uptime.session[`crypto_markout;2;20];
    .qunit.assertEquals[.qt.qetl.uptime.gaps[`crypto_markout;0;24];([] range_from:.qt.qetl.uptime.h[0 20]; range_to:.qt.qetl.uptime.h[2 24]);
        "before it started, and after its last beat"]};

.qt.qetl.uptime.test_another_jobs_session_closes_nothing:{[t]
    .qt.qetl.uptime.session[`posbook;0;24];
    .qunit.assertEquals[count .qt.qetl.uptime.gaps[`crypto_markout;0;24];1;"posbook being up says nothing about markout"]};

/ #3506: a job just restarted has not beaten yet (last_seen = started_at): it is running, and up from its start.
.qt.qetl.uptime.test_a_running_session_that_has_not_beaten_yet_is_up_from_its_start:{[t]
    .qetl.uptime.init_table[];
    now:.z.p;
    `etl_stream_uptime insert (first 1?0Ng;`fresh_job;`proc1;.z.h;.z.i;now-0D00:00:40;now-0D00:00:40);
    g:.qetl.uptime.gaps[`fresh_job;now-0D01:00;now];
    .qunit.assertEquals[(exec range_from from g;exec range_to from g);(enlist now-0D01:00;enlist now-0D00:00:40);"the one gap ends where it started: not a gap to now"]};

.qt.qetl.uptime.test_a_job_is_up_while_another_job_of_its_process_started_later:{[t]
    .qetl.uptime.init_table[];
    now:.z.p;
    `etl_stream_uptime insert (first 1?0Ng;`job_a;`proc1;.z.h;.z.i;now-0D00:30;now-0D00:00:10);
    `etl_stream_uptime insert (first 1?0Ng;`job_b;`proc1;.z.h;.z.i;now-0D00:20;now-0D00:00:10);
    g:.qetl.uptime.gaps[`job_a;now-0D00:30;now];
    .qunit.assertEquals[count g;0;"job_a's last beat is recent and its process alive: up to now, though job_b started later (#3537 ETL-12)"]};

.qt.qetl.uptime.test_a_session_that_never_beat_covers_nothing:{[t]
    / started and died before its first beat: started_at = last_seen
    .qt.qetl.uptime.session[`crypto_markout;5;5];
    .qunit.assertEquals[count .qt.qetl.uptime.gaps[`crypto_markout;0;24];1;"a zero-length session is not uptime"]};

/ --- twins and wiring -------------------------------------------------------

.qt.qetl.uptime.test_a_jobs_twin_is_the_worker_filling_what_it_publishes:{[t]
    .qunit.assertEquals[.qetl.uptime.twins each `fx_markout`posbook;(enlist `hdb_fx_markouts_backfill;`symbol$());
        "fx_markout's table is hdb_fx_markouts_backfill's dataset; posbook has no twin"]};

.qt.qetl.uptime.test_starting_a_job_opens_a_session_and_its_beat_timer:{[t]

    tr:`connect`publisher`subscribe`timer!(
        {[] };
        {[] {[t;x] }};
        {[tbls;h;replay] };
        {[n;p;f] .qt.qetl.uptime.timers,:enlist (n;p)});
    `.qt.qetl.uptime.timers set ();
    .qetl.job.stream.start[`crypto_markout;tr];
    .qunit.assertEquals[exec job from .qetl.uptime.sessions[];enlist `crypto_markout;"a session, opened once it was subscribed"];
    .qunit.assertTrue[(`crypto_markout_uptime;.qetl.uptime.period) in .qt.qetl.uptime.timers;"and the timer that beats it"]};

.qt.qetl.uptime.test_a_session_that_cannot_be_recorded_does_not_stop_the_job:{[t]
    keep:.qetl.uptime.begin;
    .qetl.uptime.begin:{[job] '"disk full"};
    `.qt.qetl.uptime.timers set ();
    tr:`connect`publisher`subscribe`timer!({[] };{[] {[t;x] }};{[tbls;h;replay] };{[n;p;f] .qt.qetl.uptime.timers,:enlist (n;p)});
    r:@[.qetl.job.stream.start[`crypto_markout;];tr;{[e] `threw}];
    .qetl.uptime.begin:keep;
    .qunit.assertEquals[r;`crypto_markout;"the job starts; the record is an addition, never a precondition"];
    / the timer also carries the metrics beat and the subscription watch, which a job with no session went without
    .qunit.assertTrue[(`crypto_markout_uptime;.qetl.uptime.period) in .qt.qetl.uptime.timers;"and its beat timer runs"]};

/ --- the process a session names (#619) -------------------------------------

.qt.qetl.uptime.test_a_session_names_no_process_in_plain_q:{[t]
    id:.qt.support.with_procname[`;{.qetl.uptime.begin[`crypto_markout]}];
    / the column, not its first item: `first` of no rows is ` too (#3270)
    .qunit.assertEquals[exec process from .qetl.uptime.sessions[] where session=id;enlist `;
        "outside TorQ there is no process name to record"]};

.qt.qetl.uptime.test_a_session_names_torqs_process_under_torq:{[t]
    id:.qt.support.with_procname[`uptimetest_proc1;{.qetl.uptime.begin[`crypto_markout]}];
    .qunit.assertEquals[exec first process from .qetl.uptime.sessions[] where session=id;`uptimetest_proc1;
        "under TorQ the session records the process TorQ named"]};

/ --- failing batches (#832) ------------------------------------------------

/ A batch handler that always throws, as a job with a stale input shape does.
.qt.qetl.uptime.throws:{[t;x] '"stale shape"}

/ A transform's count_items in a batch counted under `process: the batch ran with no log context.
.qt.qetl.uptime.test_a_batch_counts_its_items_under_its_job:{[t]
    c0:.qetl.log.context;
    .qetl.job.stream.guarded[`uptimetest_job;{[t;x] .qetl.metrics.count_items[`markout_excluded;`no_quote`no_quote`stale]};`tbl;til 3];
    .qunit.assertEquals[exec item!total from .qetl.metrics.state where job=`uptimetest_job,name=`markout_excluded;`no_quote`stale!2 1f;
        "counted for the job"];
    .qunit.assertEquals[.qetl.log.context;c0;"and the context put back"]};

.qt.qetl.uptime.test_the_guard_counts_every_batch_and_keeps_the_last_failure:{[t]
    g:.qetl.job.stream.guarded[`uptimetest_job];
    g[{[t;x] count x};`tbl;til 3];
    r:@[g[.qt.qetl.uptime.throws;`tbl];til 3;{x}];
    h:.qetl.stream_health.of `uptimetest_job;
    .qunit.assertEquals[r;"stale shape";"the failure still reaches the caller"];
    .qunit.assertEquals[(h`ok;h`failed;h`last_error);(1;1;"stale shape");
        "one handled, one failed, and why"];
    .qunit.assertFalse[null h`last_failure_at;"and when"]};

.qt.qetl.uptime.test_a_failed_batch_ends_the_session_and_becomes_a_gap:{[t]
    id:.qetl.uptime.begin[`crypto_markout];
    system"sleep 0.01";
    .qetl.uptime.beat[];
    last_ok:exec first last_seen from .qetl.uptime.sessions[] where session=id;
    @[.qetl.job.stream.guarded[`crypto_markout;.qt.qetl.uptime.throws;`tbl];();::];
    system"sleep 0.01";
    .qetl.uptime.beat[];
    failed_beat:max exec last_seen from .qetl.uptime.sessions[];
    system"sleep 0.01";
    .qetl.uptime.beat[];
    s:.qetl.uptime.sessions[];
    .qunit.assertEquals[exec first last_seen from s where session=id;last_ok;
        "the session that saw the failure stops at its last healthy beat"];
    holes:.qetl.uptime.gaps[`crypto_markout;exec min started_at from s;exec max last_seen from s];
    .qunit.assertEquals[holes;([] range_from:enlist last_ok; range_to:enlist failed_beat);
        "the span with the failed batch is a gap, and the healthy beat after it is not"]};

.qt.qetl.uptime.test_a_failure_survives_a_beat_whose_write_threw:{[t]
    id:.qetl.uptime.begin[`crypto_markout];
    system"sleep 0.01";
    .qetl.uptime.beat[];
    last_ok:exec first last_seen from .qetl.uptime.sessions[] where session=id;
    @[.qetl.job.stream.guarded[`crypto_markout;.qt.qetl.uptime.throws;`tbl];();::];
    keep:.qetl.job.bounded.state.durable_set;
    .qetl.job.bounded.state.durable_set:{[p;v] '"disk full"};
    r:@[.qetl.uptime.beat;();{x}];
    .qetl.job.bounded.state.durable_set:keep;
    .qunit.assertEquals[r;"disk full";"the beat whose write threw failed"];
    system"sleep 0.01";
    .qetl.uptime.beat[];
    s:.qetl.uptime.sessions[];
    .qunit.assertEquals[exec first last_seen from s where session=id;last_ok;
        "the retry still ends the session at its last healthy beat (#2333)"];
    holes:.qetl.uptime.gaps[`crypto_markout;exec min started_at from s;exec max last_seen from s];
    .qunit.assertEquals[count holes;1;"and the span with the lost batch is a gap"]};

.qt.qetl.uptime.test_a_job_that_keeps_failing_keeps_one_empty_session:{[t]
    .qetl.uptime.begin `crypto_markout;
    do[3;
        @[.qetl.job.stream.guarded[`crypto_markout;.qt.qetl.uptime.throws;`tbl];();::];
        system"sleep 0.01";
        .qetl.uptime.beat[]];
    s:select from .qetl.uptime.sessions[] where job=`crypto_markout;
    .qunit.assertEquals[count s;1;"one row, moved on each beat - not one per failed beat"];
    .qunit.assertEquals[exec first last_seen=started_at from s;1b;"and it claims no time up"]};

/ A failure's message differs batch to batch (counts, names): kept as a string, it interns no symbol, so a job that fails for a day does
/ not grow the process's symbol pool by a message a batch (#3197).
.qt.qetl.uptime.test_a_failure_message_interns_no_symbol:{[t]
    s0:.Q.w[]`syms;
    {.qetl.stream_health.record[`uptimetest_syms;0b;"publish of ",string[x]," row(s) was not acknowledged"]} each til 200;
    grew:(.Q.w[]`syms)-s0;
    .qunit.assertTrue[grew<10;"200 distinct messages interned ",string[grew]," symbols"];
    .qunit.assertEquals[(.qetl.stream_health.of`uptimetest_syms)`last_error;"publish of 199 row(s) was not acknowledged";"the last one is kept, as text"]};

.qt.qetl.uptime.test_each_beat_writes_whether_the_job_is_failing:{[t]
    .qetl.uptime.begin `crypto_markout;
    @[.qetl.job.stream.guarded[`crypto_markout;.qt.qetl.uptime.throws;`tbl];();::];
    .qetl.uptime.beat[];
    file:hsym `$.qt.qetl.uptime.dir,"/stream_health_crypto_markout.txt";
    got:.j.k first read0 file;
    .qunit.assertEquals[(got`failing;got`failed;got`last_error;`$got`process);
        (1b;1f;"stale shape";.qetl.run.proc_name[]);"failing, with the count and why, for uqs status"];
    .qetl.job.stream.guarded[`crypto_markout;{[t;x] x};`tbl;()];
    .qetl.uptime.beat[];
    .qunit.assertFalse[(.j.k first read0 file)`failing;"a beat with no failure since clears it"]};

/ A process that starts with the same random seed as another - which is what
/ every fresh q does - must still mint a different session id (#974).
.qt.qetl.uptime.test_sessions_in_identically_seeded_processes_get_different_ids:{[t]
    system"S 7";
    a:.qetl.uptime.begin[`crypto_markout];
    system"S 7";
    b:.qetl.uptime.begin[`posbook];
    .qunit.assertTrue[not a=b;"the same seed does not give the same session id"];
    .qunit.assertEquals[count distinct exec session from .qetl.uptime.sessions[];2;"two distinct rows"]};

.qt.qetl.uptime.test_renewed_sessions_get_distinct_ids_whatever_the_seed:{[t]
    system"S 7";
    a:.qetl.uptime.begin[`crypto_markout];
    b:.qetl.uptime.begin[`posbook];
    @[.qetl.job.stream.guarded[`crypto_markout;.qt.qetl.uptime.throws;`tbl];();::];
    @[.qetl.job.stream.guarded[`posbook;.qt.qetl.uptime.throws;`tbl];();::];
    system"sleep 0.01";
    system"S 7";
    .qetl.uptime.beat[];
    .qunit.assertEquals[count distinct .qetl.uptime.mine;2;"two renewed sessions, two ids"];
    .qunit.assertTrue[not any .qetl.uptime.mine in (a;b);"neither reuses an old id"]};

/ A status directory that is several shell words (#2377): unquoted, begin's
/ `mkdir -p` and the health file's `mkdir -p`/`mv` split it, made stray
/ directories, and left only stream_health_<job>.txt.tmp behind.
.qt.qetl.uptime.test_a_session_and_its_health_file_hold_under_a_path_of_several_shell_words:{[t]
    root:.qt.qetl.uptime.dir,"/odd2377";
    dir:"st dir;$HOME 'q'";
    setenv[`UQF_STATUS_DIR;root,"/",dir];
    r:@[{.qetl.uptime.begin `crypto_markout; .qetl.uptime.beat[]};::;{[e] e}];
    setenv[`UQF_STATUS_DIR;.qt.qetl.uptime.dir];
    inside:asc @[{key hsym `$x};root,"/",dir;{[e] ()}];
    made:@[{key hsym `$x};root;{[e] ()}];
    .qunit.assertEquals[r;1;"one session, beating"];
    .qunit.assertEquals[inside;`etl_stream_uptime`etl_stream_uptime.bak`stream_health_crypto_markout.txt;
        "the session table (and its previous generation) and the health file, and no .tmp left behind"];
    .qunit.assertEquals[made;enlist `$dir;"and no other directory was created"]};

/ #3404 TIME3-5: a session still running is up through now, not only to its last beat; any other ends at its last beat.
.qt.qetl.uptime.test_a_running_session_is_up_through_now:{[t]
    .qetl.uptime.init_table[];
    now:.z.p;
    `etl_stream_uptime insert (first 1?0Ng;`live_job;`proc1;.z.h;.z.i;now-0D01:00;now-0D00:00:40);
    .qunit.assertEquals[count .qetl.uptime.gaps[`live_job;now-0D01:00;now];0;"a healthy job between beats was up throughout"];
    `etl_stream_uptime insert (first 1?0Ng;`gone_job;`proc1;`elsewhere_host;.z.i;now-0D01:00;now-0D00:00:40);
    .qunit.assertEquals[exec range_from from .qetl.uptime.gaps[`gone_job;now-0D01:00;now];enlist now-0D00:00:40;"a session not running here ends at its last beat"]};
