/ test_metrics.q - .qetl.metrics: declared counters and gauges, flushed as deltas (#3597).

/ A fresh state, one gauge declared for the test, and the sink forgotten.
.qt.qetl.metrics.setUp_fresh:{[]
    .qt.qetl.metrics.saved:(.qetl.metrics.registry;.qetl.metrics.state);
    .qetl.metrics.define[`depth;`kind`unit`about!(`gauge;`items;"a test gauge")];
    delete from `.qetl.metrics.state;
    `.qetl.metrics.sink set (::);
    .qt.qetl.metrics.got:();}

.qt.qetl.metrics.tearDown_fresh:{[]
    `.qetl.metrics.registry set first .qt.qetl.metrics.saved;
    `.qetl.metrics.state set last .qt.qetl.metrics.saved;
    `.qetl.metrics.sink set (::);}

/ A sink that keeps what it was sent.
.qt.qetl.metrics.sink:{[rows] .qt.qetl.metrics.got,:enlist rows;}

.qt.qetl.metrics.test_an_undeclared_name_is_refused_naming_the_declared_ones:{[t]
    .qunit.assertThrows[{.qetl.metrics.inc[`j;`witheld_rows;1]};();"metrics: `witheld_rows is not declared - declared: withheld_batches, withheld_rows*";"a typo"];
    .qunit.assertThrows[{.qetl.metrics.gauge[`j;`withheld_rows;1]};();"*`withheld_rows is a counter, not a gauge";"the wrong kind"];
    .qunit.assertThrows[{.qetl.metrics.inc[`j;`depth;1]};();"*`depth is a gauge, not a counter";"the other wrong kind"];
    .qunit.assertThrows[{.qetl.metrics.inc[`j;`withheld_rows;-1]};();"metrics: a counter only goes up*";"a counter cannot go down"]};

.qt.qetl.metrics.test_a_flush_sends_the_delta_and_resets_it:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc[`j;`withheld_rows;3]; .qetl.metrics.inc[`j;`withheld_rows;4];
    .qunit.assertEquals[.qetl.metrics.flush[];1;"one series moved"];
    .qetl.metrics.inc[`j;`withheld_rows;5];
    .qetl.metrics.flush[];
    .qunit.assertEquals[.qetl.metrics.flush[];0;"nothing moved since: no row"];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[(r`delta;r`current);(7 5f;7 12f);"deltas 7 then 5, which sum to the total 12"];
    .qunit.assertEquals[.qetl.metrics.total`withheld_rows;12;"a flush leaves the total, which a seam reads"]};

/ A gauge is a reading, sent every flush: sent only when it changed, a bounded run older than `job progress --last` lost its
/ windows_planned and read as a stream (jobcmd #4).
.qt.qetl.metrics.test_a_gauge_sends_its_value_every_flush:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.gauge[`j;`depth;0];
    .qetl.metrics.flush[];
    .qunit.assertEquals[.qetl.metrics.flush[];1;"unchanged, still sent"];
    .qetl.metrics.gauge[`j;`depth;9];
    .qetl.metrics.flush[];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[(r`current;all null r`delta);(0 0 9f;1b);"a first zero is sent, then the current value, never a delta"]};

/ `job progress --last 1h` reads an hour of rows: a run with 3 of 10 windows failed two hours ago, and 7 completed since, was 0.7
/ done with an ETA for windows that do not exist. The counters progress reads go with every flush, a delta of 0 when still.
.qt.qetl.metrics.test_progress_over_a_runs_last_rows_is_the_runs:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.gauge[`j;`windows_planned;10];
    .qetl.metrics.inc[`j;`windows_failed;3];
    .qetl.metrics.flush[];
    .qetl.metrics.inc[`j;`windows_completed;7];
    .qetl.metrics.flush[];
    p:{[rows] first .qetl.metrics.progress update time:.z.p from rows};
    recent:last .qt.qetl.metrics.got;
    .qunit.assertEquals[(p recent)`pct_complete`eta_seconds`state;(1f;0f;`failed);"the last flush alone: all 10 done, 3 of them failed"];
    .qunit.assertEquals[p[recent]`pct_complete`state;p[raze .qt.qetl.metrics.got]`pct_complete`state;"as over every row"];
    .qunit.assertEquals[exec sum delta by name from raze .qt.qetl.metrics.got where not null delta;`windows_completed`windows_failed!7 3f;"no delta is counted twice"]};

/ A counter still at zero was never published, so the plant's progress lacked it (a dry run's rows_published).
.qt.qetl.metrics.test_a_counter_at_zero_is_published_once:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc[`j;`withheld_rows;0];
    .qunit.assertEquals[.qetl.metrics.flush[];1;"its first flush sends it"];
    .qunit.assertEquals[.qetl.metrics.flush[];0;"then only when it moves"];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[(r`delta;r`current);(enlist 0f;enlist 0f);"delta 0, total 0"]};

/ A counter a job declared is read back as it is counted: total_of and total refused it as undeclared.
.qt.qetl.metrics.test_a_jobs_own_counter_reads_back:{[t]
    .qetl.metrics.define_job[`jo;enlist[`jo_seen]!enlist `kind`unit`about!(`counter;`rows;"seen by jo")];
    .qetl.metrics.inc[`jo;`jo_seen;5];
    .qunit.assertEquals[(.qetl.metrics.total_of[`jo;`jo_seen];.qetl.metrics.total`jo_seen);5 5;"its total, by job and over all"]};

/ .j.j writes floats at 7 digits: a total of 12345678 read 12345680, a last_beat seconds off.
.qt.qetl.metrics.test_the_json_snapshot_keeps_full_precision:{[t]
    .qetl.metrics.inc[`ja;`rows_out;12345678];
    .qetl.metrics.gauge[`ja;`last_beat;850996287.552];
    c:(.j.k .qetl.metrics.snapshot_json[])`counters;
    .qunit.assertEquals[exec total from c where name like "rows_out";enlist 12345678f;"the whole count"];
    .qunit.assertTrue[0.001>abs 850996287.552-first exec total from c where name like "last_beat";"the beat to the millisecond"];
    .qunit.assertEquals[system"P";7i;"and the display precision is put back"]};

.qt.qetl.metrics.test_a_flush_publishes_the_plants_columns_per_job_and_run:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc[`jb;`reordered_rows;2]; .qetl.metrics.inc[`ja;`withheld_batches;1];
    .qetl.metrics.flush[];
    r:first .qt.qetl.metrics.got;
    .qunit.assertEquals[cols r;`sym`job`run_id`name`item`delta`current;"the plant's columns after time, which the plant stamps"];
    .qunit.assertEquals[cols .qetl.plant.job_metrics;`time,cols r;"and job_metrics is exactly that"];
    .qunit.assertEquals[(`ja`jb~asc r`job;distinct r`run_id);(1b;enlist .qetl.metrics.run_id);"a row per job, all of this run"]};

.qt.qetl.metrics.test_a_failed_publish_is_sent_again_not_lost_or_doubled:{[t]
    `.qetl.metrics.sink set {[rows] '"plant down"};
    .qetl.metrics.inc[`j;`withheld_rows;3];
    .qunit.assertThrows[{.qetl.metrics.flush[]};();"plant down";"the failure reaches the timer wrapper"];
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.flush[];
    .qunit.assertEquals[(raze .qt.qetl.metrics.got)`delta;enlist 3f;"the next flush sends the whole delta, once"]};

.qt.qetl.metrics.test_a_restart_starts_its_deltas_from_zero:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc[`j;`withheld_rows;10];
    .qetl.metrics.flush[];
    delete from `.qetl.metrics.state;
    .qetl.metrics.inc[`j;`withheld_rows;2];
    .qetl.metrics.flush[];
    .qunit.assertEquals[(raze .qt.qetl.metrics.got)`delta;10 2f;"the new process counts its own 2, not 12"]};

.qt.qetl.metrics.test_outside_torq_a_flush_sends_nothing_and_keeps_nothing:{[t]
    .qetl.metrics.inc[`j;`withheld_rows;3];
    .qetl.metrics.gauge[`j;`depth;1];
    .qunit.assertEquals[.qetl.metrics.flush[];0;"no sink: nothing sent"];
    .qunit.assertEquals[count select from .qetl.metrics.state where total<>sent;0;"and nothing left pending"];
    .qunit.assertEquals[count .qetl.metrics.state;2;"the state does not grow with flushes"]};

.qt.qetl.metrics.test_the_publish_seam_counts_what_it_withholds_by_reason:{[t]
    w0:.qetl.metrics.total`withheld_batches; r0:.qetl.metrics.total`withheld_rows; c0:.qetl.metrics.total`withheld_contract;
    .qetl.job.stream.withhold[`mj;`tbl;([] a:1 2 3);"plant contract refused: x";();3];
    .qunit.assertEquals[((.qetl.metrics.total`withheld_batches)-w0;(.qetl.metrics.total`withheld_rows)-r0;(.qetl.metrics.total`withheld_contract)-c0);1 3 1;
        "one batch, three rows, counted as a contract refusal"]};

.qt.qetl.metrics.test_an_item_splits_a_counter_and_the_plain_counter_is_the_null_item:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc_item[`j;`markout_excluded;`no_route;2]; .qetl.metrics.inc_item[`j;`markout_excluded;`bad_side;1]; .qetl.metrics.inc_item[`j;`markout_excluded;`no_route;3];
    .qetl.metrics.inc[`j;`withheld_rows;4];
    .qetl.metrics.flush[];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[exec item!delta from r where name=`markout_excluded;`no_route`bad_side!5 1f;"deltas per item"];
    .qunit.assertEquals[exec item from r where name=`withheld_rows;enlist `;"a plain counter has the null item"];
    .qunit.assertThrows[{.qetl.metrics.inc_item[`j;`depth;`a;1]};();"*is a gauge, not a counter";"an item does not change the kind"]};

.qt.qetl.metrics.test_a_gauge_keeps_a_value_per_item:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.gauge_item[`j;`depth;`a;1]; .qetl.metrics.gauge_item[`j;`depth;`b;2];
    .qetl.metrics.flush[];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[exec item!current from r;`a`b!1 2f;"one series each"]};

.qt.qetl.metrics.test_define_refuses_a_malformed_or_conflicting_series:{[t]
    .qunit.assertThrows[{.qetl.metrics.define[`m;`kind`unit!(`counter;`rows)]};();"metrics: m needs a dict of kind, unit and about";"a missing about"];
    .qunit.assertThrows[{.qetl.metrics.define[`m;`kind`unit`about!(`total;`rows;"x")]};();"*kind must be `counter or `gauge";"a bad kind"];
    .qunit.assertThrows[{.qetl.metrics.define[`m;`kind`unit`about!(`counter;`rows;"")]};();"*about must be a non-empty string";"an empty about"];
    .qunit.assertThrows[{.qetl.metrics.define[`withheld_rows;`kind`unit`about!(`gauge;`rows;"an example")]};();"*already declared as a counter, not a gauge";"the other kind"]};

.qt.qetl.metrics.test_a_jobs_own_series_is_its_own_and_core_stays_shared:{[t]
    .qetl.metrics.define_job[`ja;enlist[`ja_seen]!enlist `kind`unit`about!(`counter;`rows;"seen by ja")];
    .qunit.assertEquals[.qetl.metrics.inc[`ja;`ja_seen;2];2f;"ja counts its own"];
    .qunit.assertEquals[.qetl.metrics.inc[`ja;`rows_in;1];1f;"and a core one"];
    .qunit.assertThrows[{.qetl.metrics.inc[`jb;`ja_seen;1]};();"metrics: `ja_seen is not declared - declared: *";"another job cannot count it"];
    .qunit.assertThrows[{.qetl.metrics.define_job[`ja;5]};();"*metrics must be a dict of series name*";"not a dict"]};

.qt.qetl.metrics.test_snapshot_answers_with_the_jobs_progress:{[t]
    .qetl.metrics.inc[`ja;`rows_out;4]; .qetl.metrics.gauge[`ja;`last_beat;(`long$.z.p)%1000000000];
    s:.qetl.metrics.snapshot[];
    .qunit.assertEquals[(key s);`process`at`counters`jobs;"its shape"];
    .qunit.assertEquals[exec job from s`jobs;enlist `ja;"one job"];
    .qunit.assertEquals[exec kind from s`jobs;enlist `streaming;"a streaming job"];
    .qunit.assertTrue[null first exec pct_complete from s`jobs;"no percent for a stream"];
    .qunit.assertEquals[count s`counters;2;"both series"]};

.qt.qetl.metrics.test_stream_counts_in_and_out_and_never_throws:{[t]
    .qetl.metrics.stream[`ja;`in;5;2.5]; .qetl.metrics.stream[`ja;`out;3;0n];
    g:{[n] exec first total from .qetl.metrics.state where job=`ja,name=n};
    .qunit.assertEquals[(g`rows_in;g`batches;g`lag_seconds;g`rows_out);5 1 2.5 3f;"counted"];
    .qunit.assertEquals[.qetl.metrics.stream[`ja;`out;`bad;0n];1b;"a bad count is swallowed"]};

/ progress rows for one job: name -> current.
.qt.qetl.metrics.rows:{[run;nic] flip `job`run_id`name`item`current`time!(`ja;run;key nic;`;value nic;.z.p)}

/ E10: a stream's refused rows are counted by item (check, contract), so the rate is their sum over the elapsed time.
.qt.qetl.metrics.test_a_streams_refused_rate_adds_up_its_items:{[t]
    t0:`long$.z.p-0D00:00:10;
    n:flip `job`run_id`name`item`current`time!(`ja`ja;t0,t0;`rows_refused`rows_refused;`check`contract;30 10f;.z.p,.z.p);
    r:.qetl.metrics.progress n;
    .qunit.assertTrue[abs[first[r`refused_per_second]-4f]<0.5;"40 rows refused over about ten seconds"]};

/ E4: a job's own total, not every job's.
.qt.qetl.metrics.test_total_of_counts_one_job_only:{[t]
    n0:.qetl.metrics.total_of[`jz;`withheld_batches];
    .qetl.metrics.inc[`jy;`withheld_batches;3];
    .qetl.metrics.inc[`jz;`withheld_batches;1];
    .qunit.assertEquals[.qetl.metrics.total_of[`jz;`withheld_batches]-n0;1;"jy's three are not jz's"]};

.qt.qetl.metrics.test_a_bounded_jobs_percent_is_completed_plus_failed_over_planned:{[t]
    now:(`long$.z.p)%1000000000;
    r:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D00:00:10;`windows_planned`windows_completed`windows_failed`rows_published`last_beat!(4;1;1;100;now)];
    .qunit.assertEquals[(first r`kind;first r`state;first r`pct_complete);(`bounded;`running;0.5);"half done"];
    .qunit.assertTrue[first[r`eta_seconds]>0;"an eta"];
    .qunit.assertTrue[first[r`rows_per_second]>0;"a rate"];
    d:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D00:00:10;`windows_planned`windows_completed`windows_failed`last_beat!(2;2;0;now)];
    .qunit.assertEquals[(first d`state;first d`pct_complete;first d`eta_seconds);(`done;1f;0f);"all done"];
    f:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D00:00:10;`windows_planned`windows_completed`windows_failed`last_beat!(2;1;1;now)];
    .qunit.assertEquals[first f`state;`failed;"done with a failure"]};

/ Every window landed but reactions are owed: the run is `partial (the status file reads failed), not done.
.qt.qetl.metrics.test_a_run_owing_reactions_is_not_done:{[t]
    now:(`long$.z.p)%1000000000;
    r:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D00:00:10;`windows_planned`windows_completed`windows_failed`reactions_owed`last_beat!(2;2;0;1;now)];
    .qunit.assertEquals[first r`state;`failed;"the derived data is stale"]};

/ No window done yet: the eta was 0w (`and` parsed right to left), which is not JSON, and `uqs job state` refused the answer.
.qt.qetl.metrics.test_no_window_done_has_no_eta:{[t]
    now:(`long$.z.p)%1000000000;
    r:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D00:00:10;`windows_planned`windows_completed`last_beat!(5;0;now)];
    .qunit.assertEquals[(first r`state;first r`eta_seconds);(`running;0n);"running, no eta"]};

/ A run that ended with windows left (max_duration, a stop file) read running, then stalled, for good: its end state is
/ published with its last beat, and one older than the last beat is a previous run's.
.qt.qetl.metrics.test_a_run_that_ended_with_windows_left_reads_its_end_state:{[t]
    now:(`long$.z.p)%1000000000;
    base:.qt.qetl.metrics.rows[`long$.z.p-0D00:00:10;`windows_planned`windows_completed`last_beat!(5;1;now)];
    ended:{[base;ph] base,([] job:enlist `ja;run_id:first base`run_id;name:`run_ended;item:ph;current:1f;time:first base`time)}[base];
    st:{[r] r:.qetl.metrics.progress r; (first r`state;first r`eta_seconds)};
    .qunit.assertEquals[first (.qetl.metrics.progress ended`failed)`top_items;"";"the end state is no breakdown item"];
    .qunit.assertEquals[st each ended each `failed`stopped`completed;((`failed;0n);(`stopped;0n);(`done;0n));"failed, stopped, completed (clipped)"];
    old:update time:time-0D00:01 from ended`failed where name=`run_ended;
    .qunit.assertEquals[first st old;`running;"an end state older than the last beat is not this run's"]};

/ After a clock set back an hour, the runs from before it have the highest run_ids, and beats in the future.
.qt.qetl.metrics.test_a_clock_set_back_does_not_put_an_older_run_first:{[t]
    n:.z.p; s:{[p] (`long$p)%1000000000};
    was:update time:n+0D00:40 from .qt.qetl.metrics.rows[`long$n+0D00:30;`windows_planned`windows_completed`last_beat!(3;3;s n+0D00:40)];
    failed:.qt.qetl.metrics.rows[`long$n-0D00:01;`windows_planned`windows_completed`windows_failed`last_beat!(5;1;4;s n)];
    .qunit.assertEquals[exec (state;pct_complete) from .qetl.metrics.progress was,failed;(enlist `failed;enlist 1f);"the run written last, not the one with the highest id"];
    dead:.qetl.metrics.progress update time:n+0D00:40 from .qt.qetl.metrics.rows[`long$n+0D00:30;`last_beat`lag_seconds!(s n+0D00:40;0)];
    .qunit.assertEquals[(first dead`state;first dead`last_beat_age_seconds);(`stalled;0Nf);"a beat in the future is no proof of life"];
    near:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$n-0D01;`last_beat`lag_seconds!(s n+0D00:00:30;0)];
    .qunit.assertEquals[(first near`state;first near`last_beat_age_seconds);(`running;0f);"but another host's clock may be a little ahead"]};

.qt.qetl.metrics.test_a_stale_beat_is_stalled_and_a_passed_deadline_is_flagged:{[t]
    now:(`long$.z.p)%1000000000;
    r:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D01;`windows_planned`windows_completed`last_beat`deadline!(4;1;now-3600;now-60)];
    .qunit.assertEquals[(first r`state;first r`past_deadline);(`stalled;1b);"stale and late"];
    .qunit.assertTrue[first[r`last_beat_age_seconds]>=3600f;"age"];
    ok:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D01;`windows_planned`windows_completed`last_beat`deadline!(4;1;now;now+3600)];
    .qunit.assertEquals[(first ok`state;first ok`past_deadline);(`running;0b);"fresh and in time"]};

.qt.qetl.metrics.test_progress_uses_the_latest_run_and_lists_top_items:{[t]
    old:.qt.qetl.metrics.rows[1;enlist[`rows_out]!enlist 99];
    run:`long$.z.p-0D00:00:10;
    new:.qt.qetl.metrics.rows[run;enlist[`rows_out]!enlist 10],([] job:2#`ja;run_id:2#run;name:2#`rows_refused;item:`bad`worse;current:3 7f;time:2#.z.p);
    r:.qetl.metrics.progress old,new;
    .qunit.assertEquals[count r;1;"one row per job"];
    .qunit.assertEquals[first r`top_items;"rows_refused/worse=7; rows_refused/bad=3";"top items, largest first"];
    big:new,([] job:enlist `ja;run_id:run;name:`rows_refused;item:`huge;current:12345678f;time:.z.p);
    .qunit.assertEquals[first (.qetl.metrics.progress big)`top_items;"rows_refused/huge=12345678; rows_refused/worse=7; rows_refused/bad=3";
        "a count over 10 million whole, not 1.234568e+07"];
    .qunit.assertTrue[first[r`rows_per_second]<20f;"the old run's 99 is not counted"]};

.qt.qetl.metrics.test_the_monitor_checks_fail_on_a_stale_beat_and_a_passed_deadline:{[t]
    now:(`long$.z.p)%1000000000;
    .qunit.assertEquals[(.qetl.metrics.beat_ok[];.qetl.metrics.deadline_ok[]);11b;"a process with no job is healthy"];
    .qetl.metrics.gauge[`ja;`last_beat;now]; .qetl.metrics.gauge[`ja;`deadline;now+3600];
    .qunit.assertEquals[(.qetl.metrics.beat_ok[];.qetl.metrics.deadline_ok[]);11b;"fresh and in time"];
    .qetl.metrics.gauge[`ja;`last_beat;now-3600];
    .qunit.assertEquals[(.qetl.metrics.beat_ok[];.qetl.metrics.deadline_ok[]);01b;"a stale beat"];
    .qetl.metrics.gauge[`ja;`last_beat;now]; .qetl.metrics.gauge[`ja;`deadline;now-60];
    .qunit.assertEquals[(.qetl.metrics.beat_ok[];.qetl.metrics.deadline_ok[]);10b;"a passed deadline"]};

.qt.qetl.metrics.test_check_job_refuses_without_registering:{[t]
    .qunit.assertThrows[{.qetl.metrics.check_job[`jz;enlist[`zz]!enlist `kind`unit`about!(`counter;`rows;"")]};();"*zz's about must be a non-empty string";"a bad spec"];
    .qunit.assertEquals[.qetl.metrics.kind_of[`jz;`zz];`;"and nothing registered"];
    .qunit.assertEquals[.qetl.metrics.check_job[`jz;()!()];`symbol$();"nothing to check"]};

.qt.qetl.metrics.test_lag_of_reads_the_newest_time_and_is_null_without_one:{[t]
    .qunit.assertTrue[(.qetl.job.stream.lag_of[0b;([] time:enlist .z.p-0D00:00:05)])>=5f;"seconds behind"];
    .qunit.assertEquals[.qetl.job.stream.lag_of[0b;([] v:1 2)];0n;"no time column"];
    .qunit.assertEquals[.qetl.job.stream.lag_of[0b;1 2];0n;"not a table"];
    .qunit.assertEquals[.qetl.job.stream.lag_of[1b;([] time:enlist .z.p-0D00:00:05)];0n;"no lag while replaying"]};

.qt.qetl.metrics.test_a_jobs_own_stale_after_decides_when_it_is_stalled:{[t]
    now:(`long$.z.p)%1000000000;
    g:{[now;age;stale] r:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D00:10;`windows_planned`windows_completed`last_beat`stale_after!(4;1;now-age;stale)]; first r`state};
    .qunit.assertEquals[g[now;1500;1800f];`running;"a long window, 3 times its length: NOT stalled"];
    .qunit.assertEquals[g[now;2000;1800f];`stalled;"past 3 windows: stalled"];
    s:{[now;age] r:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D00:10;`windows_planned`windows_completed`last_beat!(4;1;now-age)]; first r`state};
    .qunit.assertEquals[s[now;1500];`stalled;"with no stale_after the ten-minute floor applies"];
    .qunit.assertEquals[s[now;100];`running;"and a fresh beat is running"];
    gs:{[now;age;stale] r:.qetl.metrics.progress .qt.qetl.metrics.rows[`long$.z.p-0D00:10;`rows_out`last_beat`stale_after!(5;now-age;stale)]; first r`state};
    .qunit.assertEquals[(gs[now;60;90f];gs[now;120;90f]);`running`stalled;"a stream is stalled past its own 3 flush periods"]};

.qt.qetl.metrics.test_a_streaming_beat_publishes_three_times_the_slower_period:{[t]
    .qetl.metrics.beat[`ja;0D00:02];
    slow:0D00:02;
    .qunit.assertEquals[exec first total from .qetl.metrics.state where job=`ja,name=`stale_after;3*(`long$slow)%1000000000;"3 times the slower of flush and the job's own beat"]};
