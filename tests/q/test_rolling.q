/ test_rolling.q - .qetl.job.stream.rolling: a job that keeps a statistic over
/ the last N minutes (#1224).
/ .
/ The kind is tested through a statistic of its own - count, sum and mean of
/ a value per key - on a stream of its own, so the shell's rules (the window
/ boundary, lateness, eviction, restart) are measured apart from any instance.
/ The instance's ratios are test_order_quality.q's.


/ The jobs this suite defines are process-global; leave the registry as found (#1375).
.qt.qetl.job.stream.rolling.beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.qt.qetl.job.stream.rolling]}
.qt.qetl.job.stream.rolling.afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.rolling]}

.qt.qetl.job.stream.rolling.t0:2026.10.09D10:00:00

/ The clock the jobs read, which the tests move.
.qt.qetl.job.stream.rolling.clock:.qt.qetl.job.stream.rolling.t0

.qt.qetl.job.stream.rolling.sent:()

/ The events: `time` is when the plant received the row, `t` when it happened.
.qt.qetl.job.stream.rolling.events:([] time:`timestamp$(); t:`timestamp$(); k:`symbol$(); v:`float$())

/ What the transform is offered, and what it returns.
.qt.qetl.job.stream.rolling.offered:update window:`timespan$(), as_of:`timestamp$(), inside:`boolean$() from .qt.qetl.job.stream.rolling.events
.qt.qetl.job.stream.rolling.stats:([] k:`symbol$(); window:`timespan$(); as_of:`timestamp$(); n:`long$(); total:`float$(); mean:`float$())

/ Count, sum and mean of the value over the rows inside the window. A key with
/ none inside publishes its identity: 0, 0 and a null mean.
/ @param x the offered rows
/ @return one row per key per window
.qt.qetl.job.stream.rolling.stat:{[x]
    if[0=count x; :0#.qt.qetl.job.stream.rolling.stats];
    x:update w:`float$inside, c:`long$inside from x;
    0!select n:sum c, total:sum v*w, mean:(sum v*w)%sum c by k, window, as_of from x}

.qt.qetl.job.stream.rolling.define_transform:{[]
    if[`rollingtest_stat in .qetl.transform.defined[]; :()];
    .qetl.transform.define[`rollingtest_stat;`inputs`output`fn`examples!(
        enlist[`ev]!enlist .qt.qetl.job.stream.rolling.offered;
        .qt.qetl.job.stream.rolling.stats;
        .qt.qetl.job.stream.rolling.stat;
        / a at 10:00:30 (1m: in) and 09:59:30 (1m: out), b only out of the 1m window
        enlist `inputs`expected!(
            enlist[`ev]!enlist ([] time:4#2026.10.09D10:01:00; t:2026.10.09D10:00:30 2026.10.09D09:59:30 2026.10.09D10:00:30 2026.10.09D09:59:30;
                k:`a`a`b`b; v:1 3 5 7f; window:4#0D00:01; as_of:4#2026.10.09D10:01:00; inside:1010b);
            ([] k:`a`b; window:2#0D00:01; as_of:2#2026.10.09D10:01:00; n:1 1; total:1 5f; mean:1 5f)))];
    }

.qt.qetl.job.stream.rolling.decl:{[] `procname`events`by`event_time`transform`outputs`windows`lateness`period!(
    `rtd1;`rt_events;`k;`t;`rollingtest_stat;enlist `rt_out;0D00:01 0D00:05;0D00:00:10;0D00:00:01)}

/ A rolling job named nm over the test statistic: state emptied, publish recorded.
.qt.qetl.job.stream.rolling.job:{[nm] .qt.qetl.job.stream.rolling.jobwith[nm;.qt.qetl.job.stream.rolling.decl[]]}

/ job over a declaration of its own (a different lateness or period).
/ @param nm the job name
/ @param dc the declaration
/ @return the name
.qt.qetl.job.stream.rolling.jobwith:{[nm;dc]
    .qt.qetl.job.stream.rolling.define_transform[];
    if[not nm in .qetl.job.stream.rolling.defined[];
        .qetl.job.stream.at_rolling[nm;@[dc;`procname;:;`$string[nm],"1"]]];
    ns:.qetl.job.stream.namespace nm;
    .qetl.job.stream.reset nm;
    (` sv ns,`now) set {[] .qt.qetl.job.stream.rolling.clock};
    `.qt.qetl.job.stream.rolling.clock set .qt.qetl.job.stream.rolling.t0;
    `.qt.qetl.job.stream.rolling.sent set ();
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.rolling.sent,:enlist (t;x); count x}];
    nm}

.qt.qetl.job.stream.rolling.ns:{[nm;k] get ` sv (.qetl.job.stream.namespace nm),k}

/ An event at et for key k, received at rcv.
.qt.qetl.job.stream.rolling.row:{[et;rcv;k;v] ([] time:enlist rcv; t:enlist et; k:enlist k; v:enlist v)}

/ Feed an event that is received the instant it happens.
.qt.qetl.job.stream.rolling.feed:{[nm;et;k;v] `.qt.qetl.job.stream.rolling.clock set et; (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[et;et;k;v]]}

/ Everything published, as one table.
.qt.qetl.job.stream.rolling.published:{[] $[count .qt.qetl.job.stream.rolling.sent; raze last each .qt.qetl.job.stream.rolling.sent; 0#.qt.qetl.job.stream.rolling.stats]}

/ One key's published row for a window.
.qt.qetl.job.stream.rolling.cell:{[x;key_;w] first select from x where k=key_, window=w}

/ --- declaring -----------------------------------------------------------

/ A job file loaded twice re-declares a live job (#2858): the refusal must
/ leave its buffer and its wired publish as they were.
/ The windows are cut on event_time: a float column was accepted and every row
/ was then dropped as late (#2855).
.qt.qetl.job.stream.rolling.test_an_event_time_that_is_not_one_timestamp_column_is_refused:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`event_time;:;`v];
        "*rolling job rt_x's event_time v is not a timestamp column of the transform's input - it is of type f*";"a float column"];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`event_time;:;`t`k];
        "*rolling job rt_x's event_time must be one column name, a symbol*";"a list of columns"];
    .qunit.assertFalse[`rt_x in .qetl.job.stream.defined[];"and nothing is registered"]};

/ #2934: outputs naming a plant table the transform's rows do not fit is refused at declaration.
.qt.qetl.job.stream.rolling.test_outputs_naming_a_plant_table_the_rows_do_not_fit_is_refused:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_mism;];@[.qt.qetl.job.stream.rolling.decl[];`outputs`procname;:;(enlist `quote;`rtmism1)];
        "*rolling job rt_mism publishes onto plant table quote but its output does not fit it: quote has columns*";
        "the table and the columns that differ are named"]};

.qt.qetl.job.stream.rolling.test_a_refused_redeclaration_leaves_the_live_job_as_it_was:{[t]
    .qt.qetl.job.stream.rolling.job `rt_redecl;
    .qt.qetl.job.stream.rolling.feed[`rt_redecl;.qt.qetl.job.stream.rolling.t0+0D00:00:30;`a;2f];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_redecl;];@[.qt.qetl.job.stream.rolling.decl[];`procname;:;`rt_redecl1];
        "*rolling job rt_redecl is already a streaming job*";"the second declaration is refused by name"];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.ns[`rt_redecl;`pending];1;"the buffered row is still there"];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.ns[`rt_redecl;`publish])[`rt_out;([] a:1 2)];2;"and publish still reaches what it was wired to"]};

.qt.qetl.job.stream.rolling.test_a_declaration_missing_a_key_is_refused_by_name:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];`lateness _ .qt.qetl.job.stream.rolling.decl[];
        "*rolling job rt_x is missing lateness*";"the key it lacks"]};

.qt.qetl.job.stream.rolling.test_a_window_that_is_not_positive_is_refused:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`windows;:;0D00:01 0D];
        "*rt_x's windows must be timespans, each positive*";"a window has to have an extent"];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`windows;:;60 300];
        "*rt_x's windows must be timespans, each positive*";"longs are not seconds"]};

.qt.qetl.job.stream.rolling.test_the_retired_publishes_key_is_refused_and_outputs_holds_exactly_one_table:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    old:(`outputs _ .qt.qetl.job.stream.rolling.decl[]),enlist[`publishes]!enlist `rt_out;
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];old;
        "*declares publishes, which is now outputs - rename the key*";"the old spelling is refused with its migration"];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`outputs;:;`rt_a`rt_b];
        "*outputs must be a symbol list of exactly one table*";"a job of this kind writes one table"];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`outputs;:;`rt_a];
        "*outputs must be a symbol list of exactly one table*";"an atom is not a list of one"]};

.qt.qetl.job.stream.rolling.test_an_unknown_key_is_refused:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];.qt.qetl.job.stream.rolling.decl[],enlist[`width]!enlist 0D00:01;
        "*declares width, which a rolling job does not take*";"a bars key"]};

.qt.qetl.job.stream.rolling.test_a_transform_without_the_shell_columns_is_refused:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`transform;:;`exec_bars];
        "*rt_x's transform input carries no window, as_of, inside - the shell adds them*";"a bars transform"]};

.qt.qetl.job.stream.rolling.test_a_grouping_the_shell_owns_is_refused:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`by;:;`window];
        "*rt_x's by names window, which the shell adds*";"window is the shell's"]};

.qt.qetl.job.stream.rolling.test_windows_are_kept_ascending_and_distinct:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_w;
    d:.qetl.job.stream.rolling.def nm;
    .qunit.assertEquals[d`windows;0D00:01 0D00:05;"declared order"];
    .qetl.job.stream.at_rolling[`rt_w2;@[@[.qt.qetl.job.stream.rolling.decl[];`procname;:;`rt_w21];`windows;:;0D00:05 0D00:01 0D00:05]];
    .qunit.assertEquals[(.qetl.job.stream.rolling.def `rt_w2)`windows;0D00:01 0D00:05;"sorted and distinct"]};

.qt.qetl.job.stream.rolling.test_the_kind_registers_replay_and_the_end_of_day_hook:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_h;
    d:.qetl.job.stream.def nm;
    .qunit.assertTrue[d`replay;"it replays"];
    .qunit.assertEquals[d`restore_from;enlist `rt_out;"from its own output"];
    .qunit.assertTrue[`on_endofday in key d;"and the runner can end its day"]};

/ --- the window -----------------------------------------------------------

.qt.qetl.job.stream.rolling.test_a_row_exactly_n_old_is_outside_and_one_at_the_instant_is_inside:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_a;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:05;`a;4f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:01;`a;1f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of;`a;2f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    p:.qt.qetl.job.stream.rolling.published[];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:01])`n`total;(1;2f);"1m: the row at as_of-1m is out, the row at as_of is in"];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:05])`n`total;(2;3f);"5m: the row at as_of-5m is out, the other two are in"]};

.qt.qetl.job.stream.rolling.test_a_row_after_the_instant_is_in_the_next_publication_not_this_one:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_b;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of;`a;1f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of+0D00:00:00.000000001;`a;10f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[.qt.qetl.job.stream.rolling.published[];`a;0D00:01])`total;1f;"a nanosecond after is not yet in"];
    `.qt.qetl.job.stream.rolling.sent set ();
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of+0D00:00:01;
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[.qt.qetl.job.stream.rolling.published[];`a;0D00:01])`total;11f;"and is in the next"]};

.qt.qetl.job.stream.rolling.test_every_window_length_is_published_for_each_key:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_c;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:04:00;`a;1f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:02:00;`a;2f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:30;`a;4f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:30;`b;8f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    p:.qt.qetl.job.stream.rolling.published[];
    .qunit.assertEquals[count p;4;"two keys by two lengths"];
    .qunit.assertEquals[(p`k;p`window);(`a`a`b`b;0D00:01 0D00:05 0D00:01 0D00:05);"sorted by key then window"];
    .qunit.assertEquals[p`n;1 3 1 1;"counts"];
    .qunit.assertEquals[p`total;4 7 8 8f;"sums"];
    .qunit.assertEquals[p`as_of;4#as_of;"each stamped with the instant"];
    .qunit.assertEquals[first first .qt.qetl.job.stream.rolling.sent;`rt_out;"to the declared table"]};

.qt.qetl.job.stream.rolling.test_the_windows_are_cut_on_a_grid_of_the_period:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_d;
    .qt.qetl.job.stream.rolling.feed[nm;.qt.qetl.job.stream.rolling.t0+0D00:09:59;`a;1f];
    `.qt.qetl.job.stream.rolling.clock set .qt.qetl.job.stream.rolling.t0+0D00:10:00.4;
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`evaluate] .qt.qetl.job.stream.rolling.clock;2;"published"];
    .qunit.assertEquals[(first .qt.qetl.job.stream.rolling.published[])`as_of;.qt.qetl.job.stream.rolling.t0+0D00:10:00;"at the period's grid point below the clock"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`evaluate] .qt.qetl.job.stream.rolling.t0+0D00:10:00.9;0;"a second tick in the same period publishes nothing"];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.sent;1;"once"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`evaluate] .qt.qetl.job.stream.rolling.t0+0D00:10:01;2;"the next grid point does"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`last_as_of];.qt.qetl.job.stream.rolling.t0+0D00:10:01;"and is the newest published"]};

/ --- the identity ---------------------------------------------------------

.qt.qetl.job.stream.rolling.test_a_key_quiet_in_a_short_window_publishes_the_identity_for_it:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_e;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:03:00;`a;5f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    p:.qt.qetl.job.stream.rolling.published[];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:01])`n`total;(0;0f);"1m: nothing inside: 0 and 0"];
    .qunit.assertTrue[null (.qt.qetl.job.stream.rolling.cell[p;`a;0D00:01])`mean;"and a null mean, not a mean of zero"];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:05])`n`mean;(1;5f);"5m: the row"]};

.qt.qetl.job.stream.rolling.test_a_key_with_no_row_in_the_longest_window_publishes_nothing:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_f;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:06:00;`gone;5f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:10;`a;1f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    .qunit.assertEquals[distinct .qt.qetl.job.stream.rolling.published[]`k;enlist `a;"a key 6 minutes quiet is not published, so the key set cannot grow"]};

.qt.qetl.job.stream.rolling.test_nothing_buffered_publishes_nothing_but_advances:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_g;
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`evaluate] .qt.qetl.job.stream.rolling.t0+0D00:10:00;0;"no rows"];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.sent;0;"no publish"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`last_as_of];.qt.qetl.job.stream.rolling.t0+0D00:10:00;"but the grid point is spent"]};

/ --- eviction -------------------------------------------------------------

.qt.qetl.job.stream.rolling.test_the_buffer_is_bounded_by_the_longest_window_plus_lateness:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_i;
    / one event a second for two hours, a tick every ten seconds, which
    / publishes the ten 1s grid points since the last (#2457)
    sizes:{[nm;s]
        .qt.qetl.job.stream.rolling.feed[nm;.qt.qetl.job.stream.rolling.t0+(0D00:00:01*s);`a;1f];
        n:0N;
        if[0=s mod 10; .qt.qetl.job.stream.rolling.ns[nm;`evaluate] .qt.qetl.job.stream.rolling.clock; n:count .qt.qetl.job.stream.rolling.ns[nm;`pending]];
        n}[nm] each 1+til 7200;
    biggest:max sizes where not null sizes;
    / 5m + 10s of lateness at one row a second, and a tick's worth
    .qunit.assertTrue[biggest<=320;"never more than the span of rows the longest window and lateness keep"];
    .qunit.assertTrue[biggest>=300;"and not fewer: the window's own rows are kept"];
    .qunit.assertEquals[count distinct (.qt.qetl.job.stream.rolling.published[])`as_of;7191;"every grid point from the first tick on, the nine between ticks too"]};

/ Bounded once the replay has seen the job's own output, which says what is
/ still owed; before that by two spans (#2894, #3372).
.qt.qetl.job.stream.rolling.test_a_replay_is_bounded_too:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_j;
    `.qetl.job.stream.replaying set 1b;
    / the job's output logged as it ran: a publication a minute, the last second's grid point
    r:@[{[nm] {[nm;s]
        at:.qt.qetl.job.stream.rolling.t0+0D00:00:01*s;
        if[0=s mod 60; (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_out;([] k:enlist `a; window:enlist 0D00:01; as_of:enlist at-0D00:00:01; n:enlist 0; total:enlist 0f; mean:enlist 0n)]];
        (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[at;at;`a;1f]]}[nm] each 1+til 7200; 1b};nm;{x}];
    `.qetl.job.stream.replaying set 0b;
    .qunit.assertEquals[r;1b;"the replay ran"];
    .qunit.assertTrue[380>=count .qt.qetl.job.stream.rolling.ns[nm;`pending];"the log's own clock evicts: a day's log is not a day's buffer"]};

.qt.qetl.job.stream.rolling.test_a_replay_with_none_of_its_output_is_bounded_by_two_spans:{[t]
    / #3372: what is owed is unknown until the output is seen (#2894), but no point
    / more than a span behind the clock is caught up, so no row older than two is kept
    nm:.qt.qetl.job.stream.rolling.job`rt_j;
    `.qetl.job.stream.replaying set 1b;
    r:@[{[nm] {[nm;s] (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[.qt.qetl.job.stream.rolling.t0+(0D00:00:01*s);.qt.qetl.job.stream.rolling.t0+(0D00:00:01*s);`a;1f]]}[nm] each 1+til 7200; 1b};nm;{x}];
    `.qetl.job.stream.replaying set 0b;
    held:count .qt.qetl.job.stream.rolling.ns[nm;`pending];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] .qt.qetl.job.stream.rolling.t0+0D02:00:00;
    .qunit.assertEquals[r;1b;"the replay ran"];
    / 5m + 10s of lateness, twice, at one row a second
    .qunit.assertEquals[held;620;"the replay keeps two spans of rows, not the log's two hours"];
    .qunit.assertTrue[310>=count .qt.qetl.job.stream.rolling.ns[nm;`pending];"and the first evaluate bounds the buffer to one"]};

/ #3372 (COREC3-8): eviction was anchored at the first point owed, which after an
/ outage lies hours back, so the replay kept every row and the first tick
/ published the whole gap, each point over the whole buffer. Now the replay keeps
/ two spans, and the tick publishes the points within one span of its own -
/ each as the uninterrupted job would have - and skips the older ones, saying so.
.qt.qetl.job.stream.rolling.test_a_restart_after_an_outage_longer_than_the_span_skips_the_older_points:{[t]
    t0:.qt.qetl.job.stream.rolling.t0;
    / 1m and 5m windows, 10s lateness, a 5s grid: a span of 5m10s
    nm:.qt.qetl.job.stream.rolling.jobwith[`rt_gap;@[.qt.qetl.job.stream.rolling.decl[];`period;:;0D00:00:05]];
    .qetl.job.stream.rolling.roll_hooks[nm]:enlist {[] 2026.10.09D00:00};
    `.qetl.job.stream.replaying set 1b;
    / the log: its last output at 10:00:00, then an hour of input it never saw, a row a second
    r:@[{[nm;t0]
        (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_out;([] k:enlist `a; window:enlist 0D00:01; as_of:enlist t0; n:enlist 1; total:enlist 1f; mean:enlist 1f)];
        {[nm;at] (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[at;at;`a;1f]]}[nm] each t0+0D00:00:01*1+til 3600;
        1b}[nm];t0;{x}];
    `.qetl.job.stream.replaying set 0b;
    held:count .qt.qetl.job.stream.rolling.ns[nm;`pending];
    lines:.qt.support.captured_log[0b] {[nm;t0;unused] .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D01:00:02}[nm;t0];
    .qetl.job.stream.rolling.roll_hooks:(enlist nm) _ .qetl.job.stream.rolling.roll_hooks;
    got:.qt.qetl.job.stream.rolling.published[];
    grid:(t0+0D00:54:50)+0D00:00:05*til 63;
    all_rows:([] time:t0+0D00:00:01*1+til 3600; t:t0+0D00:00:01*1+til 3600; k:3600#`a; v:3600#1f);
    w:lines where (`WARNING=first each lines) and (lines[;2]) like "*older than the window span are skipped*";
    .qunit.assertEquals[r;1b;"the replay ran"];
    .qunit.assertEquals[held;620;"the replay keeps two spans of rows, not the outage's hour"];
    .qunit.assertEquals[asc distinct got`as_of;grid;"the points within a span of 11:00:00 are published, from 10:54:50"];
    .qunit.assertEquals[`k`window`as_of xasc got;`k`window`as_of xasc .qetl.job.stream.rolling.series[nm;all_rows;grid];"each as the uninterrupted job published it"];
    .qunit.assertEquals[count w;1;"the skip is logged as a warning"];
    .qunit.assertEquals[w[0;3]`first_as_of`last_as_of`points;(t0+0D00:00:05;t0+0D00:54:45;657);"naming the points it skips"];
    .qunit.assertTrue[310>=count .qt.qetl.job.stream.rolling.ns[nm;`pending];"and the buffer is back to one span"]};

/ #3372 (COREC3-7): catching up across days read every subscribed table of every
/ missed day in one call. Now each day is read alone, and a rolling job reads its
/ input only on the days a point it still catches up can reach - its output on
/ the others, to learn what it last published.
.qt.qetl.job.stream.rolling.test_a_rolling_job_down_for_days_reads_its_input_only_on_the_days_it_can_reach:{[t]
    dir:"build/test-rolling-catch-up";
    system"rm -rf ",dir;
    setenv[`UQF_STATUS_DIR;dir];
    nm:.qt.qetl.job.stream.rolling.job`rt_days;
    .qetl.job.stream.mark_day_ran[nm;2026.10.06];
    `.qt.qetl.job.stream.rolling.asked set ();
    tr:`earlier_days`plant_day`has_log!(
        {[tbls;a;b] .qt.qetl.job.stream.rolling.asked,:enlist (tbls;a;b); enlist (`rt_out;0#.qt.qetl.job.stream.rolling.stats)};
        {[] 2026.10.09};
        {[dt] 1b});
    n:.qetl.job.stream.catch_up_restore[nm;tr;`rt_events`rt_out;{[t;x]}];
    .qt.qetl.job.stream.rolling.jobwith[`rt_long;@[.qt.qetl.job.stream.rolling.decl[];`windows;:;enlist 0D12:00]];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.asked;
        ((enlist `rt_out;2026.10.06;2026.10.06);(enlist `rt_out;2026.10.07;2026.10.07);(`rt_events`rt_out;2026.10.08;2026.10.08));
        "one day at a time, its input only on the day before the plant's (a span of 5m10s)"];
    .qunit.assertEquals[n;3;"each day's messages replayed"];
    .qunit.assertEquals[.qetl.job.stream.rolling.catch_up_days nm;1;"one day reaches two spans"];
    .qunit.assertEquals[.qetl.job.stream.rolling.catch_up_days `rt_long;2;"and more days when two spans are longer than 23h"]};

.qt.qetl.job.stream.rolling.test_a_batch_after_the_boundary_does_not_evict_what_the_next_grid_point_needs:{[t]
    / no lateness, a 10s grid: a batch lands 0.5s after the boundary, before the timer
    nm:.qt.qetl.job.stream.rolling.jobwith[`rt_m;@[.qt.qetl.job.stream.rolling.decl[];`lateness`period;:;(0D;0D00:00:10)]];
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:10;
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:04:59.8;`a;1f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of+0D00:00:00.5;`b;1f];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.ns[nm;`pending];2;"the row still inside the 5m window of the grid point is kept"];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of+0D00:00:00.6;
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[.qt.qetl.job.stream.rolling.published[];`a;0D00:05])`n`total;(1;1f);"and is published"]};

/ --- lateness -------------------------------------------------------------

.qt.qetl.job.stream.rolling.test_a_late_row_within_the_lateness_amends_the_next_publication:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_k;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:30;`a;1f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    / happened 3s before the publication, received 5s after it: 8s late of 10s allowed
    `.qt.qetl.job.stream.rolling.clock set as_of+0D00:00:05;
    (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[as_of-0D00:00:03;.qt.qetl.job.stream.rolling.clock;`a;10f]];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.ns[nm;`dropped];0;"not dropped"];
    `.qt.qetl.job.stream.rolling.sent set ();
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of+0D00:00:10;
    p:select from .qt.qetl.job.stream.rolling.published[] where k=`a, window=0D00:01;
    / a grid point reads the rows received by it (#3429): the points before the row arrived are cut without it
    arrived:as_of+0D00:00:05;
    .qunit.assertEquals[exec n from p where as_of<arrived;4#1;"not in the points it arrived after"];
    .qunit.assertEquals[first each exec (n;total) from p where as_of=arrived;(2;11f);"in the first publication after it arrived"]};

/ #3429: a grid point after a restart counts only the rows received by it, as the job running at it did. Live, a row
/ arriving after its point within the lateness is in later points only; replayed, the buffer holds it already.
.qt.qetl.job.stream.rolling.test_a_restart_cuts_a_caught_up_point_on_the_rows_received_by_it:{[t]
    nm:.qt.qetl.job.stream.rolling.jobwith[`rt_rcv;@[.qt.qetl.job.stream.rolling.decl[];`windows`period;:;(enlist 0D00:01;0D00:00:05)]];
    t0:.qt.qetl.job.stream.rolling.t0;
    out0:([] time:enlist t0; k:enlist `b; window:enlist 0D00:01; as_of:enlist t0; n:enlist 1; total:enlist 1f; mean:enlist 1f);
    .qt.qetl.job.stream.rolling.restart[nm;((`rt_out;out0);
        (`rt_events;.qt.qetl.job.stream.rolling.row[t0+0D00:00:04;t0+0D00:00:04;`a;1f]);
        / happened before the 10:00:05 point, received after it
        (`rt_events;.qt.qetl.job.stream.rolling.row[t0+0D00:00:04.5;t0+0D00:00:07;`a;10f]))];
    `.qt.qetl.job.stream.rolling.sent set ();
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D00:00:08;
    p:select from .qt.qetl.job.stream.rolling.published[] where k=`a;
    .qunit.assertEquals[first each exec (as_of;n;total) from p;(t0+0D00:00:05;1;1f);"the point an uninterrupted job published at 10:00:05, without the row received at 10:00:07"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D00:00:10;1;"the next point publishes"];
    p:select from .qt.qetl.job.stream.rolling.published[] where k=`a, as_of=t0+0D00:00:10;
    .qunit.assertEquals[first each exec (n;total) from p;(2;11f);"and carries the row"]};

.qt.qetl.job.stream.rolling.test_an_input_carrying_the_receipt_column_is_refused:{[t]
    if[not `rollingtest_rcvclash in .qetl.transform.defined[];
        ex:enlist `inputs`expected!(enlist[`ev]!enlist ([] time:enlist 2026.10.09D10:01:00; t:enlist 2026.10.09D10:00:30; k:enlist `a; v:enlist 1f;
            window:enlist 0D00:01; as_of:enlist 2026.10.09D10:01:00; inside:enlist 1b; qetl_received:enlist 2026.10.09D10:01:00);
            ([] k:enlist `a; window:enlist 0D00:01; as_of:enlist 2026.10.09D10:01:00; n:enlist 1; total:enlist 1f; mean:enlist 1f));
        .qetl.transform.define[`rollingtest_rcvclash;`inputs`output`fn`examples!(enlist[`ev]!enlist update qetl_received:`timestamp$() from .qt.qetl.job.stream.rolling.offered;
            .qt.qetl.job.stream.rolling.stats;.qt.qetl.job.stream.rolling.stat;ex)]];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_rcvx;];@[.qt.qetl.job.stream.rolling.decl[];`transform;:;`rollingtest_rcvclash];
        "*rt_rcvx's transform input carries qetl_received, the column the shell keeps each row's receipt in*";"the shell's own column"]};

.qt.qetl.job.stream.rolling.test_a_row_beyond_the_lateness_is_dropped_and_not_published:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_l;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    `.qt.qetl.job.stream.rolling.clock set as_of;
    / happened 11s before it was received: one second past the 10s allowed
    (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[as_of-0D00:00:11;as_of;`a;10f]];
    (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[as_of-0D00:00:10;as_of;`a;1f]];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.ns[nm;`dropped])`reason`v;(enlist `late;enlist 10f);"the late one is on the ledger, with why"];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.ns[nm;`pending];1;"and the other is buffered: exactly the lateness is not late"];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[.qt.qetl.job.stream.rolling.published[];`a;0D00:01])`total;1f;"only the buffered row is published"]};

.qt.qetl.job.stream.rolling.test_a_row_without_an_event_time_is_dropped:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_m;
    `.qt.qetl.job.stream.rolling.clock set .qt.qetl.job.stream.rolling.t0;
    (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[0Np;.qt.qetl.job.stream.rolling.t0;`a;1f]];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.ns[nm;`dropped])`reason;enlist `no_event_time;"it is in no window"];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.ns[nm;`pending];0;"and not buffered"]};

/ --- publish before advance -----------------------------------------------

.qt.qetl.job.stream.rolling.test_a_publish_that_throws_leaves_the_buffer_and_the_instant_for_the_next_tick:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_n;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:30;`a;1f];
    .qetl.job.stream.wire[nm;{[t;x] '"plant down"}];
    .qunit.assertThrows[.qt.qetl.job.stream.rolling.ns[nm;`evaluate];as_of;"*plant down*";"the error reaches the timer"];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.ns[nm;`pending];1;"still buffered"];
    .qunit.assertTrue[null .qt.qetl.job.stream.rolling.ns[nm;`last_as_of];"the instant is not spent"];
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.rolling.sent,:enlist (t;x); count x}];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;2;"published on the next tick"]};

/ --- end of day -----------------------------------------------------------

.qt.qetl.job.stream.rolling.test_the_windows_roll_on_across_midnight:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_o;
    d1:2026.10.09;
    .qt.qetl.job.stream.rolling.feed[nm;2026.10.09D23:59:30;`a;1f];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`on_endofday] d1;1;"the end of day reports the rows it keeps"];
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.sent;0;"and publishes nothing: there is no day to close"];
    .qt.qetl.job.stream.rolling.feed[nm;2026.10.10D00:00:30;`a;2f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] 2026.10.10D00:01:00;
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[.qt.qetl.job.stream.rolling.published[];`a;0D00:05])`n`total;(2;3f);"the 5m window at 00:01 holds both sides of the roll"];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[.qt.qetl.job.stream.rolling.published[];`a;0D00:01])`n`total;(1;2f);"the 1m window only the new day's"]};

/ --- restart ----------------------------------------------------------------

/ The log the plant would hold for a run: the events and the job's own output.
.qt.qetl.job.stream.rolling.wal:()

/ Run events (time; rows) and ticks live, logging what the plant would.
.qt.qetl.job.stream.rolling.live:{[nm;script]
    `.qt.qetl.job.stream.rolling.wal set ();
    .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.rolling.sent,:enlist (t;x); .qt.qetl.job.stream.rolling.wal,:enlist (t;x); count x}];
    {[nm;e]
        `.qt.qetl.job.stream.rolling.clock set e 0;
        if[`tick=e 1; .qt.qetl.job.stream.rolling.ns[nm;`evaluate] e 0];
        if[not `tick=e 1;
            `.qt.qetl.job.stream.rolling.wal set .qt.qetl.job.stream.rolling.wal,enlist (`rt_events;e 2);
            (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;e 2]];
        }[nm] each script;
    }

/ A restart: empty the job, replay the log with publish muted and the process clock a day on.
.qt.qetl.job.stream.rolling.restart:{[nm;entries]
    .qetl.job.stream.reset nm;
    `.qt.qetl.job.stream.rolling.clock set .qt.qetl.job.stream.rolling.t0+1D;
    `.qetl.job.stream.replaying set 1b;
    h:.qetl.job.stream.handler nm;
    r:.[{[h;lg] {[h;b] h . b}[h] each lg; 1b};(h;entries);{x}];
    `.qetl.job.stream.replaying set 0b;
    if[not 1b~r; 'r]}

/ Events and ticks: arrivals with one late, ticks every ten seconds, a quiet key.
.qt.qetl.job.stream.rolling.script:{[]
    ev:{[et;rcv;k;v] (rcv;`rt_events;.qt.qetl.job.stream.rolling.row[et;rcv;k;v])};
    (ev[.qt.qetl.job.stream.rolling.t0+0D00:00:05;.qt.qetl.job.stream.rolling.t0+0D00:00:05;`a;1f];
     ev[.qt.qetl.job.stream.rolling.t0+0D00:00:20;.qt.qetl.job.stream.rolling.t0+0D00:00:20;`b;2f];
     (.qt.qetl.job.stream.rolling.t0+0D00:00:30;`tick;());
     ev[.qt.qetl.job.stream.rolling.t0+0D00:00:28;.qt.qetl.job.stream.rolling.t0+0D00:00:33;`a;4f];
     ev[.qt.qetl.job.stream.rolling.t0+0D00:00:01;.qt.qetl.job.stream.rolling.t0+0D00:00:34;`a;99f];
     ev[.qt.qetl.job.stream.rolling.t0+0D00:01:10;.qt.qetl.job.stream.rolling.t0+0D00:01:10;`a;8f];
     (.qt.qetl.job.stream.rolling.t0+0D00:01:30;`tick;());
     ev[.qt.qetl.job.stream.rolling.t0+0D00:04:50;.qt.qetl.job.stream.rolling.t0+0D00:04:50;`b;16f];
     (.qt.qetl.job.stream.rolling.t0+0D00:05:00;`tick;());
     (.qt.qetl.job.stream.rolling.t0+0D00:05:30;`tick;());
     (.qt.qetl.job.stream.rolling.t0+0D00:07:00;`tick;()))}

.qt.qetl.job.stream.rolling.test_a_restart_publishes_what_the_running_job_did:{[t]
    sc:.qt.qetl.job.stream.rolling.script[];
    nm:.qt.qetl.job.stream.rolling.job`rt_p;
    .qt.qetl.job.stream.rolling.live[nm;sc];
    running:.qt.qetl.job.stream.rolling.published[];
    / the same run, restarted after each step: replay the log so far, carry on
    bad:{[sc;running;k]
        nm:.qt.qetl.job.stream.rolling.job`rt_p;
        .qt.qetl.job.stream.rolling.live[nm;k#sc];
        before:.qt.qetl.job.stream.rolling.published[];
        lg:.qt.qetl.job.stream.rolling.wal;
        .qt.qetl.job.stream.rolling.restart[nm;lg];
        `.qt.qetl.job.stream.rolling.sent set ();
        `.qt.qetl.job.stream.rolling.wal set lg;
        .qetl.job.stream.wire[nm;{[t;x] .qt.qetl.job.stream.rolling.sent,:enlist (t;x); count x}];
        {[nm;e]
            `.qt.qetl.job.stream.rolling.clock set e 0;
            if[`tick=e 1; .qt.qetl.job.stream.rolling.ns[nm;`evaluate] e 0];
            if[not `tick=e 1; (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;e 2]];
            }[nm] each k _ sc;
        not running~before,.qt.qetl.job.stream.rolling.published[]}[sc;running] each 1+til count sc;
    .qunit.assertTrue[0<count running;"the script publishes"];
    .qunit.assertTrue[0=sum bad;"a restart at any step publishes the same series (restart points that differ)"]};

/ #2894: TorQ's tabperiod keeps a log per table, replayed whole in name order,
/ so the events can replay before the job's own output. With no output yet,
/ last_as_of was null and each events batch evicted down to its own latest
/ stamp: the output then said 00:06 was the last grid point, and the restart
/ published the outage's points over a buffer that no longer held their windows.
.qt.qetl.job.stream.rolling.test_a_restart_replaying_its_events_before_its_output_publishes_the_outage:{[t]
    t0:.qt.qetl.job.stream.rolling.t0;
    dc:@[.qt.qetl.job.stream.rolling.decl[];`period;:;0D00:00:10];
    ev:{[at] (at;`rt_events;.qt.qetl.job.stream.rolling.row[at;at;`a;1f])} each t0+0D00:00:05*1+til 120;
    tk:{[at] (at;`tick;())} each t0+0D00:00:10*1+til 60;
    sc:(ev,tk) iasc (2*`long$(ev,tk)[;0])+`tick=(ev,tk)[;1];
    nm:.qt.qetl.job.stream.rolling.jobwith[`rt_tab;dc];
    .qt.qetl.job.stream.rolling.live[nm;sc];
    want:select from .qt.qetl.job.stream.rolling.published[] where as_of>t0+0D00:06;
    / down from 00:06 to 00:10 - shorter than the span, so every point is caught up (#3372) - while the plant logged its events
    nm:.qt.qetl.job.stream.rolling.jobwith[`rt_tab;dc];
    .qt.qetl.job.stream.rolling.live[nm;sc where sc[;0]<=t0+0D00:06];
    lg:.qt.qetl.job.stream.rolling.wal,{(`rt_events;x 2)} each ev where ev[;0]>t0+0D00:06;
    .qt.qetl.job.stream.rolling.restart[nm;(lg where `rt_events=lg[;0]),lg where `rt_out=lg[;0]];
    `.qt.qetl.job.stream.rolling.sent set ();
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D00:10;
    got:.qt.qetl.job.stream.rolling.published[];
    .qunit.assertEquals[count distinct got`as_of;count distinct want`as_of;"every grid point of the outage is published"];
    .qunit.assertEquals[`k`window`as_of xasc got;`k`window`as_of xasc want;"with what the uninterrupted job published at each"]};

.qt.qetl.job.stream.rolling.test_a_restart_after_midnight_withholds_the_windows_it_cannot_cover:{[t]
    / the new day's log holds 00:02:30 onward; the job restarts at 00:03 and ticks
    / the roll is local midnight, so pin the zone to UTC: the test must not depend on the host's
    old:.qetl.job.stream.rolling.zone_offset;
    .qetl.job.stream.rolling.zone_offset:{0D00:00};
    nm:.qt.qetl.job.stream.rolling.job`rt_q;
    lg:enlist (`rt_events;.qt.qetl.job.stream.rolling.row[2026.10.10D00:02:30;2026.10.10D00:02:30;`a;1f]);
    r:.[{[nm;lg] .qt.qetl.job.stream.rolling.restart[nm;lg]; .qt.qetl.job.stream.rolling.ns[nm;`covered_from]};(nm;lg);{x}];
    .qetl.job.stream.rolling.zone_offset:old;
    .qunit.assertEquals[r;2026.10.10D00:00:00;"covered from the roll, which the log begins at"];
    `.qt.qetl.job.stream.rolling.clock set 2026.10.10D00:03:00;
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] .qt.qetl.job.stream.rolling.clock;
    p:.qt.qetl.job.stream.rolling.published[];
    .qunit.assertEquals[distinct p`window;enlist 0D00:01;"the 5m window reaches before the roll: withheld, not published over part of its span"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`withheld];enlist 0D00:05;"and said so"];
    `.qt.qetl.job.stream.rolling.clock set 2026.10.10D00:05:00;
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] .qt.qetl.job.stream.rolling.clock;
    .qunit.assertTrue[0D00:05 in (.qt.qetl.job.stream.rolling.published[])`window;"covered from 00:05"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`withheld];`timespan$();"and no longer withheld"]};

/ A rolling job that resubscribed after the plant rolled (torq_pipeline.q, sub_check_roll) has a hole in its buffer: the windows reaching
/ back across it are withheld until the buffer covers them, not published understated - a restart would not publish them again.
.qt.qetl.job.stream.rolling.test_a_gapped_rolling_job_withholds_the_windows_reaching_across_the_missed_rows:{[t]
    system"mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    nm:.qt.qetl.job.stream.rolling.job`rt_gapped;
    t0:.qt.qetl.job.stream.rolling.t0;
    .qt.qetl.job.stream.rolling.feed[nm;t0+0D00:00:30;`a;2f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D00:01;
    before:.qt.qetl.job.stream.rolling.ns[nm;`covered_from];
    / cut off from the plant until its new log began at 10:03
    .qt.qetl.job.stream.rolling.with_roll[nm;{[] 2026.10.09D10:03:00}];
    hp:.qetl.job.stream.plant_day; hg:.qetl.stream_health.gapped; hj:.qtorq.sub_job;
    `.qetl.job.stream.plant_day set (enlist nm)!enlist 2026.10.08;
    `.qetl.stream_health.gapped set (`symbol$())!();
    `.qtorq.sub_job set nm;
    `.qt.qetl.job.stream.rolling.clock set t0+0D00:03:30;
    gapped:.qtorq.sub_check_roll `earlier_days`plant_day`has_log!({[t;a;b] ()};{[u] 2026.10.09};{[d] 1b});
    `.qt.qetl.job.stream.rolling.sent set ();
    `.qt.qetl.job.stream.rolling.clock set t0+0D00:04;
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D00:04;
    p:.qt.qetl.job.stream.rolling.published[];
    .qunit.assertEquals[(gapped;before<t0+0D00:03;.qt.qetl.job.stream.rolling.ns[nm;`covered_from]);(1b;1b;t0+0D00:03);"gapped, and covered only from the plant's current log"];
    .qunit.assertEquals[(distinct p`window;.qt.qetl.job.stream.rolling.ns[nm;`withheld]);(enlist 0D00:01;enlist 0D00:05);"the 5m window reaches across the hole: withheld"];
    / a second missed roll, the job still not restarted: the hole is wider, covered_from moves again
    .qt.qetl.job.stream.rolling.with_roll[nm;{[] 2026.10.10D10:03:00}];
    `.qt.qetl.job.stream.rolling.clock set t0+1D00:03:30;
    again:.qtorq.sub_check_roll `earlier_days`plant_day`has_log!({[t;a;b] ()};{[u] 2026.10.10};{[d] 1b});
    `.qetl.job.stream.plant_day set hp; `.qetl.stream_health.gapped set hg; `.qtorq.sub_job set hj; `.qtorq.sub_gap_day set (`symbol$())!`date$();
    .qunit.assertEquals[(again;.qt.qetl.job.stream.rolling.ns[nm;`covered_from]);(1b;t0+1D00:03);"covered_from moves to the second roll's log"]};

/ A job stood as `start` leaves it: the transport's plant_roll recorded for it.
.qt.qetl.job.stream.rolling.with_roll:{[nm;hook] `.qetl.job.stream.rolling.roll_hooks set .qetl.job.stream.rolling.roll_hooks,enlist[nm]!enlist enlist hook;}

/ Forget a job's recorded hook.
.qt.qetl.job.stream.rolling.drop_roll:{[nm] `.qetl.job.stream.rolling.roll_hooks set (enlist nm) _ .qetl.job.stream.rolling.roll_hooks;}

/ The job run twice over a plant day whose log begins at `roll`: uninterrupted
/ (it saw `earlier` too) and restarted (it replays only `rows`, the log's own),
/ each asked for its 5m window at `at`. `hook` is the plant_roll the restarted
/ job's transport reports, or null for a transport without one.
.qt.qetl.job.stream.rolling.after_roll:{[tag;hook;earlier;rows;at]
    nm:.qt.qetl.job.stream.rolling.job`$"u",tag;
    {[nm;r] .qt.qetl.job.stream.rolling.feed[nm;r 0;`a;r 1]}[nm] each earlier,rows;
    `.qt.qetl.job.stream.rolling.sent set ();
    `.qt.qetl.job.stream.rolling.clock set at;
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] at;
    whole:select from .qt.qetl.job.stream.rolling.published[] where window=0D00:05;
    nm2:.qt.qetl.job.stream.rolling.job`$"r",tag;
    .qt.qetl.job.stream.rolling.with_roll[nm2;hook];
    .qt.qetl.job.stream.rolling.restart[nm2;{(`rt_events;.qt.qetl.job.stream.rolling.row[x 0;x 0;`a;x 1])} each rows];
    `.qt.qetl.job.stream.rolling.sent set ();
    `.qt.qetl.job.stream.rolling.clock set at;
    .qt.qetl.job.stream.rolling.ns[nm2;`evaluate] at;
    out:`whole`restarted`withheld`covered_from!(whole;select from .qt.qetl.job.stream.rolling.published[] where window=0D00:05;.qt.qetl.job.stream.rolling.ns[nm2;`withheld];.qt.qetl.job.stream.rolling.ns[nm2;`covered_from]);
    .qt.qetl.job.stream.rolling.drop_roll nm2;
    out}

.qt.qetl.job.stream.rolling.test_a_restart_after_the_gmt_roll_never_publishes_fewer_rows:{[t]
    / TorQ's segmented STP rolls at GMT whatever zone the host is in (#2191): the
    / 10-10 log holds only the 00:02 row, the 23:59 row is in 10-09's. The suite
    / runs this under TZ=America/New_York and with the host stood at UTC+1; the
    / transport's plant_roll, not the host, says when the log began
    old:.qetl.job.stream.rolling.zone_offset;
    .qetl.job.stream.rolling.zone_offset:{0D01:00};
    r:.[.qt.qetl.job.stream.rolling.after_roll;("gmt";{[] 2026.10.10D00:00:00};enlist (2026.10.09D23:59:00;1f);enlist (2026.10.10D00:02:00;10f);2026.10.10D00:03:00);{x}];
    .qetl.job.stream.rolling.zone_offset:old;
    .qunit.assertEquals[(first r`whole)`n;2;"the uninterrupted job counts both rows"];
    .qunit.assertEquals[r`covered_from;2026.10.10D00:00:00;"covered from the plant's roll, not the host's midnight"];
    .qunit.assertEquals[count r`restarted;0;"the restarted job holds one of the two rows: the window is withheld"];
    .qunit.assertEquals[r`withheld;enlist 0D00:05;"and said so"]};

.qt.qetl.job.stream.rolling.test_a_restart_on_a_standalone_plant_covers_from_its_local_roll:{[t]
    / run_stream's plant rolls at the host's LOCAL midnight (#1250): at UTC+1 the
    / 10-10 log begins at 10-09 23:00 UTC. Its transport says so through plant_roll
    old:.qetl.job.stream.rolling.zone_offset;
    .qetl.job.stream.rolling.zone_offset:{0D01:00};
    r:.[.qt.qetl.job.stream.rolling.after_roll;("loc";{[] .qetl.job.stream.rolling.day_start 2026.10.10D12:00:00};enlist (2026.10.09D22:59:00;1f);enlist (2026.10.09D23:02:00;10f);2026.10.09D23:03:00);{x}];
    .qetl.job.stream.rolling.zone_offset:old;
    .qunit.assertEquals[r`covered_from;2026.10.09D23:00:00;"covered from the local roll in UTC"];
    .qunit.assertEquals[(first r`whole)`n;2;"the uninterrupted job counts both rows"];
    .qunit.assertEquals[count r`restarted;0;"the restarted window is withheld, not published over one row"]};

.qt.qetl.job.stream.rolling.test_a_transport_that_cannot_say_covers_from_the_first_message:{[t]
    / no plant_roll (or a plant that does not answer): the first message is never
    / before the log began, so the claim only under-states
    r:.qt.qetl.job.stream.rolling.after_roll["nul";{[] 0Np};enlist (2026.10.09D23:59:00;1f);enlist (2026.10.10D00:02:00;10f);2026.10.10D00:03:00];
    .qunit.assertEquals[r`covered_from;2026.10.10D00:02:00;"covered from the first message"];
    .qunit.assertEquals[count r`restarted;0;"the 5m window is withheld"];
    r2:.qt.qetl.job.stream.rolling.after_roll["err";{[] '"no plant"};();enlist (2026.10.10D00:02:00;10f);2026.10.10D00:03:00];
    .qunit.assertEquals[r2`covered_from;2026.10.10D00:02:00;"a hook that throws costs the claim, not the job"]};

.qt.qetl.job.stream.rolling.test_a_roll_after_the_first_message_is_not_believed:{[t]
    r:.qt.qetl.job.stream.rolling.after_roll["lat";{[] 2026.10.10D06:00:00};();enlist (2026.10.10D00:02:00;10f);2026.10.10D00:03:00];
    .qunit.assertEquals[r`covered_from;2026.10.10D00:02:00;"a log cannot begin after its own first message"]};

.qt.qetl.job.stream.rolling.test_a_window_the_replayed_log_fully_covers_is_published:{[t]
    / a restart whose log holds the whole window publishes what the uninterrupted job does
    r:.qt.qetl.job.stream.rolling.after_roll["cov";{[] 2026.10.10D00:00:00};();((2026.10.10D00:00:30;1f);(2026.10.10D00:04:00;10f));2026.10.10D00:08:00];
    .qunit.assertEquals[r`restarted;r`whole;"identical to the uninterrupted job"];
    .qunit.assertEquals[r`withheld;`timespan$();"nothing withheld"]};

.qt.qetl.job.stream.rolling.test_a_replayed_publication_is_not_published_again:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_r;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    earlier:([] time:enlist as_of; k:enlist `a; window:enlist 0D00:01; as_of:enlist as_of; n:enlist 1; total:enlist 1f; mean:enlist 1f);
    .qt.qetl.job.stream.rolling.restart[nm;enlist (`rt_out;earlier)];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`last_as_of];as_of;"the log's own output marks the instant spent"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of+0D00:00:00.5;0;"so its grid point is not published again"]};

/ --- the twin -------------------------------------------------------------

.qt.qetl.job.stream.rolling.test_the_backfill_twin_computes_the_series_the_live_job_publishes:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_s;
    sc:.qt.qetl.job.stream.rolling.script[];
    .qt.qetl.job.stream.rolling.live[nm;sc];
    rows:raze {x 2} each sc where not `tick=sc[;1];
    / A twin reads history, which holds every row, the one dropped as too late
    / included; the live job had only what had arrived by each grid point and
    / accepted (#3429). Given the same input - the rows received by the point and
    / within the lateness - the two are the same series. Each tick publishes
    / every 1s grid point since the one before (#2457).
    accepted:rows where (rows[`time]-rows`t)<=0D00:00:10;
    ticks:.qt.qetl.job.stream.rolling.t0+0D00:00:30 0D00:01:30 0D00:05:00 0D00:05:30 0D00:07:00;
    owed:(enlist enlist first ticks),{[a;b] a+(0D00:00:01*(1+til "j"$(b-a) div 0D00:00:01))}'[-1_ticks;1_ticks];
    twin:raze {[nm;accepted;pt] .qetl.job.stream.rolling.series[nm;select from accepted where time<=pt;enlist pt]}[nm;accepted] each raze owed;
    .qunit.assertTrue[0<count twin;"the twin produces a series"];
    .qunit.assertEquals[twin;.qt.qetl.job.stream.rolling.published[];"the same input, one statistic, two lifecycles"];
    / and the full history differs from the live series exactly where a row came late:
    / the 10:00:30 publication could not hold the row that arrived at 10:00:33; rows stamped at their event time are all offered
    final:.qetl.job.stream.rolling.series[nm;update time:t from accepted;enlist .qt.qetl.job.stream.rolling.t0+0D00:00:30];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[final;`a;0D00:01])`n;2;"history is complete: the late-arriving row is in"];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[.qt.qetl.job.stream.rolling.published[];`a;0D00:01])`n;1;"live, at the time, it was not - the next publication carries it"]};

/ --- the look-back (#3125) -----------------------------------------------

/ Per key and window: how many rows were offered before the window and the value
/ of the newest of them by event time - the state in force when the window
/ opened. Rows of the window itself are not read.
/ @param x the offered rows
/ @return one row per key per window
.qt.qetl.job.stream.rolling.opening:{[x]
    if[0=count x; :0#.qt.qetl.job.stream.rolling.openings];
    x:`t xasc x;
    0!select nb:"j"$sum not inside, open_v:last v where not inside by k, window, as_of from x}

.qt.qetl.job.stream.rolling.openings:([] k:`symbol$(); window:`timespan$(); as_of:`timestamp$(); nb:`long$(); open_v:`float$())

/ A job over `opening`: a key with no row before a window publishes nb 0 and a null opening.
.qt.qetl.job.stream.rolling.define_opening:{[]
    if[`rollingtest_open in .qetl.transform.defined[]; :()];
    .qetl.transform.define[`rollingtest_open;`inputs`output`fn`examples!(
        enlist[`ev]!enlist .qt.qetl.job.stream.rolling.offered;
        .qt.qetl.job.stream.rolling.openings;
        .qt.qetl.job.stream.rolling.opening;
        / a held 7 until 10:00:30 and 9 at 10:00:30 (inside the 1m window)
        enlist `inputs`expected!(
            enlist[`ev]!enlist ([] time:2#2026.10.09D10:01:00; t:2026.10.09D09:50:00 2026.10.09D10:00:30; k:`a`a; v:7 9f;
                window:2#0D00:01; as_of:2#2026.10.09D10:01:00; inside:01b);
            ([] k:enlist `a; window:enlist 0D00:01; as_of:enlist 2026.10.09D10:01:00; nb:enlist 1; open_v:enlist 7f)))];
    }

/ A look-back job: windows 1m and 5m as the other jobs, the look-back as given.
/ @param nm the job name
/ @param lb the look-back
/ @return the name
.qt.qetl.job.stream.rolling.lookjob:{[nm;lb]
    .qt.qetl.job.stream.rolling.define_opening[];
    dc:.qt.qetl.job.stream.rolling.decl[];
    .qt.qetl.job.stream.rolling.jobwith[nm;@[dc;`transform`lookback;:;(`rollingtest_open;lb)]]}

/ The events every look-back test feeds, ending at as_of: a held 7 from 8m before, 9 from 2m before;
/ b only 7m before, so out of the longest window.
.qt.qetl.job.stream.rolling.feed_open:{[nm;as_of]
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:08;`a;7f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:07;`b;5f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:02;`a;9f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:30;`a;11f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    .qt.qetl.job.stream.rolling.published[]}

.qt.qetl.job.stream.rolling.test_rows_before_the_longest_window_are_offered_when_the_lookback_is_set:{[t]
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    p:.qt.qetl.job.stream.rolling.feed_open[.qt.qetl.job.stream.rolling.lookjob[`rt_l1;0D00:10];as_of];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:05])`nb`open_v;(1;7f);"5m: the update 8m before opened it, offered from before the window"];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:01])`nb`open_v;(2;9f);"1m: the newest of the rows before it is the state it opened on"];
    .qunit.assertEquals[exec distinct k from p;enlist `a;"a key with no row in the longest window is still not published, though its older row is in the look-back"]};

.qt.qetl.job.stream.rolling.test_a_job_with_no_grouping_columns_publishes_with_a_lookback:{[t]
    .qt.qetl.job.stream.rolling.define_opening[];
    dc:@[.qt.qetl.job.stream.rolling.decl[];`transform`lookback`by;:;(`rollingtest_open;0D00:10;`symbol$())];
    p:.qt.qetl.job.stream.rolling.feed_open[.qt.qetl.job.stream.rolling.jobwith[`rt_l_nobyx;dc];.qt.qetl.job.stream.rolling.t0+0D00:10:00];
    .qunit.assertEquals[0<count p;1b;"one series: an empty by is not a rank error, and the older rows are offered"]};

.qt.qetl.job.stream.rolling.test_without_a_lookback_nothing_older_than_the_longest_window_is_offered:{[t]
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    p:.qt.qetl.job.stream.rolling.feed_open[.qt.qetl.job.stream.rolling.lookjob[`rt_l0;0D];as_of];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:05])`nb;0;"5m: nothing older than 5m is offered"];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:01])`nb`open_v;(1;9f);"1m: only the rows of the longest window, as before"];
    .qunit.assertEquals[(.qetl.job.stream.rolling.def[`rt_l0])`lookback;0D;"the default is 0D"];
    .qunit.assertEquals[(.qetl.job.stream.rolling.def[.qt.qetl.job.stream.rolling.job`rt_a])`lookback;0D;"a job that never declared one has 0D"]};

.qt.qetl.job.stream.rolling.test_eviction_keeps_the_rows_the_lookback_offers:{[t]
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:12:00;
    kept:{[nm;lb;as_of]
        nm:.qt.qetl.job.stream.rolling.lookjob[nm;lb];
        .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:11;`a;7f];
        .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:30;`a;9f];
        .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
        count .qt.qetl.job.stream.rolling.ns[nm;`pending]}[;;as_of];
    .qunit.assertEquals[kept[`rt_e1;0D00:10];2;"5m + 10m of look-back + 10s of lateness reaches back 11m: the old row stays"];
    .qunit.assertEquals[kept[`rt_e0;0D];1;"with none, it goes"];
    .qunit.assertEquals[.qetl.job.stream.rolling.history_span`rt_e1;0D00:15;"the twin reads this far back: the longest window plus the look-back"]};

.qt.qetl.job.stream.rolling.test_a_window_with_one_update_before_it_still_sees_that_row:{[t]
    nm:.qt.qetl.job.stream.rolling.lookjob[`rt_one;0D00:10];
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:07;`a;7f];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:30;`a;1f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    p:.qt.qetl.job.stream.rolling.published[];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:01])`nb`open_v;(1;7f);"the one update before the window is its opening state"]};

.qt.qetl.job.stream.rolling.test_a_late_row_is_placed_by_event_time_among_the_before_rows:{[t]
    nm:.qt.qetl.job.stream.rolling.lookjob[`rt_la;0D00:10];
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:08:00;
    .qt.qetl.job.stream.rolling.feed[nm;.qt.qetl.job.stream.rolling.t0;`a;7f];
    / happened at 10:01:58, received 5s later, within the 10s lateness
    `.qt.qetl.job.stream.rolling.clock set .qt.qetl.job.stream.rolling.t0+0D00:02:03;
    (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_events;.qt.qetl.job.stream.rolling.row[.qt.qetl.job.stream.rolling.t0+0D00:01:58;.qt.qetl.job.stream.rolling.t0+0D00:02:03;`a;8f]];
    .qt.qetl.job.stream.rolling.feed[nm;as_of-0D00:00:10;`a;1f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    p:.qt.qetl.job.stream.rolling.published[];
    .qunit.assertEquals[(.qt.qetl.job.stream.rolling.cell[p;`a;0D00:05])`nb`open_v;(2;8f);"both are before the 5m window; the opening state is the newer by event time, not by arrival"]};

.qt.qetl.job.stream.rolling.test_a_window_whose_lookback_the_buffer_does_not_cover_is_withheld:{[t]
    nm:.qt.qetl.job.stream.rolling.lookjob[`rt_cv;0D00:10];
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    rows:([] time:2#as_of; t:(as_of-0D00:08;as_of-0D00:00:30); k:`a`a; v:7 1f);
    covers:{[nm;rows;as_of;cf] count distinct (.qetl.job.stream.rolling.compute[nm;rows;as_of;cf])`window}[nm;rows;as_of];
    .qunit.assertEquals[covers as_of-0D00:15;2;"covered back past the longest window and its look-back: both lengths"];
    .qunit.assertEquals[covers as_of-0D00:14;1;"5m reaches 15m back with the look-back, so only the 1m length is covered by 14m"];
    .qunit.assertEquals[covers as_of-0D00:11;1;"1m needs 11m, 5m needs 15m"];
    .qunit.assertEquals[covers as_of-0D00:10;0;"nothing is covered by 10m of buffer"]};

.qt.qetl.job.stream.rolling.test_a_lookback_that_is_not_a_timespan_of_zero_or_more_is_refused:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`lookback;:;neg 0D00:01];
        "*rt_x's lookback must be a timespan of zero or more*";"a negative look-back would hide rows of the window"];
    .qunit.assertThrows[.qetl.job.stream.at_rolling[`rt_x;];@[.qt.qetl.job.stream.rolling.decl[];`lookback;:;60];
        "*rt_x's lookback must be a timespan of zero or more*";"seconds are not a timespan"]};

.qt.qetl.job.stream.rolling.test_the_backfill_twin_offers_the_same_before_rows_as_the_live_job:{[t]
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    nm:`rt_tw;
    live:.qt.qetl.job.stream.rolling.feed_open[.qt.qetl.job.stream.rolling.lookjob[nm;0D00:10];as_of];
    rows:([] time:4#as_of; t:as_of-0D00:08 0D00:07 0D00:02 0D00:00:30; k:`a`b`a`a; v:7 5 9 11f);
    twin:.qetl.job.stream.rolling.series[nm;update time:t from rows;enlist as_of];
    .qunit.assertEquals[twin;live;"one cut, so the live job and its twin offer the same before-rows"]};

.qt.qetl.job.stream.rolling.test_the_twin_cuts_a_grid_point_on_the_receipt_and_drops_the_late:{[t]
    nm:.qt.qetl.job.stream.rolling.job`rt_s;
    p:.qt.qetl.job.stream.rolling.t0+0D00:00:30;
    / r2 is received 30ms after its stamp, after the point: in later points only; r3 is received 25s after its stamp: late, dropped
    rows:([] time:(p-0D00:00:10;p+0D00:00:00.020;p-0D00:00:05); t:(p-0D00:00:10;p-0D00:00:00.010;p-0D00:00:30); k:3#`a; v:1 2 3f);
    at:{[nm;rows;a] (.qt.qetl.job.stream.rolling.cell[.qetl.job.stream.rolling.series[nm;rows;enlist a];`a;0D00:01])`n}[nm;rows];
    .qunit.assertEquals[at p;1;"the point holds only the row received by it, and not the late one"];
    .qunit.assertEquals[at p+0D00:00:01;2;"the next point holds the one received after, never the dropped"]};

/ --- the quality gate (#1232) -----------------------------------------------

/ A quality gate that names the whole batch as offending when flagged, and
/ passes when not (#1232: the kind forwards check/on_fail to define).
.qt.qetl.job.stream.rolling.gate:{[flag;x] n:$[flag;1;0]; ([] check:n#`always; status:n#`bad; detail:n#enlist "flagged")}

.qt.qetl.job.stream.rolling.test_a_rolling_job_can_declare_a_check_that_withholds_a_publication:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    .qetl.job.stream.at_rolling[`rt_chk;@[.qt.qetl.job.stream.rolling.decl[];`procname;:;`rtchk1],`check`on_fail!(.qt.qetl.job.stream.rolling.gate[1b];`hold)];
    nm:.qt.qetl.job.stream.rolling.job`rt_chk;
    as_of:.qt.qetl.job.stream.rolling.t0+0D00:10:00;
    .qt.qetl.job.stream.rolling.feed[nm;as_of;`a;1f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] as_of;
    .qunit.assertEquals[count .qt.qetl.job.stream.rolling.sent;0;"the failing check withheld the publication"];
    .qunit.assertEquals[(.qetl.stream_health.of nm)`failed;1;"and counted it"];
    .qetl.job.stream.at_rolling[`rt_chk_ok;@[.qt.qetl.job.stream.rolling.decl[];`procname;:;`rtchkok1],`check`on_fail!(.qt.qetl.job.stream.rolling.gate[0b];`hold)];
    ok:.qt.qetl.job.stream.rolling.job`rt_chk_ok;
    .qt.qetl.job.stream.rolling.feed[ok;as_of;`a;1f];
    .qt.qetl.job.stream.rolling.ns[ok;`evaluate] as_of;
    .qunit.assertTrue[0<count .qt.qetl.job.stream.rolling.sent;"a passing check lets it through"]};

/ --- #3261 -------------------------------------------------------------------

/ A gate the test switches.
.qt.qetl.job.stream.rolling.flagged:0b
.qt.qetl.job.stream.rolling.switched:{[x] .qt.qetl.job.stream.rolling.gate[.qt.qetl.job.stream.rolling.flagged;x]}

/ #3261: a point a check held (on_fail `hold) was recorded published all the same, so it was never sent.
.qt.qetl.job.stream.rolling.test_a_point_a_check_holds_is_published_once_it_passes:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    if[not `rt_hold in .qetl.job.stream.rolling.defined[];
        .qetl.job.stream.at_rolling[`rt_hold;@[.qt.qetl.job.stream.rolling.decl[];`procname;:;`rthold1],`check`on_fail!(.qt.qetl.job.stream.rolling.switched;`hold)]];
    nm:.qt.qetl.job.stream.rolling.job`rt_hold;
    t0:.qt.qetl.job.stream.rolling.t0;
    `.qt.qetl.job.stream.rolling.flagged set 0b;
    .qt.qetl.job.stream.rolling.feed[nm;t0;`a;1f];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0;
    `.qt.qetl.job.stream.rolling.flagged set 1b;
    .qt.support.captured_log[0b] {[nm;t0;x] .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D00:00:02}[nm;t0];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`last_as_of];t0;"the held point is still owed"];
    `.qt.qetl.job.stream.rolling.flagged set 0b;
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D00:00:03;
    .qunit.assertEquals[asc distinct (.qt.qetl.job.stream.rolling.published[])`as_of;t0+0D00:00:01*til 4;"every point is published once the check passes"]};

/ #3261: a last point off the grid (a redeploy with a new period, whose replayed output says where the old one
/ stopped) was stepped on from by whole periods, so every publication after it stayed off the grid.
.qt.qetl.job.stream.rolling.test_the_catch_up_resumes_on_the_grid:{[t]
    nm:.qt.qetl.job.stream.rolling.jobwith[`rt_grid;@[.qt.qetl.job.stream.rolling.decl[];`period;:;0D00:01]];
    t0:.qt.qetl.job.stream.rolling.t0;
    .qt.qetl.job.stream.rolling.feed[nm;t0+0D00:00:40;`a;1f];
    (.qt.qetl.job.stream.rolling.ns[nm;`on_batch])[`rt_out;([] k:enlist `a; window:enlist 0D00:01; as_of:enlist t0+0D00:00:30; n:enlist 1; total:enlist 1f; mean:enlist 1f)];
    .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0+0D00:03:10;
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`last_as_of];t0+0D00:03;"the last point is on the 1m grid"];
    p:(.qt.qetl.job.stream.rolling.published[])`as_of;
    .qunit.assertTrue[$[count p; all 0=(`long$p) mod `long$0D00:01; 0b];"and so is every point published"]};

/ #3261: the plant's day starts at local midnight, at the offset in force then: on the day the clocks spring forward
/ the offset read at noon is an hour more, and the start came out an hour early, over-claiming coverage.
.qt.qetl.job.stream.rolling.test_the_day_start_uses_the_offset_at_midnight:{[t]
    old:.qetl.job.stream.rolling.zone_offset;
    / London: GMT until 01:00 UTC on 2026.03.29, BST after; GMT again from 01:00 UTC on 2026.10.25
    .qetl.job.stream.rolling.zone_offset:{[ts] $[ts within 2026.03.29D01:00 2026.10.25D00:59:59; 0D01; 0D]};
    r:.qetl.job.stream.rolling.day_start each 2026.03.29D12:00 2026.10.25D12:00 2026.06.01D12:00;
    .qetl.job.stream.rolling.zone_offset:old;
    .qunit.assertEquals[r;2026.03.29D00:00 2026.10.24D23:00 2026.05.31D23:00;"each day's local midnight, in UTC"]};

/ #3506: a plant east of UTC+12 began its log for a date at that date's local midnight, the evening before in UTC.
/ The date's UTC noon is already the next local date there, so the roll came out a day late and a bars job's end of
/ day refused the whole next day as late.
.qt.qetl.job.stream.rolling.test_the_log_of_a_date_begins_at_its_local_midnight_in_every_zone:{[t]
    old:.qetl.job.stream.rolling.zone_offset;
    r:{[o] .qetl.job.stream.rolling.zone_offset:{[o;ts] o}[o]; .qetl.job.stream.rolling.local_day_start 2026.12.11} each (0D13;0D12;0D01;0D;-0D05;-0D12);
    .qetl.job.stream.rolling.zone_offset:old;
    .qunit.assertEquals[r;2026.12.10D11:00 2026.12.10D12:00 2026.12.10D23:00 2026.12.11D00:00 2026.12.11D05:00 2026.12.11D12:00;
        "local midnight of the date, in UTC, for zones from UTC+13 to UTC-12"];
    .qunit.assertEquals[.qetl.job.stream.rolling.local_day_start 0Nd;0Np;"no date, no roll"]};

/ --- #3337 -------------------------------------------------------------------

/ The test statistic, throwing on any row of key `bad.
.qt.qetl.job.stream.rolling.picky:{[x] if[`bad in x`k; '"bad key in window"]; .qt.qetl.job.stream.rolling.stat x}

/ #3337: one key whose rows made the transform throw held every key's series, and the buffer, for ever.
.qt.qetl.job.stream.rolling.test_a_key_that_throws_does_not_hold_the_others:{[t]
    .qt.qetl.job.stream.rolling.define_transform[];
    if[not `rollingtest_picky in .qetl.transform.defined[];
        .qetl.transform.define[`rollingtest_picky;@[.qetl.transform.def`rollingtest_stat;`fn;:;.qt.qetl.job.stream.rolling.picky]]];
    nm:.qt.qetl.job.stream.rolling.jobwith[`rt_picky;@[.qt.qetl.job.stream.rolling.decl[];`transform;:;`rollingtest_picky]];
    t0:.qt.qetl.job.stream.rolling.t0;
    .qt.qetl.job.stream.rolling.feed[nm;t0;`a;1f];
    .qt.qetl.job.stream.rolling.feed[nm;t0;`bad;2f];
    .qt.support.captured_log[0b] {[nm;t0;x] .qt.qetl.job.stream.rolling.ns[nm;`evaluate] t0}[nm;t0];
    .qunit.assertEquals[distinct (.qt.qetl.job.stream.rolling.published[])`k;enlist `a;"the good key is published, the bad one left out"];
    .qunit.assertEquals[.qt.qetl.job.stream.rolling.ns[nm;`last_as_of];t0;"and the point is done"]};

/ The refill a roll's hole advises reaches covered_from + lookback + the longest window, on the twin's grid: the windows withheld
/ are those whose as_of is before it, and a twin aligned to 1h refuses a bound off the hour.
.qt.qetl.job.stream.rolling.test_the_advised_refill_ends_where_the_longest_window_is_covered_again_on_the_twins_grid:{[t]
    c:.qetl.job.stream.rolling.refill_command;
    .qunit.assertEquals[c[`order_quality;`hdb_order_quality_backfill;2026.01.04D22:00;2026.01.04D09:00;2026.01.05D00:00];
        "refill it with: uqs job backfill hdb_order_quality_backfill --from 2026-01-04T22:00:00 --to 2026-01-05T01:00:00";
        "the roll's own instant: the hour after it"];
    .qunit.assertEquals[c[`order_quality;`hdb_order_quality_backfill;0Np;2026.01.04D09:30:15;2026.01.05D00:10:23.500000000];
        "refill it with: uqs job backfill hdb_order_quality_backfill --from 2026-01-04T09:00:00 --to 2026-01-05T02:00:00";
        "a clock time, off the hour: both bounds are put on the 1h grid, and the start falls back to where the buffer began"]};
