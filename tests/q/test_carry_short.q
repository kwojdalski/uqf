/ test_carry_short.q - a job that carries positions and knows its carried state is short (stream_carry_recovery.q).
/ .
/ It used to log an ERROR and run on as healthy, and the next end of day published the short book as the snapshot and moved
/ the marker: the loss was permanent, and `uqs status` had never said a word. It is gapped instead.
/ .
/ The plant's logs and the restart are test_endofday.q's (.qt.qetl.job.stream.endofday): 1mm carried from marker .z.D-3,
/ then a 100k fill on each of .z.D-2, .z.D-1 and today. The whole book is 1.3mm.

.qt.qetl.job.stream.carry_short.saved:()
.qt.qetl.job.stream.carry_short.beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.qt.qetl.job.stream.carry_short]}
.qt.qetl.job.stream.carry_short.afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.carry_short]}
.qt.qetl.job.stream.carry_short.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status-short"];
    system "rm -rf build/test-status-short; mkdir -p build/test-status-short";
    `.qt.qetl.job.stream.carry_short.saved set (.qetl.job.stream.running;.qetl.uptime.sessions[];.qetl.uptime.mine;.qetl.uptime.own);
    `etl_stream_uptime set 0#.qetl.uptime.sessions[]; `.qetl.uptime.mine set 0#0Ng; `.qetl.uptime.own set 0#.qetl.uptime.own;}
.qt.qetl.job.stream.carry_short.tearDown_put_back:{[]
    s:.qt.qetl.job.stream.carry_short.saved;
    `.qetl.job.stream.running set s 0; `etl_stream_uptime set s 1; `.qetl.uptime.mine set s 2; `.qetl.uptime.own set s 3;
    .qetl.tick.reset[];
    .qetl.job.stream.reset each `fx_positions`posbook;
    setenv[`UQF_STATUS_DIR;"build/test-status"];}

/ The transport of a restart, with what run_stream.q adds to it: what is wrong with a day's log.
.qt.qetl.job.stream.carry_short.transport:{[]
    .qt.qetl.job.stream.endofday.gap_transport[],`publisher`log_fault!(
        {[] {[t;x] .qt.qetl.job.stream.endofday.sent,:enlist (t;x); .qetl.tick.publish[t;x]}};
        {[dt] .qetl.job.stream.log_fault .qetl.tick.day_log dt})}

/ Restart fx_positions on the plant's logs as they are now, on the transport `tr`.
/ @return `book`failing`why`errors: the book, whether its health file says failing, the reason there, the errors logged
.qt.qetl.job.stream.carry_short.restart_on:{[tr]
    .qetl.job.stream.reset `fx_positions;
    `.qt.qetl.job.stream.endofday.sent set ();
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {[tr;unused] .qetl.job.stream.start[`fx_positions;tr]}[tr]];
    h:.j.k first read0 hsym `$.qetl.stream_health.write[`fx_positions;0b];
    `book`failing`why`errors!(exec sum base_qty from .qpipe.job.fx_positions.positions;h`failing;h`last_error;e)}
.qt.qetl.job.stream.carry_short.restart:{[] .qt.qetl.job.stream.carry_short.restart_on .qt.qetl.job.stream.carry_short.transport[]}

/ End the plant's day under the running job: what it published as a snapshot, and its marker after.
.qt.qetl.job.stream.carry_short.end_day:{[]
    `.qt.qetl.job.stream.endofday.sent set ();
    .qetl.tick.roll .z.D+1;
    .qetl.job.stream.end_of_day .z.D;
    (count .qt.qetl.job.stream.endofday.sent_on `fx_position_open;.qetl.job.stream.last_end_seen `fx_positions)}

.qt.qetl.job.stream.carry_short.log_of:{[dt] 1_string .qetl.tick.day_log dt}

/ One missed day's log damaged by `damage`, then put back: gapped and naming the day, no snapshot and no marker at its end of
/ day, and whole and healthy at the restart after.
.qt.qetl.job.stream.carry_short.damaged:{[damage]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    f:.qt.qetl.job.stream.carry_short.log_of .z.D-1;
    system "cp ",f," ",f,".kept";
    damage f;
    short:.qt.qetl.job.stream.carry_short.restart[];
    ended:.qt.qetl.job.stream.carry_short.end_day[];
    system "rm -rf ",f,"; mv ",f,".kept ",f;
    `short`ended`whole!(short;ended;.qt.qetl.job.stream.carry_short.restart[])}

.qt.qetl.job.stream.carry_short.assert_damaged:{[r;what]
    .qunit.assertTrue[r[`short]`failing;"the job reads as failing"];
    .qunit.assertTrue[all (r[`short]`why) like/: ("its carried state is incomplete: *";"*",string[.z.D-1],": *";"*",what,"*";"*accept_carry`fx_positions*");"naming the day, what is missing and the way out"];
    .qunit.assertEquals[r`ended;(0;.z.D-3);"its end of day publishes no snapshot of the short book, and leaves the marker"];
    .qunit.assertEquals[r[`whole]`book`failing;(1.3e6;0b);"with the log back, a restart rebuilds the whole book and is healthy"];
    .qunit.assertEquals[count r[`whole]`errors;0;"and says nothing is lost"]}

.qt.qetl.job.stream.carry_short.test_a_missed_day_whose_log_is_gone_gaps_the_job:{[t]
    .qt.qetl.job.stream.carry_short.assert_damaged[.qt.qetl.job.stream.carry_short.damaged {[f] system "rm ",f};"no log"]};

/ The plant's reader replays the whole messages before the tear, and only warned.
.qt.qetl.job.stream.carry_short.test_a_missed_day_whose_log_is_torn_gaps_the_job:{[t]
    / its one fill cut in half, as a crash or a full disk leaves it
    .qt.qetl.job.stream.carry_short.assert_damaged[.qt.qetl.job.stream.carry_short.damaged {[f] (hsym `$f) 1: -20_read1 hsym `$f};"cut off after 0 whole message"]};

.qt.qetl.job.stream.carry_short.test_a_missed_day_whose_log_cannot_be_read_gaps_the_job:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    tr:.qt.qetl.job.stream.carry_short.transport[];
    tr[`earlier_days]:{[tbls;a;b] if[b=.z.D-1; '"io error"]; .qetl.tick.earlier_days[tbls;a;b]};
    r:.qt.qetl.job.stream.carry_short.restart_on tr;
    .qunit.assertTrue[r`failing;"failing"];
    .qunit.assertTrue[all (r`why) like/: ("*",string[.z.D-2],": not replayed, as another day's*";"*",string[.z.D-1],": its log could not be read (io error)*");"each missed day with its reason"]};

.qt.qetl.job.stream.carry_short.test_an_unreadable_marker_gaps_the_job:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    {[f] (hsym `$f) 1: 0x78} each (p;p,".bak");
    r:.qt.qetl.job.stream.carry_short.restart[];
    .qunit.assertTrue[r`failing;"failing"];
    .qunit.assertTrue[(r`why) like "*the marker of the last end of day it saw cannot be read (*";"naming the marker"];
    .qt.qetl.job.stream.endofday.sent:();
    .qetl.job.stream.end_of_day .z.D;
    .qunit.assertEquals[count .qt.qetl.job.stream.endofday.sent_on `fx_position_open;0;"and the book it cannot vouch for is not published as a snapshot"]};

/ A snapshot in today's log holds the whole state, whatever an earlier day lacks.
.qt.qetl.job.stream.carry_short.test_a_snapshot_in_todays_log_makes_a_lost_day_no_matter:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    system "rm ",.qt.qetl.job.stream.carry_short.log_of .z.D-1;
    s:update carried_to:2100.01.01D00:00 from .qt.qetl.job.stream.endofday.sent_on `fx_position_open;
    .qetl.tick.publish[`fx_position_open;s];
    r:.qt.qetl.job.stream.carry_short.restart[];
    .qunit.assertEquals[r`book`failing;(1e6;0b);"the snapshot's book, and healthy"]};

/ --- what is not short ------------------------------------------------------

/ A day the plant did not run on has no log either, and nothing is missing for it. The uptime records tell the two apart: `up` are
/ the days a job of the stack was up on.
.qt.qetl.job.stream.carry_short.without_yesterday:{[up]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    system "rm ",.qt.qetl.job.stream.carry_short.log_of .z.D-1;
    n:count up;
    `etl_stream_uptime set ([] session:neg[n]?0Ng; job:n#`posbook; process:n#`posbook1; host:n#.z.h; pid:n#0i; started_at:up+0D08; last_seen:up+0D17);
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_set[.qetl.uptime.path[];.qetl.uptime.sessions[]];
    .qt.qetl.job.stream.carry_short.restart[]}

.qt.qetl.job.stream.carry_short.test_a_day_the_plant_did_not_run_on_is_not_missing:{[t]
    idle:.qt.qetl.job.stream.carry_short.without_yesterday .z.D-3 2;
    .qunit.assertEquals[idle`book`failing;(1.2e6;0b);"every fill there was, and healthy"];
    .qunit.assertEquals[count idle`errors;0;"and no error"];
    ran:.qt.qetl.job.stream.carry_short.without_yesterday .z.D-3 2 1;
    .qunit.assertTrue[ran`failing;"another job was up that day: the plant ran, and its log is gone"];
    late:.qt.qetl.job.stream.carry_short.without_yesterday .z.D-0 1;
    .qunit.assertTrue[late`failing;"records that do not reach back before the day say nothing about it"]};

.qt.qetl.job.stream.carry_short.test_a_first_start_and_a_flat_book_are_not_short:{[t]
    .qt.qetl.job.stream.endofday.missed_logs_to[.z.D-3;0b;.z.D];
    flat:.qt.qetl.job.stream.carry_short.restart[];
    .qunit.assertEquals[flat`book`failing;(3e5;0b);"flat at the marker: the three days' fills are the whole book"];
    system "rm -f ",.qetl.job.stream.carry_marker_path[`fx_positions],"*";
    fresh:.qt.qetl.job.stream.carry_short.restart[];
    .qunit.assertEquals[fresh`book`failing;(1e5;0b);"a job added today starts with today's fills"];
    system "rm -f ",.qetl.job.stream.carry_marker_path[`fx_positions],"*";
    tr:.qt.qetl.job.stream.carry_short.transport[]; tr[`plant_day]:{[] 0Nd};
    .qunit.assertTrue[not .qt.qetl.job.stream.carry_short.restart_on[tr]`failing;"nor is a first start short when the plant cannot say its day"];
    / a service with no status directory keeps no marker at all: it still carries its book over its own end of day
    seen:.qetl.job.stream.last_end_seen;
    `.qetl.job.stream.last_end_seen set {[job] '"status_dir: set UQF_STATUS_DIR (or TORQDATA) - neither is set"};
    kept:@[.qt.qetl.job.stream.carry_short.restart;::;{x}];
    `.qetl.job.stream.last_end_seen set seen;
    .qunit.assertEquals[kept`book`failing;(1e5;0b);"and says so in its log, not by withholding the snapshot"]};

/ --- the way out when the log will not come back ------------------------------

.qt.qetl.job.stream.carry_short.test_an_operator_accepts_the_state_and_it_is_carried_on:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    system "rm ",.qt.qetl.job.stream.carry_short.log_of .z.D-1;
    short:.qt.qetl.job.stream.carry_short.restart[];
    why:.qetl.job.stream.accept_carry `fx_positions;
    h:.j.k first read0 hsym `$.qetl.stream_health.write[`fx_positions;0b];
    .qunit.assertEquals[why;short`why;"what was accepted is answered"];
    .qunit.assertEquals[h`failing;0b;"the job is healthy again"];
    again:.qt.qetl.job.stream.carry_short.restart[];
    .qunit.assertEquals[again`book`failing;(1.2e6;0b);"a restart restores the accepted book, and does not look for the day again"];
    .qunit.assertThrows[.qetl.job.stream.accept_carry;`fx_positions;"accept_carry: fx_positions is not gapped*";"nothing left to accept"];
    .qunit.assertEquals[last .qt.qetl.job.stream.carry_short.end_day[];.z.D;"and its end of day moves the marker as ever"]};

.qt.qetl.job.stream.carry_short.test_a_state_that_cannot_be_published_stays_gapped:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    system "rm ",.qt.qetl.job.stream.carry_short.log_of .z.D-1;
    tr:.qt.qetl.job.stream.carry_short.transport[]; tr[`publisher]:{[] {[t;x] '"plant refused: ",string t}};
    .qt.qetl.job.stream.carry_short.restart_on tr;
    .qunit.assertThrows[.qetl.job.stream.accept_carry;`fx_positions;"accept_carry: the state of fx_positions could not be published*";"refused"];
    .qunit.assertTrue[`fx_positions in key .qetl.stream_health.gapped;"and still gapped"];
    .qunit.assertThrows[.qetl.job.stream.accept_carry;`no_such_job;"accept_carry: no_such_job is not running*";"a job of another process"];
    `.qetl.job.stream.serial.busy set enlist `fx_positions;
    r:@[.qetl.job.stream.accept_carry;`fx_positions;{x}];
    `.qetl.job.stream.serial.busy set `symbol$();
    .qunit.assertTrue[r like "*in the middle of a batch*";"nor half way through a batch"]};

/ A recording that overran its cap restored a book it says is short (#1015).
.qt.qetl.job.stream.carry_short.test_a_snapshot_after_a_full_recording_gaps_the_job:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-1;
    .qetl.tick.publish[`fx_position_open;.qt.qetl.job.stream.endofday.sent_on `fx_position_open];
    cap:.qetl.job.stream.carry_cap;
    `.qetl.job.stream.carry_cap set {[job] 0};
    r:@[.qt.qetl.job.stream.carry_short.restart;::;{x}];
    `.qetl.job.stream.carry_cap set cap;
    .qunit.assertTrue[r`failing;"failing"];
    .qunit.assertTrue[(r`why) like "*after its recording hit the cap of 0 rows*";"with the reason"]};

/ An accepted state may be empty, which end of day publishes nothing for: today's log still opened with the snapshot that
/ would not restore, and the next restart was gapped by it again. For each job that carries.
.qt.qetl.job.stream.carry_short.accept_empty:{[job]
    .qetl.job.stream.reset job;
    c:.qetl.job.stream.def[job]`carry;
    / today's log: a snapshot short of a column the state has now
    bad:(enlist first cols 0!get ` sv (.qetl.job.stream.def[job]`ns),c`state) _ .qetl.job.stream.blank_row 0#.qetl.plant.published c`table;
    `.qt.qetl.job.stream.carry_short.log set enlist (c`table;bad);
    tr:`connect`publisher`subscribe`timer`earlier_days`plant_day`has_log!({[] };
        {[] {[t;x] `.qt.qetl.job.stream.carry_short.log set .qt.qetl.job.stream.carry_short.log,enlist (t;update time:.z.p from x); count x}};
        {[tbls;h;replay] {[h;m] h . m}[h] each .qt.qetl.job.stream.carry_short.log;};
        {[n;p;f] };{[tbls;a;b] ()};{[] .z.D};{[dt] 1b});
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_set[.qetl.job.stream.carry_marker_path job;([] last_end_of_day:enlist .z.D-1)];
    go:{[job;tr] .qetl.job.stream.reset job; .qetl.job.stream.start[job;tr]; job in key .qetl.stream_health.gapped}[job];
    short:go tr;
    .qetl.job.stream.accept_carry job;
    r:(short;go tr;count get ` sv (.qetl.job.stream.def[job]`ns),c`state);
    .qetl.job.stream.reset job;
    r}

.qt.qetl.job.stream.carry_short.test_an_empty_state_accepted_survives_a_restart:{[t]
    r:.qt.qetl.job.stream.carry_short.accept_empty each `fx_positions`posbook`order_lifecycle;
    .qunit.assertEquals[r;3#enlist (1b;0b;0);"gapped, then accepted for good, and the state is empty: the blank row is not in it"]};

/ --- the plant rolls while the job starts --------------------------------------
/ start asked for the plant's day once, replayed the days before it and then subscribed, which replays the log of the day
/ the plant is on by then: the day that ended in between was replayed by neither, and the job was healthy.

/ Restart fx_positions down since .z.D-3, on the plant of .z.D-1 which rolls to today at `rolls_at.
.qt.qetl.job.stream.carry_short.rolling:{[rolls_at]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    `.qt.qetl.job.stream.carry_short.on set .z.D-1;
    roll:{[f;at;rolls_at;a] if[at=rolls_at; `.qt.qetl.job.stream.carry_short.on set .z.D]; f . a};
    tr:.qt.qetl.job.stream.carry_short.transport[];
    tr[`plant_day]:{[] .qt.qetl.job.stream.carry_short.on};
    tr[`earlier_days]:{[roll;f;tbls;a;b] roll[f;`catch_up;(tbls;a;b)]}[roll[;;rolls_at;];tr`earlier_days];
    tr[`subscribe]:{[roll;tbls;h;replay] roll[{[tbls;h] .qetl.tick.replay[.qetl.tick.day_log .qt.qetl.job.stream.carry_short.on;{[tbls;h;t;r] if[t in tbls; h[t;r]]}[tbls;h]]; ::};`subscribe;(tbls;h)]}[roll[;;rolls_at;]];
    .qt.qetl.job.stream.carry_short.restart_on tr}

.qt.qetl.job.stream.carry_short.test_a_roll_during_the_catch_up_replays_the_day_that_ended_too:{[t]
    r:.qt.qetl.job.stream.carry_short.rolling`catch_up;
    .qunit.assertEquals[r`book`failing;(1.3e6;0b);"the whole book, and healthy"]};

.qt.qetl.job.stream.carry_short.test_a_roll_before_the_subscription_gaps_the_job_until_it_restarts:{[t]
    r:.qt.qetl.job.stream.carry_short.rolling`subscribe;
    .qunit.assertTrue[r`failing;"the day that ended is in neither the days replayed nor the log subscribed on"];
    .qunit.assertTrue[(r`why) like "the plant's day ",string[.z.D-1]," ended while it was starting*";"and is named"];
    .qunit.assertEquals[.qt.qetl.job.stream.carry_short.restart[]`book`failing;(1.3e6;0b);"a restart replays it"]};

/ The same hole in a job that restores from its output (bars, rolling, a decoder with `memory`): `seen` are the days replayed.
.qt.qetl.job.stream.carry_short.restoring:{[rolls_at]
    nm:`short_restores;
    if[not nm in key .qetl.job.stream.jobs;
        .qetl.job.stream.define[nm;`procname`subscribe_to`outputs`on_batch`replay`restore_from!(`shortrestores1;enlist `executions;`symbol$();
            {[t;x] `.qt.qetl.job.stream.carry_short.seen set .qt.qetl.job.stream.carry_short.seen,x`day};1b;enlist `short_out)]];
    `.qt.qetl.job.stream.carry_short.seen set `date$();
    `.qt.qetl.job.stream.carry_short.on set .z.D-1;
    msg:{[d] (`executions;([] day:enlist d))};
    tr:`connect`publisher`subscribe`timer`earlier_days`plant_day`has_log!({[] };{[] {[t;x]}};
        {[at;msg;tbls;h;replay] if[at=`subscribe; `.qt.qetl.job.stream.carry_short.on set .z.D]; h . msg .qt.qetl.job.stream.carry_short.on; .qt.qetl.job.stream.carry_short.on}[rolls_at;msg];
        {[n;p;f] };
        {[at;msg;tbls;a;b] if[at=`catch_up; `.qt.qetl.job.stream.carry_short.on set .z.D]; msg each a+til 1+b-a}[rolls_at;msg];
        {[] .qt.qetl.job.stream.carry_short.on};{[dt] 1b});
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    .qetl.job.stream.reset nm;
    .qetl.job.stream.mark_day_ran[nm;.z.D-3];
    .qetl.job.stream.start[nm;tr];
    r:(.qt.qetl.job.stream.carry_short.seen;nm in key .qetl.stream_health.gapped;.qetl.job.stream.last_day_ran nm);
    .qetl.job.stream.reset nm;
    r}

.qt.qetl.job.stream.carry_short.test_a_roll_during_the_start_of_a_restoring_job_loses_no_day_unsaid:{[t]
    .qunit.assertEquals[.qt.qetl.job.stream.carry_short.restoring`catch_up;(.z.D-3 2 1 0;0b;.z.D);"rolled during the catch-up: every day once, and today marked"];
    r:.qt.qetl.job.stream.carry_short.restoring`subscribe;
    .qunit.assertEquals[r;(.z.D-3 2 0;1b;.z.D-3);"rolled after it: gapped, with the marker left for a restart to replay the day"]};

/ --- an uptime record is no proof by itself ------------------------------------

/ The service, its plant in the same process, slept through .z.D-1: its own session runs over that day's end, and yet its marker did not
/ move at it - no day ended. Another job's session over it is proof.
.qt.qetl.job.stream.carry_short.test_a_day_the_host_slept_through_is_not_missing:{[t]
    f:{[job]
        .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
        system "rm ",.qt.qetl.job.stream.carry_short.log_of .z.D-1;
        `etl_stream_uptime set ([] session:enlist first 1?0Ng; job:enlist job; process:enlist `p; host:enlist .z.h; pid:enlist 0i; started_at:enlist .z.p-6D; last_seen:enlist .z.p-0D00:01);
        .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
        .qetl.job.bounded.state.durable_set[.qetl.uptime.path[];.qetl.uptime.sessions[]];
        .qt.qetl.job.stream.carry_short.restart[]`failing};
    .qunit.assertEquals[f each `fx_positions`posbook;01b;"its own session over the end of the day, then another job's"]};
