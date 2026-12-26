/ test_bars.q - .qetl.job.stream.bars: a job that aggregates a stream into
/ fixed-width time windows (#946), and exec_bars with its backfill twin.
/ .
/ The job under test uses the real exec_bars transform on a table of its own,
/ so the shell is tested through the aggregation that ships.


/ The jobs this suite defines are process-global; leave the registry as found (#1375).
.qt.qetl.job.stream.bars.beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.qt.qetl.job.stream.bars]}
.qt.qetl.job.stream.bars.afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.bars]}

.qt.qetl.job.stream.bars.d1:2026.10.09
.qt.qetl.job.stream.bars.t0:2026.10.09D10:00:00

/ The clock the job reads, which the tests move.
.qt.qetl.job.stream.bars.clock:.qt.qetl.job.stream.bars.t0

.qt.qetl.job.stream.bars.sent:()

/ Fills in the executions shape the job projects: source_time sym venue fill_id size
/ price. The fill_id is empty - a fill with no venue id is never a redelivery - so
/ each call is a fill of its own.
.qt.qetl.job.stream.bars.fill:{[tm;s;sz;px] ([] time:enlist tm; source_time:enlist tm; sym:enlist s; venue:enlist `fx; fill_id:enlist ""; size:enlist sz; price:enlist px)}

/ A job named nm over the real transform, state emptied and publish recorded.
.qt.qetl.job.stream.bars.job:{[nm]
    if[not nm in .qetl.job.stream.bars.defined[];
        .qetl.job.stream.at_bars[nm;`procname`events`event_time`transform`outputs`width`lateness`period!(
            `$string[nm],"1";`bt_fills;`source_time;`exec_bars;enlist `bt_bar;0D00:01:00;0D00:00:05;0D00:00:01)]];
    ns:.qetl.job.stream.namespace nm;
    .qetl.job.stream.reset nm;
    (` sv ns,`now) set {[] .qt.qetl.job.stream.bars.clock};
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0;
    `.qt.qetl.job.stream.bars.sent set ();
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.bars.sent,:enlist (t;x); count x}];
    nm}

.qt.qetl.job.stream.bars.ns:{[nm;k] get ` sv (.qetl.job.stream.namespace nm),k}
.qt.qetl.job.stream.bars.feed:{[nm;x] (.qt.qetl.job.stream.bars.ns[nm;`on_batch]) [`bt_fills;x]}
.qt.qetl.job.stream.bars.published:{[] raze last each .qt.qetl.job.stream.bars.sent}

/ What jobout drives it with: a fill, and the day's end, which closes its window.
.qt.qetl.job.stream.bars.contract_driver:{[]
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0;
    .qetl.job.stream.reset `exec_bars;
    / the job's own clock is put back as it was, not redefined, so it stays
    / the function the suite measures
    was:.qpipe.job.exec_bars.now;
    .qpipe.job.exec_bars.now:{[] .qt.qetl.job.stream.bars.clock};
    .qpipe.job.exec_bars.on_batch[`executions;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.1]];
    .qpipe.job.exec_bars.on_endofday .qt.qetl.job.stream.bars.d1;
    .qpipe.job.exec_bars.now:was;
    }

.qt.qetl.job.stream.bars.test_a_bars_job_reads_the_process_clock_by_default:{[t]
    before:.z.p;
    at:.qpipe.job.exec_bars.now[];
    .qunit.assertTrue[at within (before;.z.p);"the kind's default clock is .z.p - .u.upd stamps rows in it"]};

/ --- declaring -----------------------------------------------------------

.qt.qetl.job.stream.bars.decl:{[] `procname`events`event_time`transform`outputs`width`lateness`period!(
    `btd1;`bt_fills;`source_time;`exec_bars;enlist `bt_bar;0D00:01:00;0D00:00:05;0D00:00:01)}

.qt.qetl.job.stream.bars.test_a_period_that_is_not_a_positive_timespan_is_refused_by_kind:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_p;];.qt.qetl.job.stream.bars.decl[],enlist[`period]!enlist 0D;
        "*bars job bt_p's period must be a positive timespan*";"zero"];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_p;];.qt.qetl.job.stream.bars.decl[],enlist[`period]!enlist 5;
        "*bars job bt_p's period must be a positive timespan*";"not a timespan"]};

.qt.qetl.job.stream.bars.test_a_declaration_missing_a_key_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];`lateness _ .qt.qetl.job.stream.bars.decl[];
        "*bars job bt_x is missing lateness*";"the key it lacks"]};

/ A job file loaded twice re-declares a live job (#2858): the refusal must
/ leave its open windows buffered and its publish wired, not reset them.
.qt.qetl.job.stream.bars.test_a_refused_redeclaration_leaves_the_live_job_as_it_was:{[t]
    .qt.qetl.job.stream.bars.job `bt_redecl;
    .qt.qetl.job.stream.bars.feed[`bt_redecl;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.1]];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_redecl;];@[.qt.qetl.job.stream.bars.decl[];`procname;:;`bt_redecl1];
        "*bars job bt_redecl is already a streaming job*";"the second declaration is refused by name"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[`bt_redecl;`pending];1;"the open window's row is still buffered"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.ns[`bt_redecl;`publish])[`bt_bar;([] a:1 2)];2;"and publish still reaches what it was wired to"]};

/ #2934: outputs naming a plant table the transform's bars do not fit was
/ accepted, and every batch was then withheld at run time.
.qt.qetl.job.stream.bars.test_outputs_naming_a_plant_table_the_bars_do_not_fit_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_mism;];@[.qt.qetl.job.stream.bars.decl[];`outputs`procname;:;(enlist `quote;`btmism1)];
        "*bars job bt_mism publishes onto plant table quote but its output does not fit it: quote has columns sym bar_start*";
        "the table and the columns that differ are named"];
    .qunit.assertTrue[not `bt_mism in .qetl.job.stream.defined[];"and nothing was registered"]};

/ The windows are cut on event_time: a float column was accepted and every
/ batch then threw a bare 'type, as did a list of two columns (#2855).
.qt.qetl.job.stream.bars.test_an_event_time_that_is_not_one_timestamp_column_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`event_time;:;`price];
        "*bars job bt_x's event_time price is not a timestamp column of the transform's input - it is of type f*";"a float column"];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`event_time;:;`source_time`sym];
        "*bars job bt_x's event_time must be one column name, a symbol*";"a list of columns"];
    .qunit.assertFalse[`bt_x in .qetl.job.stream.defined[];"and nothing is registered"]};

/ #2854: a bars job down while the plant rolled restarted into the new day's log
/ alone, so the windows of the day that ended it held open (or that filled while
/ it was down) were never published, and nothing said so.
.qt.qetl.job.stream.bars.midnight_transport:{[]
    `connect`publisher`subscribe`timer`earlier_days`plant_day`has_log`recovery`plant_roll!(
        {[] };
        {[] {[t;x] .qt.qetl.job.stream.bars.sent,:enlist (t;x); count x}};
        {[tbls;h;replay] .qetl.tick.replay[.qetl.tick.log_path;{[tbls;h;t;r] if[t in tbls; h[t;r]]}[tbls;h]]};
        {[n;p;f] };
        {[tbls;a;b] .qetl.tick.earlier_days[tbls;a;b]};
        {[] .qetl.tick.plant_day[]};
        {[dt] .qetl.tick.has_log dt};
        0b;
        {[] `timestamp$.qetl.tick.plant_day[]})}

.qt.qetl.job.stream.bars.test_a_job_down_across_the_roll_withholds_the_windows_of_the_day_that_ended:{[t]
    dir:"build/test-bars-midnight";
    system"rm -rf ",dir; system"mkdir -p ",dir;
    setenv[`UQF_STATUS_DIR;dir,"/status"];
    d1:2026.10.08; d2:2026.10.09;
    fill:.qt.qetl.job.stream.bars.fill;
    .qetl.tick.reset[];
    .qetl.tick.open_log[dir;`midn;d1];
    / up on d1 until 23:58:30, holding the 23:58 window open
    .qetl.tick.record (`upd;`bt_fills;fill[d1+0D23:58:10;`EURUSD;1f;1.10]);
    nm:.qt.qetl.job.stream.bars.job `bt_midnight;
    `.qt.qetl.job.stream.bars.clock set d1+0D23:58:30;
    r1:@[{.qetl.job.stream.start[x;.qt.qetl.job.stream.bars.midnight_transport[]]; ""};nm;{[e] e}];
    / down: a 23:59 fill, the roll, a fill of the new day
    .qetl.tick.record (`upd;`bt_fills;fill[d1+0D23:59:20;`EURUSD;1f;1.11]);
    .qetl.tick.roll d2;
    .qetl.tick.record (`upd;`bt_fills;fill[d2+0D00:00:40;`EURUSD;1f;1.12]);
    / restarted at 00:01:10, ticking at 00:02:10
    .qt.qetl.job.stream.bars.job nm;
    `.qt.qetl.job.stream.bars.clock set d2+0D00:01:10;
    lines:.qt.support.captured_log[0b] {[nm;u] @[{.qetl.job.stream.start[x;.qt.qetl.job.stream.bars.midnight_transport[]]; ""};nm;{[e] e}]}[nm];
    r2:"";
    `.qt.qetl.job.stream.bars.clock set d2+0D00:02:10;
    (.qt.qetl.job.stream.bars.ns[nm;`on_timer])[::];
    bars:exec bar_start from .qt.qetl.job.stream.bars.published[];
    .qetl.tick.reset[];
    `.qetl.job.stream.running set .qetl.job.stream.running except nm;
    .qunit.assertEquals[(r1;r2);("";"");"both starts come up"];
    .qunit.assertEquals[asc bars;enlist d2+0D00:00;"the windows of the day that ended are withheld (#3516): a published row is filed in the day it is published in; the new day's is published"];
    w:lines where (`WARNING=first each lines) and lines[;2] like "the catch-up closed windows of a day the plant had already rolled past*";
    .qunit.assertEquals[count w;1;"and the withholding is said once"];
    .qunit.assertEquals[(w[0;3]`job;w[0;3]`day;w[0;3]`windows);(nm;d1;2);"naming the job, the day and the windows"];
    .qunit.assertTrue[0<count ss[w[0;2];"`uqs job gaps bt_midnight --last 7d` names, if the job has a twin"];"and what refills them: no twin is loaded here, so none is said to be missing"]};

/ #3516 N05: the warning names the bounded twin that refills the day, and a window of the plant's current day is kept.
.qt.qetl.job.stream.bars.test_only_windows_ended_by_the_roll_are_withheld_and_the_real_twin_is_named:{[t]
    nm:.qt.qetl.job.stream.bars.job `bt_midnight;
    (` sv (.qetl.job.stream.namespace nm),`pending) set .qetl.job.stream.bars.assign[0D00:01;`time;.qt.qetl.job.stream.bars.fill[2026.10.08D23:58:10;`EURUSD;1f;1.1],.qt.qetl.job.stream.bars.fill[2026.10.09D00:00:10;`EURUSD;1f;1.1]];
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] 2026.10.09D00:00:00};
    n:.qetl.job.stream.bars.withhold_rolled nm;
    kept:exec bar_start from get ` sv (.qetl.job.stream.namespace nm),`pending;
    .qunit.assertEquals[(n;kept);(1;enlist 2026.10.09D00:00);"only the window ended by the roll is withheld; the current day's stays open"];
    / exec_bars has a twin: the warning gives its refill command
    en:`exec_bars;
    .qetl.job.stream.reset en;
    (` sv (.qetl.job.stream.namespace en),`pending) set .qetl.job.stream.bars.assign[(.qetl.job.stream.bars.def en)`width;(.qetl.job.stream.bars.def en)`event_time;.qt.qetl.job.stream.bars.fill[2026.10.08D23:58:10;`EURUSD;1f;1.1]];
    .qetl.job.stream.rolling.roll_hooks[en]:enlist {[] 2026.10.09D00:00:00};
    (` sv (.qetl.job.stream.namespace en),`now) set {[] 2026.10.09D00:01:00};
    lines:.qt.support.captured_log[0b] {[en;u] .qetl.job.stream.bars.withhold_rolled en}[en];
    w:lines where `WARNING=first each lines;
    .qunit.assertTrue[0<count ss[first w[;2];"uqs job backfill hdb_exec_bars_backfill --from 2026.10.08D23:58:00"];"the warning gives the twin's refill command"]};

/ A restarted job holds none of the windows before the roll: a late row of one, logged after the roll and replayed or received now, is
/ refused as a running job refuses it - never opened as a partial bar of the closed day.
.qt.qetl.job.stream.bars.test_a_restart_after_the_roll_refuses_a_late_row_of_the_closed_day:{[t]
    nm:.qt.qetl.job.stream.bars.job `bt_midnight;
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] 2026.10.09D00:00:00};
    `.qt.qetl.job.stream.bars.clock set 2026.10.09D00:00:03;
    .qetl.job.stream.bars.withhold_rolled nm;
    ns:.qetl.job.stream.namespace nm;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.08D23:59:55;`EURUSD;1f;1.1]];
    .qunit.assertEquals[(get ` sv ns,`closed_before;count get ` sv ns,`pending);(2026.10.09D00:00:00;0);"no window of the closed day is opened"];
    .qunit.assertEquals[(get ` sv ns,`dropped)`reason;enlist `late;"the row is refused as late"]};

/ An ordinary start - the plant's log opened mid-day, which plant_roll reports as the roll - must not drop the bar the log opened in:
/ the window CONTAINING the roll stays open, whatever the bar width.
.qt.qetl.job.stream.bars.test_a_start_with_the_log_opened_mid_bar_keeps_that_bar_open:{[t]
    nm:.qt.qetl.job.stream.bars.job `bt_midnight;
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] 2026.10.09D00:00:30};
    `.qt.qetl.job.stream.bars.clock set 2026.10.09D00:00:35;
    .qetl.job.stream.bars.withhold_rolled nm;
    ns:.qetl.job.stream.namespace nm;
    .qunit.assertEquals[get ` sv ns,`closed_before;2026.10.09D00:00:00;"the bar containing the roll is the first not closed"];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D00:00:32;`EURUSD;1f;1.1]];
    .qunit.assertEquals[(count get ` sv ns,`pending;count get ` sv ns,`dropped);(1;0);"a row of that bar is kept, not dropped as late"]};

.qt.qetl.job.stream.bars.test_a_transport_that_cannot_replay_earlier_days_says_what_is_lost:{[t]
    dir:"build/test-bars-midnight-nolog";
    system"rm -rf ",dir;
    setenv[`UQF_STATUS_DIR;dir];
    .qetl.job.stream.mark_day_ran[`bt_midnight_x;2026.10.08];
    tr:enlist[`plant_day]!enlist {[] 2026.10.09};
    lines:.qt.support.captured_log[0b] {[tr;unused] .qetl.job.stream.catch_up_restore[`bt_midnight_x;tr;enlist `bt_fills;{[t;x]}]}[tr];
    e:lines where `ERROR=first each lines;
    .qunit.assertEquals[count e;1;"one error"];
    .qunit.assertTrue[e[0;2] like "*down across an end of day, and this transport cannot replay earlier days*";"saying what is never published"];
    .qunit.assertEquals[e[0;3]`last_day_ran;2026.10.08;"from which day"]};

/ #3372 (COREC3-7): a job down for days read every day's log in one call, so all
/ of it was in memory at once. Each day is now read and replayed alone, in order.
.qt.qetl.job.stream.bars.test_a_job_down_for_days_reads_each_days_log_on_its_own:{[t]
    dir:"build/test-bars-days";
    system"rm -rf ",dir;
    setenv[`UQF_STATUS_DIR;dir];
    nm:.qt.qetl.job.stream.bars.job `bt_midnight;
    .qetl.job.stream.mark_day_ran[nm;2026.10.06];
    `.qt.qetl.job.stream.bars.asked set ();
    `.qt.qetl.job.stream.bars.seen set ();
    tr:`earlier_days`plant_day`has_log!(
        {[tbls;a;b] .qt.qetl.job.stream.bars.asked,:enlist (tbls;a;b); enlist (`bt_fills;([] day:enlist a))};
        {[] 2026.10.09};
        {[dt] 1b});
    n:.qetl.job.stream.catch_up_restore[nm;tr;`bt_fills`bt_bars;{[t;x] .qt.qetl.job.stream.bars.seen,:x`day}];
    .qunit.assertEquals[.qt.qetl.job.stream.bars.asked;{(`bt_fills`bt_bars;x;x)} each 2026.10.06+til 3;"one call per day, every table: a bars job reads each day it held windows of"];
    .qunit.assertEquals[.qt.qetl.job.stream.bars.seen;2026.10.06+til 3;"replayed in day order"];
    .qunit.assertEquals[n;3;"and counted"]};

/ An end of day the job closed moves its marker on; one whose on_endofday threw keeps it.
.qt.qetl.job.stream.bars.test_an_end_of_day_moves_the_day_it_ran_on_only_when_it_closed:{[t]
    dir:"build/test-bars-midnight-eod";
    system"rm -rf ",dir;
    setenv[`UQF_STATUS_DIR;dir];
    nm:.qt.qetl.job.stream.bars.job `bt_midnight;
    keep:.qetl.job.stream.running;
    `.qetl.job.stream.running set enlist nm;
    .qetl.job.stream.end_of_day 2026.10.08;
    closed:.qetl.job.stream.last_day_ran nm;
    .qetl.job.stream.wire[nm;{[t;x] '"plant gone"}];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D23:59:00;`EURUSD;1f;1.1]];
    .qetl.job.stream.end_of_day 2026.10.09;
    failed:.qetl.job.stream.last_day_ran nm;
    `.qetl.job.stream.running set keep;
    .qunit.assertEquals[closed;2026.10.09;"the day after the one it closed"];
    .qunit.assertEquals[failed;2026.10.09;"and not moved past a day whose windows it could not publish"]};

.qt.qetl.job.stream.bars.test_a_zero_width_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`width;:;0D];
        "*bt_x's width must be a positive timespan*";"a window has to have an extent"]};

.qt.qetl.job.stream.bars.test_a_width_that_does_not_divide_an_hour_is_refused:{[t]
    / #2422: a 13-minute window straddles midnight, and end of day closed it early
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`width;:;0D00:13];
        "*bt_x's width 0D00:13:00.000000000 does not divide an hour*";"a window would straddle the roll"];
    / #3429: the plant rolls on a whole UTC hour (21:00 for 17:00 New York), which a 2h window straddles
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`width;:;0D02];
        "*bt_x's width 0D02:00:00.000000000 does not divide an hour - a window would straddle the plant's roll*";"dividing a day is not enough"];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`width;:;2D];
        "*bt_x's width 2D00:00:00.000000000 does not divide an hour*";"and so would one longer than a day"]};

.qt.qetl.job.stream.bars.test_a_transform_that_does_not_name_the_window_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`transform;:;`hdb_exec_bars];
        "*bt_x's transform input carries no bar_start*";"the twin's transform reads raw fills"]};

.qt.qetl.job.stream.bars.test_the_retired_publishes_key_is_refused_and_outputs_holds_exactly_one_table:{[t]
    old:(`outputs _ .qt.qetl.job.stream.bars.decl[]),enlist[`publishes]!enlist `bt_out;
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];old;
        "*declares publishes, which is now outputs - rename the key*";"the old spelling is refused with its migration"];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`outputs;:;`bt_a`bt_b];
        "*outputs must be a symbol list of exactly one table*";"a job of this kind writes one table"];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`outputs;:;`bt_a];
        "*outputs must be a symbol list of exactly one table*";"an atom is not a list of one"]};

.qt.qetl.job.stream.bars.test_an_unknown_key_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];.qt.qetl.job.stream.bars.decl[],enlist[`horizon]!enlist 0D00:00:01;
        "*declares horizon, which a bars job does not take*";"not a horizon job"]};

/ --- windows ---------------------------------------------------------------

.qt.qetl.job.stream.bars.test_windows_are_half_open_on_the_event_time:{[t]
    rows:([] st:.qt.qetl.job.stream.bars.t0+0 -1 59999999999 60000000000 60000000001);
    .qunit.assertEquals[(.qetl.job.stream.bars.assign[0D00:01;`st;rows])`bar_start;
        (.qt.qetl.job.stream.bars.t0;.qt.qetl.job.stream.bars.t0-0D00:01:00;.qt.qetl.job.stream.bars.t0;.qt.qetl.job.stream.bars.t0+0D00:01:00;.qt.qetl.job.stream.bars.t0+0D00:01:00);
        "a row exactly on a boundary opens the window that starts there"]};

.qt.qetl.job.stream.bars.test_an_empty_interval_has_no_bar:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_a;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:10;`EURUSD;1f;1.1]];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:02:10;`EURUSD;1f;1.3]];
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:05:00;
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.clock];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.published[])`bar_start;.qt.qetl.job.stream.bars.t0,.qt.qetl.job.stream.bars.t0+0D00:02:00;
        "the 10:01 minute held no fill and has no bar"]};

/ --- closing ---------------------------------------------------------------

.qt.qetl.job.stream.bars.test_a_window_closes_once_its_lateness_has_passed_and_publishes_once:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_b;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;2f;1.1]];
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:01:04.999999999];0;"one nanosecond inside the allowance: still open"];
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:01:05];1;"end plus lateness: closed"];
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:09:00];0;"never again"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.sent;1;"one publish"];
    .qunit.assertEquals[first first .qt.qetl.job.stream.bars.sent;`bt_bar;"to the declared table"]};

.qt.qetl.job.stream.bars.test_a_published_bar_is_the_aggregation:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_c;
    {.qt.qetl.job.stream.bars.feed[x;y]}[nm] each (.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:50;`EURUSD;3f;1.12];.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:05;`EURUSD;1f;1.10];.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:20;`EURUSD;2f;1.11]);
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:02:00];
    b:first .qt.qetl.job.stream.bars.published[];
    .qunit.assertEquals[b`open`high`low`close`volume`trades;(1.10;1.12;1.10;1.12;6f;3);"open and close by source_time, not arrival"];
    .qunit.assertEquals[b`vwap;6.68%6;"size-weighted"]};

.qt.qetl.job.stream.bars.test_a_late_row_within_the_allowance_amends_its_window:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_d;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.20]];
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:01:03;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:10;`EURUSD;1f;1.10]];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:01:05];
    b:first .qt.qetl.job.stream.bars.published[];
    .qunit.assertEquals[(b`open;b`volume;b`trades);(1.10;2f;2);"the late row opens the bar"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`dropped];0;"nothing dropped"]};

.qt.qetl.job.stream.bars.test_a_late_row_beyond_the_allowance_is_dropped_and_the_bar_is_not_republished:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_e;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.20]];
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:01:05;
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.clock];
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:01:06;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:10;`EURUSD;1f;1.10]];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.clock];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.sent;1;"the bar went out once"];
    .qunit.assertEquals[(first .qt.qetl.job.stream.bars.published[])`open;1.20;"and without the late row"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.ns[nm;`dropped])`reason;enlist `late;"the drop is on the ledger"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`pending];0;"and not buffered"]};

.qt.qetl.job.stream.bars.test_a_publish_that_throws_leaves_the_windows_for_the_next_tick:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_f;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.20]];
    .qetl.job.stream.wire[nm;{[t;x] '"plant down"}];
    .qunit.assertThrows[.qt.qetl.job.stream.bars.ns[nm;`close_ready];.qt.qetl.job.stream.bars.t0+0D00:02:00;"*plant down*";"the error reaches the timer"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`pending];1;"still buffered"];
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.bars.sent,:enlist (t;x); count x}];
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:02:00];1;"published on the next tick"]};

/ #2423: on the plant's own `time` the default lateness is 0D, and the plant stamps a row
/ before the job sees it. A row stamped just inside a window that is still pending must be
/ bucketed, not dropped because the job's clock has passed the window's end.
/ A bars job counting ticks on the plant's `time`, event_time and lateness left to their defaults,
/ state emptied and publish recorded. Returns its namespace.
.qt.qetl.job.stream.bars.time_job:{[]
    if[not `bt_tcount in .qetl.transform.defined[];
        .qetl.transform.define[`bt_tcount;`inputs`output`fn`examples!(
            enlist[`ev]!enlist ([] time:`timestamp$(); sym:`symbol$(); price:`float$(); bar_start:`timestamp$());
            ([] sym:`symbol$(); bar_start:`timestamp$(); trades:`long$());
            {[ev] 0!select trades:count i by sym, bar_start from ev};
            enlist `inputs`expected!(enlist[`ev]!enlist ([] time:enlist 2026.10.09D10:00:01; sym:enlist `A; price:enlist 1f; bar_start:enlist 2026.10.09D10:00);
                ([] sym:enlist `A; bar_start:enlist 2026.10.09D10:00; trades:enlist 1)))]];
    nm:`bt_tm;
    if[not nm in .qetl.job.stream.bars.defined[];
        / event_time and lateness left to their defaults
        .qetl.job.stream.at_bars[nm;`procname`events`transform`outputs`width`period!(`bttm1;`bt_ticks;`bt_tcount;enlist `bt_tbar;0D00:01;0D00:00:01)]];
    ns:.qetl.job.stream.namespace nm;
    .qetl.job.stream.reset nm;
    (` sv ns,`now) set {[] .qt.qetl.job.stream.bars.clock};
    `.qt.qetl.job.stream.bars.sent set ();
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.bars.sent,:enlist (t;x); count x}];
    ns}

.qt.qetl.job.stream.bars.test_on_the_plants_time_a_row_is_late_only_when_its_window_is_out:{[t]
    ns:.qt.qetl.job.stream.bars.time_job[];
    .qunit.assertEquals[(.qetl.job.stream.bars.def `bt_tm)`event_time`lateness;(`time;0D);"the defaults"];
    tick:{[tm;px] ([] time:enlist tm; sym:enlist `A; price:enlist px)};
    on_batch:get ` sv ns,`on_batch;
    `.qt.qetl.job.stream.bars.clock set 2026.10.09D10:00:30;
    on_batch[`bt_ticks;tick[2026.10.09D10:00:30;1f]];
    / stamped by the plant 0.1ms before the minute, delivered 0.1ms after it
    `.qt.qetl.job.stream.bars.clock set 2026.10.09D10:01:00.000100;
    on_batch[`bt_ticks;tick[2026.10.09D10:00:59.999900;2f]];
    .qunit.assertEquals[count get ` sv ns,`dropped;0;"the window was still pending: nothing dropped"];
    (get ` sv ns,`close_ready) 2026.10.09D10:01:00.5;
    .qunit.assertEquals[exec trades from .qt.qetl.job.stream.bars.published[];enlist 2;"the bar holds both rows"];
    / once the window is out, a row for it is refused
    on_batch[`bt_ticks;tick[2026.10.09D10:00:59.9999;3f]];
    .qunit.assertEquals[exec reason from get ` sv ns,`dropped;enlist `late;"a row for a published window is late"]};

/ --- end of day ------------------------------------------------------------

.qt.qetl.job.stream.bars.test_end_of_day_closes_the_days_open_windows_and_no_others:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_g;
    last_min:2026.10.09D23:59:00;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[last_min+0D00:00:30;`EURUSD;1f;1.20]];
    `.qt.qetl.job.stream.bars.clock set 2026.10.10D00:00:03;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.10D00:00:01;`EURUSD;4f;1.30]];
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`on_endofday][.qt.qetl.job.stream.bars.d1];1;"the 23:59 window"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.published[])`bar_start;enlist last_min;"published before its lateness had passed"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.ns[nm;`pending])`bar_start;enlist 2026.10.10D00:00:00;"the new day's window stays open"];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[last_min+0D00:00:40;`EURUSD;9f;1.50]];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`dropped];1;"a late row for the closed window is refused"];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][2026.10.10D00:02:00];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.sent;2;"the last window is not published twice"]};

/ end_of_day `lateness: a source-clocked job whose rows land after the roll keeps the day's last window open until its end plus the lateness.
.qt.qetl.job.stream.bars.test_end_of_day_lateness_keeps_the_last_window_open_until_its_lateness_has_passed:{[t]
    if[not `bt_lat in .qetl.job.stream.bars.defined[];
        .qetl.job.stream.at_bars[`bt_lat;`procname`events`event_time`end_of_day`transform`outputs`width`lateness`period!(
            `bt_lat1;`bt_fills;`source_time;`lateness;`exec_bars;enlist `bt_bar;0D00:01:00;0D00:00:30;0D00:00:01)]];
    nm:.qt.qetl.job.stream.bars.job`bt_lat;
    last_min:2026.10.09D23:59:00;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D23:58:30;`EURUSD;1f;1.20]];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[last_min+0D00:00:30;`EURUSD;4f;1.30]];
    `.qt.qetl.job.stream.bars.clock set 2026.10.10D00:00:05;
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`on_endofday][.qt.qetl.job.stream.bars.d1];1;"only the 23:58 window: its end plus the lateness has passed"];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[last_min+0D00:00:40;`EURUSD;9f;1.50]];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`dropped];0;"a row stamped after the roll still amends the 23:59 window"];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][2026.10.10D00:00:31];
    p:.qt.qetl.job.stream.bars.published[];
    .qunit.assertEquals[p`bar_start;2026.10.09D23:58:00 2026.10.09D23:59:00;"the timer closes it once the lateness has passed"]};

/ #3261: a check that held the bars (on_fail `hold) saw their windows evicted and marked closed all the same, so
/ the bars were never published, not even once the check passed.
.qt.qetl.job.stream.bars.flagged:1b
.qt.qetl.job.stream.bars.switched:{[rows]
    $[.qt.qetl.job.stream.bars.flagged;
        ([] check:enlist `gate; status:enlist `breach; detail:enlist "upstream flagged");
        ([] check:`symbol$(); status:`symbol$(); detail:())]}

.qt.qetl.job.stream.bars.test_bars_a_check_holds_stay_open_until_it_passes:{[t]
    if[not `bt_hold in .qetl.job.stream.bars.defined[];
        .qetl.job.stream.at_bars[`bt_hold;`procname`events`event_time`transform`outputs`width`lateness`period`check`on_fail!(
            `bt_hold1;`bt_fills;`source_time;`exec_bars;enlist `bt_bar;0D00:01:00;0D00:00:05;0D00:00:01;.qt.qetl.job.stream.bars.switched;`hold)]];
    nm:.qt.qetl.job.stream.bars.job`bt_hold;
    `.qt.qetl.job.stream.bars.flagged set 1b;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.1]];
    .qt.support.captured_log[0b] {[nm;x] .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:01:10]}[nm];
    .qunit.assertEquals[(count .qt.qetl.job.stream.bars.sent;count .qt.qetl.job.stream.bars.ns[nm;`pending];count .qt.qetl.job.stream.bars.ns[nm;`closed]);0 1 0;
        "held: nothing sent, the row kept, the window not closed"];
    `.qt.qetl.job.stream.bars.flagged set 0b;
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:01:20];1;"the next tick publishes it once the check passes"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.published[])`bar_start;enlist .qt.qetl.job.stream.bars.t0;"the held window's bar"]};

/ #3388: under on_fail `drop a check that names the only bad bar's row is the declared loss - its window closes, as it
/ does when a good bar closes beside it - rather than held open and re-checked every tick.
.qt.qetl.job.stream.bars.too_big:{[x] b:where x[`volume]>5; ([] check:(count b)#`too_big; status:(count b)#`fail; detail:(count b)#enlist ""; row:b)}

.qt.qetl.job.stream.bars.test_bars_a_drop_check_naming_every_row_closes_the_window:{[t]
    if[not `bt_drop_all in .qetl.job.stream.bars.defined[];
        .qetl.job.stream.at_bars[`bt_drop_all;`procname`events`event_time`transform`outputs`width`lateness`period`check`on_fail!(
            `bt_drop_all1;`bt_fills;`source_time;`exec_bars;enlist `bt_bar;0D00:01:00;0D00:00:05;0D00:00:01;.qt.qetl.job.stream.bars.too_big;`drop)]];
    nm:.qt.qetl.job.stream.bars.job`bt_drop_all;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;9f;1.1]];
    .qt.support.captured_log[0b] {[nm;x] .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:01:10]}[nm];
    .qunit.assertEquals[(count .qt.qetl.job.stream.bars.sent;count .qt.qetl.job.stream.bars.ns[nm;`pending];count .qt.qetl.job.stream.bars.ns[nm;`closed]);0 0 1;
        "dropped: nothing sent, the row gone, the window closed"]};

/ #3261: end of day under `lateness left the day's last window open but moved the day marker past the day, so a restart
/ before the timer closed it replayed nothing of that day and the window's rows were lost.
.qt.qetl.job.stream.bars.test_a_window_end_of_day_leaves_open_holds_the_day_marker:{[t]
    dir:"build/test-bars-open-day";
    system"rm -rf ",dir;
    setenv[`UQF_STATUS_DIR;dir];
    if[not `bt_lat_mark in .qetl.job.stream.bars.defined[];
        .qetl.job.stream.at_bars[`bt_lat_mark;`procname`events`event_time`end_of_day`transform`outputs`width`lateness`period!(
            `bt_lat_mark1;`bt_fills;`source_time;`lateness;`exec_bars;enlist `bt_bar;0D00:01:00;0D00:10:00;0D00:00:01)]];
    nm:.qt.qetl.job.stream.bars.job`bt_lat_mark;
    keep:.qetl.job.stream.running;
    `.qetl.job.stream.running set enlist nm;
    .qetl.job.stream.mark_day_ran[nm;.qt.qetl.job.stream.bars.d1];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D23:59:30;`EURUSD;1f;1.1]];
    `.qt.qetl.job.stream.bars.clock set 2026.10.10D00:00:01;
    .qetl.job.stream.end_of_day .qt.qetl.job.stream.bars.d1;
    held:.qetl.job.stream.last_day_ran nm;
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][2026.10.10D00:10:01];
    moved:.qetl.job.stream.last_day_ran nm;
    `.qetl.job.stream.running set keep;
    .qunit.assertEquals[held;.qt.qetl.job.stream.bars.d1;"the day stays unclosed while its last window is open"];
    .qunit.assertEquals[(count .qt.qetl.job.stream.bars.sent;moved);(1;.qt.qetl.job.stream.bars.d1+1);"and moves on once the timer closes it"]};

/ #3261: end of day cut the day at UTC midnight, not at the plant's roll: a plant rolling at 21:00 UTC had the new day's
/ first window closed at its end of day, and that window's later rows dropped as late.
.qt.qetl.job.stream.bars.test_end_of_day_cuts_at_the_plants_roll:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_roll;
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] 2026.10.09D21:00:00};
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D20:59:30;`EURUSD;1f;1.1]];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D21:00:05;`EURUSD;2f;1.2]];
    `.qt.qetl.job.stream.bars.clock set 2026.10.09D21:00:06;
    n:.qt.qetl.job.stream.bars.ns[nm;`on_endofday][.qt.qetl.job.stream.bars.d1];
    .qetl.job.stream.rolling.roll_hooks:(enlist nm) _ .qetl.job.stream.rolling.roll_hooks;
    .qunit.assertEquals[(n;(.qt.qetl.job.stream.bars.published[])`bar_start);(1;enlist 2026.10.09D20:59:00);"only the window before the roll"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.ns[nm;`pending])`bar_start;enlist 2026.10.09D21:00:00;"the new plant day's window stays open"]};

/ A plant whose roll lies more than a day from UTC midnight (17:00 Los Angeles plus 17 hours): its roll is the end of day,
/ not the midnight fallback, which lies in the day before.
.qt.qetl.job.stream.bars.test_a_roll_more_than_a_day_from_utc_midnight_is_the_roll:{[t]
    nm:`bt_far_roll;
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] 2026.01.16D01:00:00};
    r:.qetl.job.stream.bars.roll_of[nm;2026.01.14];
    .qetl.job.stream.rolling.roll_hooks:(enlist nm) _ .qetl.job.stream.rolling.roll_hooks;
    .qunit.assertEquals[r;2026.01.16D01:00:00.000000000;"the hook's roll, 25 hours past the day after's UTC midnight"]};

/ A roll hook that throws at end of day (the plant's handle lost at the roll) falls back on the last roll it reported,
/ moved to this day, not UTC midnight: on a 21:00 UTC plant midnight closed the next three hours as late (hunt 1220 bars #1).
.qt.qetl.job.stream.bars.test_end_of_day_with_a_failing_roll_hook_cuts_at_the_last_known_roll:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_lost_roll;
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] '"the plant handle is closed"};
    .qetl.job.stream.rolling.known_roll[nm]:2026.10.08D21:00:00;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D20:59:30;`EURUSD;1f;1.1]];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D21:00:05;`EURUSD;2f;1.2]];
    `.qt.qetl.job.stream.bars.clock set 2026.10.09D21:00:06;
    n:.qt.qetl.job.stream.bars.ns[nm;`on_endofday][.qt.qetl.job.stream.bars.d1];
    .qetl.job.stream.rolling.roll_hooks:(enlist nm) _ .qetl.job.stream.rolling.roll_hooks;
    .qetl.job.stream.rolling.known_roll:(enlist nm) _ .qetl.job.stream.rolling.known_roll;
    .qunit.assertEquals[(n;.qt.qetl.job.stream.bars.ns[nm;`closed_before]);(1;2026.10.09D21:00:00);"cut at the day's roll, a day after the one last reported"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.ns[nm;`pending])`bar_start;enlist 2026.10.09D21:00:00;"the new plant day's window stays open"]};

/ #3383: the TorQ plant opens the new day's logs a timer tick and its end of day after the roll. Taken as the roll, that
/ instant became closed_before (#3337) and every row of the new day's first window - bar_start the roll itself - was
/ dropped as late. The plant's roll is the boundary, so the window stays open and is published.
.qt.qetl.job.stream.bars.test_end_of_day_close_keeps_the_new_days_first_window_on_a_torq_plant:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_torq_roll;
    / a plant rolling at 21:00 UTC that opened the new day's logs 0.3s later
    stp:{[q] (2026.10.10D21:00:00;0D 0D;2026.10.09D21:00:00.300;0D 0D;0D21)};
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[stp;unused] .qtorq.plant_roll stp}[stp];
    `.qt.qetl.job.stream.bars.clock set 2026.10.09D21:00:01;
    .qt.qetl.job.stream.bars.ns[nm;`on_endofday][.qt.qetl.job.stream.bars.d1];
    .qt.support.captured_log[0b] {[nm;x]
        .qt.qetl.job.stream.bars.feed[nm;update time:2026.10.09D21:00:10.1 from .qt.qetl.job.stream.bars.fill[2026.10.09D21:00:10;`EURUSD;1f;1.1]];
        .qt.qetl.job.stream.bars.feed[nm;update time:2026.10.09D21:00:40.1 from .qt.qetl.job.stream.bars.fill[2026.10.09D21:00:40;`EURUSD;1f;1.2]]}[nm];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][2026.10.09D21:05];
    .qetl.job.stream.rolling.roll_hooks:(enlist nm) _ .qetl.job.stream.rolling.roll_hooks;
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`closed_before];2026.10.09D21:00:00;"closed before the roll, not the log's opening"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`dropped];0;"no row of the new day is late"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.published[])`bar_start;enlist 2026.10.09D21:00:00;"its first bar is published"]};

.qt.qetl.job.stream.bars.test_an_unknown_end_of_day_is_refused:{[t]
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_x;];@[.qt.qetl.job.stream.bars.decl[];`end_of_day;:;`never];
        "*bars job bt_x's end_of_day must be `close or `lateness*";"the two kinds named"];
    .qunit.assertFalse[`bt_x in .qetl.job.stream.defined[];"and nothing is registered"]};

.qt.qetl.job.stream.bars.test_the_kind_registers_its_end_of_day_hook:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_h;
    .qunit.assertTrue[`on_endofday in key .qetl.job.stream.def nm;"the runner calls it"];
    .qunit.assertTrue[(.qetl.job.stream.def nm)`replay;"and replays"];
    .qunit.assertEquals[(.qetl.job.stream.def nm)`restore_from;enlist `bt_bar;"from its own bars"]};

/ --- replay ----------------------------------------------------------------

/ A restart that replays the log holds the windows that were open and
/ publishes none that were closed - the same bars as a process left running.
.qt.qetl.job.stream.bars.test_a_replay_rebuilds_open_windows_and_does_not_republish_closed_ones:{[t]
    r1:.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:10;`EURUSD;1f;1.10];
    r2:.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:40;`EURUSD;1f;1.20];
    r3:.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:01:20;`EURUSD;2f;1.30];
    / the process left running: rows, the first window closes, the second later
    nm:.qt.qetl.job.stream.bars.job`bt_i;
    .qt.qetl.job.stream.bars.feed[nm;r1]; .qt.qetl.job.stream.bars.feed[nm;r2]; .qt.qetl.job.stream.bars.feed[nm;r3];
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:01:05;
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.clock];
    first_bar:.qt.qetl.job.stream.bars.published[];
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:02:05;
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.clock];
    running:.qt.qetl.job.stream.bars.published[];
    / the restarted process, long after: replays the log, then ticks
    nm:.qt.qetl.job.stream.bars.job`bt_i;
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:03:00;
    `.qetl.job.stream.replaying set 1b;
    r:@[{[nm;a;b;c;bar] .qt.qetl.job.stream.bars.feed[nm;a]; .qt.qetl.job.stream.bars.feed[nm;b]; .qt.qetl.job.stream.bars.feed[nm;c]; (.qt.qetl.job.stream.bars.ns[nm;`on_batch])[`bt_bar;bar]; 1b}[nm;r1;r2;r3];first_bar;{x}];
    `.qetl.job.stream.replaying set 0b;
    .qunit.assertEquals[r;1b;"the replay ran"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.ns[nm;`pending])`price;enlist 1.30;"only the open window was rebuilt"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.sent;0;"nothing published while replaying"];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.clock];
    after:.qt.qetl.job.stream.bars.published[];
    .qunit.assertEquals[(first_bar,after);running;"the closed bar from the log plus the rebuilt one are the running process's"]};

/ A row dropped live as late, in a window that never got a bar, stays dropped
/ across a restart: it is not buffered and no bar appears for it (#993).
.qt.qetl.job.stream.bars.test_a_row_dropped_live_as_late_stays_dropped_on_replay:{[t]
    / event 10:00:30, received (time) 10:05:00: its window [10:00,10:01) closed at 10:01:05
    late:update time:.qt.qetl.job.stream.bars.t0+0D00:05:00 from .qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.10];
    nm:.qt.qetl.job.stream.bars.job`bt_l;
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:05:00;
    .qt.qetl.job.stream.bars.feed[nm;late];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`dropped];1;"live: dropped as late"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`pending];0;"live: not buffered"];
    nm:.qt.qetl.job.stream.bars.job`bt_l;
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:06:00;
    `.qetl.job.stream.replaying set 1b;
    r:@[{[nm;x] .qt.qetl.job.stream.bars.feed[nm;x]; 1b}[nm];late;{x}];
    `.qetl.job.stream.replaying set 0b;
    .qunit.assertEquals[r;1b;"the replay ran"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`dropped];1;"replay: dropped again"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`pending];0;"replay: not buffered"];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.clock];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.published[];0;"no bar for a row the live process refused"]};

/ A row received in time is still buffered on replay: receipt time, not the
/ event time, decides, so an old event that arrived promptly is not lost.
.qt.qetl.job.stream.bars.test_a_row_received_in_time_is_buffered_on_replay:{[t]
    early:update time:.qt.qetl.job.stream.bars.t0+0D00:01:02 from .qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.10];
    nm:.qt.qetl.job.stream.bars.job`bt_e;
    `.qetl.job.stream.replaying set 1b;
    r:@[{[nm;x] .qt.qetl.job.stream.bars.feed[nm;x]; 1b}[nm];early;{x}];
    `.qetl.job.stream.replaying set 0b;
    .qunit.assertEquals[r;1b;"the replay ran"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`pending];1;"within lateness at receipt: buffered"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`dropped];0;"and not dropped"]};

/ --- the twin --------------------------------------------------------------

.qt.qetl.job.stream.bars.test_the_backfill_twin_builds_the_live_bars_from_the_same_rows:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_j;
    rows:([] source_time:.qt.qetl.job.stream.bars.t0+(0D00:00:01*7 33 59 60 61 119 130 185);
        sym:`EURUSD`USDJPY`EURUSD`EURUSD`USDJPY`EURUSD`EURUSD`USDJPY;
        venue:8#`fx; fill_id:8#enlist "";
        size:1 2 3 4 5 6 7 8f; price:1.1 150 1.2 1.15 151 1.3 1.25 149);
    .qt.qetl.job.stream.bars.feed[nm;update time:source_time from rows];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:10:00];
    live:`sym`bar_start xasc .qt.qetl.job.stream.bars.published[];
    twin:.qpipe.job.hdb_exec_bars_backfill.bars rows;
    .qunit.assertEquals[(cols live)#`sym`bar_start xasc twin;live;"one aggregation, two lifecycles"];
    .qunit.assertEquals[twin`time;twin[`bar_start]+0D00:01;"the twin stamps the window's end"];
    .qunit.assertEquals[count live;6;"EURUSD in minutes 0, 1, 2 and USDJPY in 0, 1, 3: no bar where a sym had no fill"]};

/ #2880: a fill with a null price or a size that is not positive builds no
/ bar, live or in the twin, so the vwap stays inside the bar's range and the
/ live job publishes no zero-volume bar its twin's check would refuse.
.qt.qetl.job.stream.bars.test_an_unusable_fill_builds_no_bar_live_or_in_the_twin:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_bad;
    t0:.qt.qetl.job.stream.bars.t0;
    rows:([] source_time:t0+0D00:00:01*10 20 30 70 80 90 100;
        sym:`EURUSD`EURUSD`EURUSD`EURUSD`EURUSD`EURUSD`EURUSD; venue:7#`fx; fill_id:7#enlist "";
        size:1e6 -1e6 1e6 0 0 0n 1e6; price:1.1 5.0 1.2 1.1 1.2 9.9 0n);
    saved:.qetl.log.ch.warn;
    `.qetl.log.ch.warn set {[channel;text;fields] `.qt.qetl.job.stream.bars.warned set (channel;text;fields);};
    r:@[{[nm;rows] .qt.qetl.job.stream.bars.feed[nm;update time:source_time from rows];
        .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:10:00];
        .qpipe.job.hdb_exec_bars_backfill.bars rows}[nm];rows;{[saved;e] `.qetl.log.ch.warn set saved; 'e}[saved]];
    `.qetl.log.ch.warn set saved;
    live:.qt.qetl.job.stream.bars.published[];
    .qunit.assertEquals[count live;1;"minute 0 has a bar; minute 1, all of whose fills are unusable, has none"];
    .qunit.assertEquals[first each live`volume`trades`low`high;(2e6;2;1.1;1.2);"only the two usable fills are barred"];
    .qt.support.assertApprox[first live`vwap;1.15;1e-12;"and the vwap is inside the bar's range"];
    .qunit.assertEquals[(cols live)#r;live;"the twin builds the same bar"];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.warned 2)`fills;5j;"the dropped fills are counted"];
    .qunit.assertEquals[count .qpipe.job.hdb_exec_bars_backfill.quality_check r;0;"and the twin's check passes what the live job publishes"]};

/ --- the quality gate (#1232) -----------------------------------------------

/ A quality gate that names the whole batch as offending when flagged, and
/ passes when not (#1232: the kind forwards check/on_fail to define).
.qt.qetl.job.stream.bars.gate:{[flag;x] n:$[flag;1;0]; ([] check:n#`always; status:n#`bad; detail:n#enlist "flagged")}

.qt.qetl.job.stream.bars.test_a_bars_job_can_declare_a_check_that_withholds_a_bar:{[t]
    .qetl.job.stream.at_bars[`bt_chk;@[.qt.qetl.job.stream.bars.decl[];`procname;:;`btchk1],`check`on_fail!(.qt.qetl.job.stream.bars.gate[1b];`hold)];
    nm:.qt.qetl.job.stream.bars.job`bt_chk;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;2f;1.1]];
    / changed by #3261: under on_fail `hold the window stays open for the next tick, rather than closed with its bar lost
    .qunit.assertEquals[.qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:02:00];0;"the window is held open"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.sent;0;"but the failing check withheld the bar"];
    .qunit.assertEquals[(.qetl.stream_health.of nm)`failed;1;"and counted it"];
    .qetl.job.stream.at_bars[`bt_chk_ok;@[.qt.qetl.job.stream.bars.decl[];`procname;:;`btchkok1],`check`on_fail!(.qt.qetl.job.stream.bars.gate[0b];`hold)];
    ok:.qt.qetl.job.stream.bars.job`bt_chk_ok;
    .qt.qetl.job.stream.bars.feed[ok;.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;2f;1.1]];
    .qt.qetl.job.stream.bars.ns[ok;`close_ready][.qt.qetl.job.stream.bars.t0+0D00:02:00];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.sent;1;"a passing check lets the bar through"]};

/ --- an output table shared with another job (#3153) ------------------------

/ #3153 STREAM-6: TorQ replays a day table by table, and when the bars' own log
/ came before the events', every replayed event of a closed window was recorded as
/ a late drop. It was in that bar: left out, and not counted late.
.qt.qetl.job.stream.bars.test_a_replay_of_the_output_log_first_records_no_late_rows:{[t]
    f:.qt.qetl.job.stream.bars.fill[.qt.qetl.job.stream.bars.t0+0D00:00:30;`EURUSD;1f;1.10];
    nm:.qt.qetl.job.stream.bars.job`bt_order;
    .qt.qetl.job.stream.bars.feed[nm;f];
    `.qt.qetl.job.stream.bars.clock set .qt.qetl.job.stream.bars.t0+0D00:01:05;
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][.qt.qetl.job.stream.bars.clock];
    bar:update time:.qt.qetl.job.stream.bars.clock from .qt.qetl.job.stream.bars.published[];
    nm:.qt.qetl.job.stream.bars.job`bt_order;
    `.qetl.job.stream.replaying set 1b;
    r:@[{[nm;bar;f] (.qt.qetl.job.stream.bars.ns[nm;`on_batch])[`bt_bar;bar]; .qt.qetl.job.stream.bars.feed[nm;f]; 1b}[nm;bar];f;{x}];
    `.qetl.job.stream.replaying set 0b;
    .qunit.assertEquals[r;1b;"the replay ran"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`pending];0;"the row of the published bar is not buffered again"];
    .qunit.assertEquals[count .qt.qetl.job.stream.bars.ns[nm;`dropped];0;"nor recorded as late"]};

/ #3153 STREAM-1: order_latency_events and order_latency_orders publish onto one
/ table, and each read the other's bars - echoed by the plant - as its own: an
/ echo evicted the other's open window and marked it closed, so its bar was never
/ published. Each reads back only the rows its `owns` names.
.qt.qetl.job.stream.bars.test_a_bar_of_a_job_sharing_the_output_does_not_close_this_ones_window:{[t]
    js:`order_latency_orders`order_latency_events;
    was:{get ` sv (.qetl.job.stream.namespace x),`now} each js;
    .qetl.job.stream.reset each js;
    .qetl.job.stream.wire[;{[t;x] .qt.qetl.job.stream.bars.sent,:enlist (t;x); count x}] each js;
    `.qt.qetl.job.stream.bars.sent set ();
    {[j] (` sv (.qetl.job.stream.namespace j),`now) set {[] 2026.10.09D11:00:06}} each js;
    o:([] time:enlist 2026.10.09D10:30:00; venue:`xsim; final_status:`filled; created_time:2026.10.09D10:00:00.000; ack_time:2026.10.09D10:00:00.002; first_fill_time:2026.10.09D10:00:00.052);
    .qpipe.job.order_latency_orders.on_batch[`order_lifecycle;o];
    e:([] time:enlist 2026.10.09D10:31:00; venue:`xsim; source_time:2026.10.09D10:30:59.990; sending_time:2026.10.09D10:30:59.995; receipt_time:2026.10.09D10:31:00);
    .qpipe.job.order_latency_events.on_batch[`order_events;e];
    .qpipe.job.order_latency_events.on_timer[::];
    echo:update time:2026.10.09D11:00:06 from raze last each .qt.qetl.job.stream.bars.sent;
    .qpipe.job.order_latency_orders.on_batch[`order_latency;echo];
    held:count .qpipe.job.order_latency_orders.pending;
    `.qt.qetl.job.stream.bars.sent set ();
    .qpipe.job.order_latency_orders.on_timer[::];
    out:raze last each .qt.qetl.job.stream.bars.sent;
    {[j;f] (` sv (.qetl.job.stream.namespace j),`now) set f}'[js;was];
    .qetl.job.stream.reset each js;
    .qunit.assertEquals[held;1;"the other job's bars leave this one's window open"];
    .qunit.assertEquals[asc distinct out`metric;`ack_to_first_fill`submit_to_ack;"and its timer publishes its own bar"]};

/ A bars job publishing onto a plant table another job publishes onto must say
/ which rows are its own, and not the rows another job says are its.
.qt.qetl.job.stream.bars.test_a_job_sharing_a_plant_output_without_owns_is_refused:{[t]
    d:`procname`events`by`transform`outputs`width`lateness`period!(
        `bt_share1;`order_events;`venue;`order_latency_events;enlist `order_latency;0D01;0D00:00:05;0D00:00:10);
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_share;];d;
        "*bt_share publishes onto order_latency, which order_latency_events, order_latency_orders also publish - it reads that table back as its own output, so declare owns*";
        "the jobs sharing the table named"];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_share;];d,enlist[`owns]!enlist (enlist `source)!enlist `order_events;
        "*bt_share's owns overlaps order_latency_events's, which also publishes onto order_latency*";
        "rows that could not be told apart"];
    / #3259: only equal owns were refused; a superset, the same in another order, or no column in
    / common each let a row match both jobs.
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_share;];d,enlist[`owns]!enlist `source`venue!(`order_events;`xsim);
        "*bt_share's owns overlaps order_latency_events's*";"a superset of the other's owns"];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_share;];d,enlist[`owns]!enlist (enlist `venue)!enlist `xsim;
        "*bt_share's owns overlaps order_latency_events's*";"no column in common"];
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_share;];d,enlist[`owns]!enlist (enlist `nosuch)!enlist `x;
        "*bt_share's owns names nosuch, which its output does not carry*";"a column the rows lack"];
    / #3401 COREC3-6: a value of another type than its column passed, and every echo of the job's own rows threw 'type
    .qunit.assertThrows[.qetl.job.stream.at_bars[`bt_share;];d,enlist[`owns]!enlist (enlist `venue)!enlist "x";
        "define: bars job bt_share's owns gives venue a value of another type than its output column";"a char for a symbol column"]};

/ #3537 ETL-8: the owns check ran only in a bars/rolling define, so a job of another kind declared later onto the table
/ was accepted, and the bars job then took its rows for its own and dropped its open windows.
.qt.qetl.job.stream.bars.test_a_job_declared_later_onto_a_bars_jobs_unowned_table_is_refused:{[t]
    `.qetl.plant.bt_lone set ([] time:`timestamp$()),'(.qetl.transform.def `exec_bars)`output;
    .qetl.job.stream.at_bars[`bt_lone;@[.qt.qetl.job.stream.bars.decl[];`procname`outputs;:;(`btlone1;enlist `bt_lone)]];
    .qunit.assertThrows[{.qetl.job.stream.define[`bt_late;`procname`subscribe_to`outputs`on_batch!(`btlate1;enlist `bt_fills;enlist `bt_lone;{[t;x] x})]};::;
        "define: bt_late publishes onto bt_lone, which bt_lone also publishes onto and reads back*";"refused, naming both"];
    ![`.qetl.plant;();0b;enlist `bt_lone];
    .qunit.assertFalse[`bt_late in .qetl.job.stream.defined[];"and not registered"]};

/ --- #3337 -------------------------------------------------------------------

/ #3337: one window whose rows made the transform throw held every window of every key, and the buffer, for ever.
.qt.qetl.job.stream.bars.test_a_window_that_throws_is_dropped_and_the_others_published:{[t]
    if[not `bt_picky_bars in .qetl.transform.defined[];
        x:.qetl.transform.def`exec_bars;
        .qetl.transform.define[`bt_picky_bars;@[x;`fn;:;{[f;x] if[any 0>x`price; '"negative price in window"]; f x}[x`fn]]]];
    if[not `bt_picky in .qetl.job.stream.bars.defined[];
        .qetl.job.stream.at_bars[`bt_picky;@[.qt.qetl.job.stream.bars.decl[];`procname`transform;:;(`btpicky1;`bt_picky_bars)]]];
    nm:.qt.qetl.job.stream.bars.job `bt_picky;
    t0:.qt.qetl.job.stream.bars.t0;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[t0+0D00:00:10;`EURUSD;1f;1.1]];
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[t0+0D00:00:20;`GBPUSD;1f;-1.0]];
    `.qt.qetl.job.stream.bars.clock set t0+0D00:01:10;
    .qt.support.captured_log[0b] {[nm;x] .qt.qetl.job.stream.bars.ns[nm;`on_timer] 0}[nm];
    .qunit.assertEquals[exec sym from .qt.qetl.job.stream.bars.published[];enlist `EURUSD;"the good window is published"];
    .qunit.assertEquals[(exec sym from .qt.qetl.job.stream.bars.ns[nm;`dropped] where reason=`transform_failed;count .qt.qetl.job.stream.bars.ns[nm;`pending]);
        (enlist `GBPUSD;0);"the bad one is dropped by that name, and nothing is left pending"]};

/ #3337: after end of day `close, a late row of the ended day opened a new bar for a window that had none - published
/ in the next day's log - while one of a window that had a bar was refused.
.qt.qetl.job.stream.bars.test_end_of_day_close_refuses_a_late_row_of_an_empty_window:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_empty;
    .qt.qetl.job.stream.bars.feed[nm;.qt.qetl.job.stream.bars.fill[2026.10.09D23:58:30;`EURUSD;1f;1.1]];
    `.qt.qetl.job.stream.bars.clock set 2026.10.10D00:00:00.5;
    .qt.qetl.job.stream.bars.ns[nm;`on_endofday][.qt.qetl.job.stream.bars.d1];
    / stamped 00:00:01, inside the 5s lateness of the 23:59 window, which had no row
    .qt.support.captured_log[0b] {[nm;x] .qt.qetl.job.stream.bars.feed[nm;update time:2026.10.10D00:00:01 from .qt.qetl.job.stream.bars.fill[2026.10.09D23:59:58;`EURUSD;7f;1.3]]}[nm];
    .qunit.assertEquals[((.qt.qetl.job.stream.bars.ns[nm;`dropped])`reason;count .qt.qetl.job.stream.bars.ns[nm;`pending]);(enlist `late;0);
        "refused as late, as a row of a window that had a bar is"];
    .qt.qetl.job.stream.bars.ns[nm;`close_ready][2026.10.10D00:00:10];
    .qunit.assertEquals[(.qt.qetl.job.stream.bars.published[])`bar_start;enlist 2026.10.09D23:58;"no day-old bar after end of day"]};

.qt.qpipe.transform.exec_bars.test_int_sizes_sum_without_wrapping:{[t]
    r:.qpipe.transform.exec_bars.bars ([] source_time:2#2026.10.09D10:00:05.000000000; sym:2#`EURUSD; size:2#1500000000i; price:1.1 1.2; bar_start:2#2026.10.09D10:00:00.000000000);
    .qunit.assertEquals[r`volume;enlist 3e9;"two 1.5e9 int fills are 3e9"]};

/ A bars job that resubscribed after the plant rolled (torq_pipeline.q, sub_check_roll) holds windows of the day it missed: they
/ are withheld, not published in the day they close in; and the job moves no day marker until it is restarted.
.qt.qetl.job.stream.bars.test_a_gapped_bars_job_withholds_the_windows_of_the_day_it_missed:{[t]
    system"mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    nm:.qt.qetl.job.stream.bars.job `bt_midnight;
    (` sv (.qetl.job.stream.namespace nm),`pending) set .qetl.job.stream.bars.assign[0D00:01;`time;.qt.qetl.job.stream.bars.fill[2026.10.08D23:58:10;`EURUSD;1f;1.1],.qt.qetl.job.stream.bars.fill[2026.10.09D00:00:10;`EURUSD;1f;1.1]];
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] 2026.10.09D00:00:00};
    hp:.qetl.job.stream.plant_day; hg:.qetl.stream_health.gapped; hj:.qtorq.sub_job;
    `.qetl.job.stream.plant_day set (enlist nm)!enlist 2026.10.08;
    `.qetl.stream_health.gapped set (`symbol$())!();
    `.qtorq.sub_job set nm;
    hooks:`earlier_days`plant_day`has_log!({[t;a;b] ()};{[u] 2026.10.09};{[d] 1b});
    gapped:.qtorq.sub_check_roll hooks;
    kept:exec bar_start from get ` sv (.qetl.job.stream.namespace nm),`pending;
    marked:.qetl.job.stream.mark_day_ran[nm;2026.10.09];
    `.qetl.job.stream.plant_day set hp; `.qetl.stream_health.gapped set hg; `.qtorq.sub_job set hj;
    .qunit.assertEquals[(gapped;kept;marked);(1b;enlist 2026.10.09D00:00;0b);"gapped, the missed day's window withheld, no day marker moved"]};

/ The bars timer's publish reopens the plant handle, and the reopen runs the resubscription and its roll check inside that publish: the
/ rows it already held must not be sent, those of the windows the roll ended.
.qt.qetl.job.stream.bars.test_a_publish_that_reopens_the_handle_and_finds_the_job_gapped_drops_the_rolled_windows:{[t]
    system"mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    nm:.qt.qetl.job.stream.bars.job `bt_midnight;
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] 2026.10.09D00:00:00};
    hp:.qetl.job.stream.plant_day; hg:.qetl.stream_health.gapped; hj:.qtorq.sub_job; hb:.qetl.stream_health.batches;
    `.qetl.job.stream.plant_day set (enlist nm)!enlist 2026.10.08;
    `.qetl.stream_health.gapped set (`symbol$())!();
    `.qtorq.sub_job set nm;
    `.qt.qetl.job.stream.bars.sent set ();
    `.qt.qetl.job.stream.bars.h set 999i;
    had:@[{key x};`.servers;{[e] `symbol$()}];
    keep:$[`gethandlebytype in had; (1b;.servers.gethandlebytype); (0b;::)];
    / what reopening does here: the resubscription finds the plant rolled, then hands back the new handle
    `.servers.gethandlebytype set {[p;s]
        .qtorq.sub_check_roll `earlier_days`plant_day`has_log!({[t;a;b] ()};{[u] 2026.10.09};{[d] 1b});
        {[msg] `.qt.qetl.job.stream.bars.sent set .qt.qetl.job.stream.bars.sent,enlist msg; ::}};
    x:([] time:2#2026.10.09D00:00:30; sym:2#`EURUSD; bar_start:2026.10.08D23:58:00 2026.10.09D00:00:00; open:2#1f; high:2#1f; low:2#1f; close:2#1f; volume:2#1f; vwap:2#1f; trades:2#1);
    n:@[{.qtorq.publish_reconnecting[`.qt.qetl.job.stream.bars.h;`exec_bar;x]};x;{[e] e}];
    $[first keep; `.servers.gethandlebytype set last keep; ![`.servers;();0b;enlist `gethandlebytype]];
    `.qetl.job.stream.plant_day set hp; `.qetl.stream_health.gapped set hg; `.qtorq.sub_job set hj; `.qetl.stream_health.batches set hb;
    .qunit.assertEquals[(n;count first last first .qt.qetl.job.stream.bars.sent);(1;1);"one row sent: the window of the day that ended is dropped"]};

/ --- hunt 1223 ----------------------------------------------------------------

/ The last roll, moved by whole days to the job's clock (an end of day fires at the roll): Auckland (13h before UTC midnight),
/ Los Angeles 17:00 plus 17h (25h after), New York 17:00 (3h before) and UTC, a restart's first end of day, several missed days.
/ The day nearest UTC midnight is wrong for the first two.
.qt.qetl.job.stream.bars.test_a_lost_roll_hook_falls_back_on_the_last_roll_moved_to_the_clock:{[t]
    nm:.qt.qetl.job.stream.bars.job`bt_known_roll;
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] '"the plant handle is closed"};
    f:{[nm;k;clock;dt] .qetl.job.stream.rolling.known_roll[nm]:k; `.qt.qetl.job.stream.bars.clock set clock; .qetl.job.stream.bars.roll_of[nm;dt]};
    got:(f[nm;2026.09.17D11:00;2026.09.18D11:00:05;2026.09.18];f[nm;2026.01.15D01:00;2026.01.16D01:00:05;2026.01.14];f[nm;2026.10.08D21:00;2026.10.09D21:00:06;2026.10.09];f[nm;2026.10.09D00:00;2026.10.13D00:00:03;2026.10.12]);
    late:f[nm;2026.10.09D00:00;2026.10.16D00:00:03;2026.10.12];
    `.qetl.job.stream.replaying set 1b;
    rep:f[nm;2026.10.08D21:00;2026.12.01D00:00:03;2026.10.09];
    `.qetl.job.stream.replaying set 0b;
    .qetl.job.stream.rolling.roll_hooks:(enlist nm) _ .qetl.job.stream.rolling.roll_hooks;
    .qetl.job.stream.rolling.known_roll:(enlist nm) _ .qetl.job.stream.rolling.known_roll;
    .qunit.assertEquals[got;2026.09.18D11:00 2026.01.16D01:00 2026.10.09D21:00 2026.10.13D00:00;"Auckland, Los Angeles, New York, UTC"];
    .qunit.assertEquals[late;2026.10.13D00:00;"an end of day days late: the midnight, a clock days past it is no roll"];
    .qunit.assertEquals[rep;2026.10.09D21:00;"a replay: the roll nearest the day's midnight, not the process clock's"]};

.qt.qetl.job.stream.bars.test_assign_is_not_captured_by_columns_named_width_or_x:{[t]
    r:.qetl.job.stream.bars.assign[0D00:01;`t;([] t:enlist 2026.10.09D10:00:59.000000000; width:enlist 5; x:enlist 7)];
    .qunit.assertEquals[r`bar_start;enlist 2026.10.09D10:00:00.000000000;"the width parameter and the table are not shadowed"]};
