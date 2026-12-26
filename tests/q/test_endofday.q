/ test_endofday.q - end of day for streaming jobs (#943): the on_endofday
/ callback, the plant's roll, and position books that carry across days.
/ .
/ The property the books are held to: a process restarted on the new day,
/ replaying its log, holds the same book as one left running through the
/ day change. Before #943 the running one kept yesterday's positions and
/ the restarted one had only today's.


/ The jobs this suite defines are process-global; leave the registry as found (#1375).
/ Its own status directory: the runs here write status and outcome files, and
/ without this the suite borrowed the one an earlier suite had set - so run
/ alone (a selected subset, #1690) it wrote to "/status" and failed.
.qt.qetl.job.stream.endofday.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qetl.job.stream.endofday.beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.qt.qetl.job.stream.endofday]}
.qt.qetl.job.stream.endofday.afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.qt.qetl.job.stream.endofday]}

.qt.qetl.job.stream.endofday.d0:2026.10.08
.qt.qetl.job.stream.endofday.t1:2026.10.09D09:00:00

/ Each fill made is a fill of its own, with an id of its own: the books
/ net a repeated (venue; fill_id) once (#2878).
.qt.qetl.job.stream.endofday.fills_made:0
.qt.qetl.job.stream.endofday.fill:{[s;side;size;px;bk;prod]
    id:`$"f",string .qt.qetl.job.stream.endofday.fills_made+:1;
    ([] time:enlist .qt.qetl.job.stream.endofday.t1; source_time:enlist .qt.qetl.job.stream.endofday.t1; sym:enlist s; venue:enlist `v; side:enlist side;
        size:enlist size; price:enlist px; fee:enlist 0f; fee_ccy:enlist `USD; fill_id:enlist id;
        book:enlist bk; product:enlist prod)}

.qt.qetl.job.stream.endofday.sent:()
.qt.qetl.job.stream.endofday.record:{[job] .qetl.job.stream.wire[job;{[t;x] .qt.qetl.job.stream.endofday.sent,:enlist (t;x); count x}]; `.qt.qetl.job.stream.endofday.sent set ();}
.qt.qetl.job.stream.endofday.sent_on:{[t] raze last each .qt.qetl.job.stream.endofday.sent where t=first each .qt.qetl.job.stream.endofday.sent}

/ Replay `batches` - (table;rows) pairs, in log order - into a job's
/ on_batch as a restart does: .qetl.job.stream.replaying set.
.qt.qetl.job.stream.endofday.replay:{[job;batches]
    / through the shell's handler, as start subscribes it - the carry is
    / the shell's (#963), not the job's on_batch
    h:.qetl.job.stream.handler job;
    `.qetl.job.stream.replaying set 1b;
    r:@[{[h;b] h ./: b; 1b}[h];batches;{x}];
    `.qetl.job.stream.replaying set 0b;
    .qetl.job.stream.replayed job;
    if[not 1b~r; 'r];
    }

/ --- the callback ---------------------------------------------------------

.qt.qetl.job.stream.endofday.saved_running:`symbol$()
.qt.qetl.job.stream.endofday.setUp_eod:{[] `.qt.qetl.job.stream.endofday.saved_running set .qetl.job.stream.running;}
.qt.qetl.job.stream.endofday.tearDown_eod:{[]
    `.qetl.job.stream.running set .qt.qetl.job.stream.endofday.saved_running;
    `.qetl.job.stream.replaying set 0b;
    .qetl.job.stream.reset each `fx_positions`posbook;
    }

/ A subscriber: the TorQ plant sends end of day only to those (#2898).
.qt.qetl.job.stream.endofday.subscriber:{[nm;eod] `procname`subscribe_to`outputs`on_batch`on_endofday!(
    `$string[nm],"1";enlist `executions;`symbol$();{[t;x] };eod)}

.qt.qetl.job.stream.endofday.test_on_endofday_must_be_a_function:{[t]
    .qunit.assertThrows[.qetl.job.stream.define[`eod_a;];@[.qt.qetl.job.stream.endofday.subscriber[`eod_a;{[d] }];`on_endofday;:;1];
        "*on_endofday must be a function of the date that ended*";"refused at declaration"]};

.qt.qetl.job.stream.endofday.test_end_of_day_calls_each_running_job_and_survives_one_that_throws:{[t]
    `.qt.qetl.job.stream.endofday.seen set ();
    if[not `eod_b in key .qetl.job.stream.jobs; .qetl.job.stream.define[`eod_b;.qt.qetl.job.stream.endofday.subscriber[`eod_b;{[d] '"boom"}]]];
    if[not `eod_c in key .qetl.job.stream.jobs; .qetl.job.stream.define[`eod_c;.qt.qetl.job.stream.endofday.subscriber[`eod_c;{[d] .qt.qetl.job.stream.endofday.seen,:d}]]];
    `.qetl.job.stream.running set `eod_b`eod_c;
    ok:.qetl.job.stream.end_of_day .qt.qetl.job.stream.endofday.d0;
    .qunit.assertEquals[ok;enlist `eod_c;"the one that threw is not reported as done"];
    .qunit.assertEquals[.qt.qetl.job.stream.endofday.seen;enlist .qt.qetl.job.stream.endofday.d0;"and the other still ran, with the date that ended"]};

/ A job mid-unit only defers its on_endofday: the day is not ended for it yet, so it is not reported done (its marker would otherwise move first).
.qt.qetl.job.stream.endofday.test_an_end_of_day_deferred_by_a_busy_job_is_not_reported_done:{[t]
    `.qt.qetl.job.stream.endofday.seen set ();
    if[not `eod_c in key .qetl.job.stream.jobs; .qetl.job.stream.define[`eod_c;.qt.qetl.job.stream.endofday.subscriber[`eod_c;{[d] .qt.qetl.job.stream.endofday.seen,:d}]]];
    `.qetl.job.stream.running set enlist `eod_c;
    `.qetl.job.stream.serial.busy set enlist `eod_c;
    ok:.qetl.job.stream.end_of_day .qt.qetl.job.stream.endofday.d0;
    held:count .qt.qetl.job.stream.endofday.seen;
    `.qetl.job.stream.serial.busy set `symbol$();
    .qetl.job.stream.serial.drain `eod_c;
    .qunit.assertEquals[(ok;held);(`symbol$();0);"deferred: not done, and not yet run"];
    .qunit.assertEquals[.qt.qetl.job.stream.endofday.seen;enlist .qt.qetl.job.stream.endofday.d0;"it runs when the unit ends"]};

/ A job that restores from its output moves its day marker once its deferred end of day has run: left on the ended day,
/ a restart before the next end of day would replay the whole of it again.
.qt.qetl.job.stream.endofday.test_a_deferred_end_of_day_moves_the_day_marker_once_it_has_run:{[t]
    nm:`eod_r;
    if[not nm in key .qetl.job.stream.jobs;
        .qetl.job.stream.define[nm;.qt.qetl.job.stream.endofday.subscriber[nm;{[d] }],`replay`restore_from!(1b;enlist `eod_r_out)]];
    `.qetl.job.stream.running set enlist nm;
    .qetl.job.stream.mark_day_ran[nm;.qt.qetl.job.stream.endofday.d0];
    `.qetl.job.stream.serial.busy set enlist nm;
    .qetl.job.stream.end_of_day .qt.qetl.job.stream.endofday.d0;
    held:.qetl.job.stream.last_day_ran nm;
    `.qetl.job.stream.serial.busy set `symbol$();
    .qetl.job.stream.serial.drain nm;
    .qunit.assertEquals[(held;.qetl.job.stream.last_day_ran nm);.qt.qetl.job.stream.endofday.d0+0 1;"held while deferred, moved once the deferred call ran"]};

/ A job down across a roll publishes what the missed day left owed in on_replayed. Dying there, it has not caught that day up: the marker
/ stays, and the next start replays it again.
.qt.qetl.job.stream.endofday.test_a_start_that_dies_in_on_replayed_leaves_the_day_marker:{[t]
    nm:`eod_owed;
    if[not nm in key .qetl.job.stream.jobs;
        .qetl.job.stream.define[nm;.qt.qetl.job.stream.endofday.subscriber[nm;{[d] }],`replay`restore_from`on_replayed!(1b;enlist `eod_r_out;{[] if[.qt.qetl.job.stream.endofday.dies; '"lost the plant"]})]];
    d0:.qt.qetl.job.stream.endofday.d0;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    .qetl.job.stream.mark_day_ran[nm;d0];
    tr:.qt.qetl.once.transport[],`earlier_days`plant_day`has_log!({[tbls;a;b] ()};{[d;u] d}[d0+1];{[day] 1b});
    .qt.qetl.job.stream.endofday.dies:1b;
    e:@[{.qetl.job.stream.start . x;""};(nm;tr);{x}];
    held:.qetl.job.stream.last_day_ran nm;
    .qt.qetl.job.stream.endofday.dies:0b;
    .qetl.job.stream.start[nm;tr];
    moved:.qetl.job.stream.last_day_ran nm;
    system "rm -f ",.qetl.job.stream.day_marker_path[nm],"*";
    `.qetl.job.stream.running set .qetl.job.stream.running except nm;
    .qunit.assertEquals[(e;held;moved);("lost the plant";d0;d0+1);"still the missed day after the failed start, today after the good one"]};

.qt.qetl.job.stream.endofday.test_a_job_that_is_not_running_is_not_called:{[t]
    `.qt.qetl.job.stream.endofday.seen set ();
    if[not `eod_c in key .qetl.job.stream.jobs; .qetl.job.stream.define[`eod_c;.qt.qetl.job.stream.endofday.subscriber[`eod_c;{[d] .qt.qetl.job.stream.endofday.seen,:d}]]];
    `.qetl.job.stream.running set `symbol$();
    .qetl.job.stream.end_of_day .qt.qetl.job.stream.endofday.d0;
    .qunit.assertEquals[count .qt.qetl.job.stream.endofday.seen;0;"declared but not started in this process"]};

/ --- the plant's roll -----------------------------------------------------

.qt.qetl.job.stream.endofday.test_the_plant_rolls_its_log_to_the_new_day:{[t]
    dir:first system "mktemp -d";
    .qetl.tick.reset[];
    .qetl.tick.schema[`eodx;([] time:`timestamp$(); v:`long$())];
    .qetl.tick.open_log[dir;`eodlog;.qt.qetl.job.stream.endofday.d0];
    .qetl.tick.publish[`eodx;([] v:enlist 1)];
    first_log:.qetl.tick.log_path;
    ended:.qetl.tick.roll .qt.qetl.job.stream.endofday.d0+1;
    .qetl.tick.publish[`eodx;([] v:enlist 2)];
    .qunit.assertEquals[ended;.qt.qetl.job.stream.endofday.d0;"it reports the day that ended"];
    .qunit.assertEquals[.qetl.tick.log_date;.qt.qetl.job.stream.endofday.d0+1;"and is on the new one"];
    .qunit.assertEquals[(-11!(-2;first_log);-11!(-2;.qetl.tick.log_path));1 1;
        "yesterday's message stays in yesterday's log, today's opens today's"];
    .qetl.tick.reset[]};

.qt.qetl.job.stream.endofday.test_a_plant_with_no_log_has_no_day_to_end:{[t]
    .qetl.tick.reset[];
    .qunit.assertThrows[.qetl.tick.roll;.qt.qetl.job.stream.endofday.d0;"roll: no log is open*";"refused by name"]};

/ --- fx_positions carries its book ------------------------------------------

.qt.qetl.job.stream.endofday.test_fx_positions_carries_its_book_and_a_restart_agrees:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    on:.qpipe.job.fx_positions.on_batch;
    on[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    / day 1 ends: the book is published as day 2 opens
    n:.qetl.job.stream.snapshot `fx_positions;
    .qunit.assertEquals[n;1;"one position carried"];
    opening:.qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    .qunit.assertEquals[exec base_qty from opening;enlist 1e6;"the day-1 position"];
    / day 2: one more fill, in the process that kept running
    day2:.qt.qetl.job.stream.endofday.fill[`EURUSD;1;5e5;1.12;`london;`spot];
    on[`executions;day2];
    running:.qpipe.job.fx_positions.positions;
    / a restart on day 2 replays day 2's log: the opening book, then the fill
    `.qpipe.job.fx_positions.positions set `sym`book`product xkey .qpipe.job.fx_positions.desk_book;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;((`fx_position_open;opening);(`executions;day2))];
    .qunit.assertEquals[.qpipe.job.fx_positions.positions;running;"restarted and kept-running books agree"];
    .qunit.assertEquals[exec base_qty from .qpipe.job.fx_positions.positions;enlist 1.5e6;"1mm carried plus 500k today"]};

.qt.qetl.job.stream.endofday.test_fx_positions_ignores_its_own_live_echo:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    .qpipe.job.fx_positions.on_batch[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    before:.qpipe.job.fx_positions.positions;
    (.qetl.job.stream.handler `fx_positions)[`fx_position_open;0#0!before];
    .qunit.assertEquals[.qpipe.job.fx_positions.positions;before;"live, the opening book changes nothing"]};

.qt.qetl.job.stream.endofday.test_an_empty_book_carries_nothing:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    .qunit.assertEquals[.qetl.job.stream.snapshot `fx_positions;0;"nothing to carry"];
    .qunit.assertEquals[count .qt.qetl.job.stream.endofday.sent;0;"so nothing is published"]};

/ #960: the plant rolls and tells the job asynchronously, so a fill can be
/ logged BEFORE the job's opening row; live, the job applied it on top of
/ its snapshot.
.qt.qetl.job.stream.endofday.test_fx_positions_keeps_a_fill_logged_before_the_opening_row:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    on:.qpipe.job.fx_positions.on_batch;
    on[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    .qetl.job.stream.snapshot `fx_positions;
    opening:.qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    / logged after the roll, so stamped later than anything the snapshot holds
    early:update time:.qt.qetl.job.stream.endofday.t1+0D00:00:01 from .qt.qetl.job.stream.endofday.fill[`EURUSD;-1;4e5;1.105;`london;`spot];
    on[`executions;early];
    running:.qpipe.job.fx_positions.positions;
    `.qpipe.job.fx_positions.positions set `sym`book`product xkey .qpipe.job.fx_positions.desk_book;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;((`executions;early);(`fx_position_open;opening))];
    .qunit.assertEquals[.qpipe.job.fx_positions.positions;running;"restarted and kept-running books agree"];
    .qunit.assertEquals[exec base_qty, fill_count from .qpipe.job.fx_positions.positions;`base_qty`fill_count!(enlist 6e5;enlist 2);"600k net, two fills"]};

.qt.qetl.job.stream.endofday.test_fx_positions_first_day_without_an_opening_row_replays_as_before:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    on:.qpipe.job.fx_positions.on_batch;
    f:.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot];
    on[`executions;f];
    running:.qpipe.job.fx_positions.positions;
    `.qpipe.job.fx_positions.positions set `sym`book`product xkey .qpipe.job.fx_positions.desk_book;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;enlist (`executions;f)];
    .qunit.assertEquals[.qpipe.job.fx_positions.positions;running;"no opening row: the log alone rebuilds the book"]};

/ --- posbook carries its book ------------------------------------------------

.qt.qetl.job.stream.endofday.test_posbook_carries_its_book_and_a_restart_agrees:{[t]
    .qt.qetl.job.stream.endofday.record[`posbook];
    on:.qpipe.job.posbook.on_batch;
    on[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    .qetl.job.stream.snapshot `posbook;
    opening:.qt.qetl.job.stream.endofday.sent_on[`position_open];
    day2:.qt.qetl.job.stream.endofday.fill[`EURUSD;-1;4e5;1.105;`london;`spot];
    on[`executions;day2];
    running:.qpipe.job.posbook.book;
    `.qpipe.job.posbook.book set 1!.qpipe.job.posbook.position_book;
    .qt.qetl.job.stream.endofday.replay[`posbook;((`position_open;opening);(`executions;day2))];
    .qunit.assertEquals[.qpipe.job.posbook.book;running;"restarted and kept-running books agree"];
    .qunit.assertEquals[exec qty from .qpipe.job.posbook.book;enlist 6e5;"1mm carried, 400k sold today"]};

/ #960: posbook's avg_price and realised P&L depend on lot order, so a fill
/ logged before the opening row is re-applied after it, not summed.
.qt.qetl.job.stream.endofday.test_posbook_keeps_a_fill_logged_before_the_opening_row:{[t]
    .qt.qetl.job.stream.endofday.record[`posbook];
    on:.qpipe.job.posbook.on_batch;
    on[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    .qetl.job.stream.snapshot `posbook;
    opening:.qt.qetl.job.stream.endofday.sent_on[`position_open];
    / logged after the roll, so stamped later than anything the snapshot holds
    early:update time:.qt.qetl.job.stream.endofday.t1+0D00:00:01 from .qt.qetl.job.stream.endofday.fill[`EURUSD;-1;4e5;1.105;`london;`spot];
    on[`executions;early];
    running:.qpipe.job.posbook.book;
    `.qpipe.job.posbook.book set 1!.qpipe.job.posbook.position_book;
    .qt.qetl.job.stream.endofday.replay[`posbook;((`executions;early);(`position_open;opening))];
    .qunit.assertEquals[.qpipe.job.posbook.book;running;"restarted and kept-running books agree"];
    .qunit.assertEquals[exec qty, realized_pnl from .qpipe.job.posbook.book;`qty`realized_pnl!(enlist 6e5;enlist 2000f);"600k left, 400k*0.005 realised"];
    .qunit.assertFalse[`posbook in key .qetl.job.stream.carry_log;"the recorded batches are forgotten"]};

.qt.qetl.job.stream.endofday.test_posbook_first_day_without_an_opening_row_replays_as_before:{[t]
    .qt.qetl.job.stream.endofday.record[`posbook];
    on:.qpipe.job.posbook.on_batch;
    f:.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot];
    on[`executions;f];
    running:.qpipe.job.posbook.book;
    `.qpipe.job.posbook.book set 1!.qpipe.job.posbook.position_book;
    .qt.qetl.job.stream.endofday.replay[`posbook;enlist (`executions;f)];
    .qunit.assertEquals[.qpipe.job.posbook.book;running;"no opening row: the log alone rebuilds the book"];
    .qunit.assertFalse[`posbook in key .qetl.job.stream.carry_log;"replay state is reset"]};

.qt.qetl.job.stream.endofday.test_posbook_restart_with_the_opening_row_first_is_unchanged:{[t]
    .qt.qetl.job.stream.endofday.record[`posbook];
    on:.qpipe.job.posbook.on_batch;
    on[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    .qetl.job.stream.snapshot `posbook;
    opening:.qt.qetl.job.stream.endofday.sent_on[`position_open];
    day2:.qt.qetl.job.stream.endofday.fill[`EURUSD;-1;4e5;1.105;`london;`spot];
    on[`executions;day2];
    running:.qpipe.job.posbook.book;
    `.qpipe.job.posbook.book set 1!.qpipe.job.posbook.position_book;
    .qt.qetl.job.stream.endofday.replay[`posbook;((`position_open;opening);(`executions;day2))];
    .qunit.assertEquals[.qpipe.job.posbook.book;running;"no early fill: same book"]};

/ --- the shell's carry (#963) ---------------------------------------------

.qt.qetl.job.stream.endofday.test_a_malformed_carry_is_refused:{[t]
    d:`procname`subscribe_to`outputs`on_batch`replay`carry!(`eodcar1;enlist `executions;enlist `eodx_open;{[t;x]};1b;0);
    .qunit.assertThrows[.qetl.job.stream.define[`eod_car;];d;"*carry must be a dict of state and table*";"not a dict"];
    d[`carry]:`state`table!(`book;`elsewhere);
    .qunit.assertThrows[.qetl.job.stream.define[`eod_car;];d;"*must be one the job publishes*";"a table it does not publish"];
    d[`carry]:`state`table!(`book;`eodx_open); d[`replay]:0b;
    .qunit.assertThrows[.qetl.job.stream.define[`eod_car;];d;"*needs replay 1b*";"nothing would read it back"]};

.qt.qetl.job.stream.endofday.test_a_carry_takes_only_state_table_and_a_positive_cap:{[t]
    d:`procname`subscribe_to`outputs`on_batch`replay`carry!(`eodcar1;enlist `executions;enlist `eodx_open;{[t;x]};1b;`state`table`window!(`book;`eodx_open;0D00:01));
    .qunit.assertThrows[.qetl.job.stream.define[`eod_car;];d;"*declares window, which a carry does not take - the keys are state, table, cap, inputs, keep, seen";"the old time window is gone"];
    d[`carry]:`state`table`cap!(`book;`eodx_open;0);
    .qunit.assertThrows[.qetl.job.stream.define[`eod_car;];d;"*cap must be a positive long*";"a cap that holds nothing"]};

/ #1015: the snapshot says how far its state had got, so a replay re-applies
/ exactly the rows it lacks, however long after the log's start it lands.
.qt.qetl.job.stream.endofday.test_a_snapshot_names_the_last_batch_its_state_applied:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    (.qetl.job.stream.handler `fx_positions)[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    .qetl.job.stream.snapshot `fx_positions;
    .qunit.assertEquals[exec carried_to from .qt.qetl.job.stream.endofday.sent_on `fx_position_open;enlist .qt.qetl.job.stream.endofday.t1;"the day-1 fill's plant time"]};

/ #2337: a restore takes the snapshot's boundary as its own, so a snapshot
/ taken again with no new fill still says how far the state had got.
.qt.qetl.job.stream.endofday.test_a_restore_keeps_the_snapshot_boundary_for_the_next_one:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    (.qetl.job.stream.handler `fx_positions)[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    .qetl.job.stream.snapshot `fx_positions;
    opening:.qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    .qetl.job.stream.reset `fx_positions;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;enlist (`fx_position_open;opening)];
    .qunit.assertEquals[.qetl.job.stream.carried_to`fx_positions;.qt.qetl.job.stream.endofday.t1;"the restored state applied through the snapshot's boundary"];
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    .qetl.job.stream.snapshot `fx_positions;
    .qunit.assertEquals[exec carried_to from .qt.qetl.job.stream.endofday.sent_on `fx_position_open;enlist .qt.qetl.job.stream.endofday.t1;
        "and the snapshot taken again says so, not 0Np"]};

.qt.qetl.job.stream.endofday.late_snapshot_replay:{[]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    h:.qetl.job.stream.handler `fx_positions;
    h[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    .qetl.job.stream.snapshot `fx_positions;
    / the snapshot reaches the log an hour after the roll
    opening:update time:.qt.qetl.job.stream.endofday.t1+0D01 from .qt.qetl.job.stream.endofday.sent_on `fx_position_open;
    early:update time:.qt.qetl.job.stream.endofday.t1+0D00:00:01 from .qt.qetl.job.stream.endofday.fill[`EURUSD;-1;4e5;1.105;`london;`spot];
    later:update time:.qt.qetl.job.stream.endofday.t1+0D00:30 from .qt.qetl.job.stream.endofday.fill[`GBPUSD;1;1e6;1.27;`london;`spot];
    h[`executions;early]; h[`executions;later];
    `.qt.qetl.job.stream.endofday.running_book set .qpipe.job.fx_positions.positions;
    .qetl.job.stream.reset `fx_positions;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;((`executions;early);(`executions;later);(`fx_position_open;opening))];
    }

.qt.qetl.job.stream.endofday.errors:{[lines] lines where `ERROR=first each lines}

.qt.qetl.job.stream.endofday.test_a_late_snapshot_still_restores_the_whole_book:{[t]
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] .qt.qetl.job.stream.endofday.late_snapshot_replay];
    .qunit.assertEquals[.qpipe.job.fx_positions.positions;.qt.qetl.job.stream.endofday.running_book;"restarted and kept-running books agree"];
    .qunit.assertEquals[count e;0;"and nothing is reported lost"]};

/ A batch logged before the snapshot but already IN it - one the job applied
/ before taking it - is not applied twice.
.qt.qetl.job.stream.endofday.test_a_batch_the_snapshot_holds_is_not_applied_again:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    h:.qetl.job.stream.handler `fx_positions;
    h[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    held:update time:.qt.qetl.job.stream.endofday.t1+0D00:00:01 from .qt.qetl.job.stream.endofday.fill[`EURUSD;1;2e5;1.1;`london;`spot];
    h[`executions;held];
    .qetl.job.stream.snapshot `fx_positions;
    opening:.qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    running:.qpipe.job.fx_positions.positions;
    .qetl.job.stream.reset `fx_positions;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;((`executions;held);(`fx_position_open;opening))];
    .qunit.assertEquals[.qpipe.job.fx_positions.positions;running;"1.2mm, not 1.4mm"]};

/ A recording is capped; a snapshot that arrives after the cap cannot have the
/ dropped batches re-applied, and says so rather than leaving the book short.
.qt.qetl.job.stream.endofday.capped:{[]
    if[not `eod_cap in key .qetl.job.stream.jobs;
        `.qpipe.job.eod_cap.book set ([] sym:`symbol$(); qty:`float$());
        .qetl.job.stream.define[`eod_cap;`procname`subscribe_to`outputs`on_batch`replay`carry!(
            `eodcap1;enlist `executions;enlist `eodx_open;{[t;x] `.qpipe.job.eod_cap.book upsert select sym, qty:size from x};1b;
            `state`table`cap!(`book;`eodx_open;1))]];
    `.qpipe.job.eod_cap.book set ([] sym:`symbol$(); qty:`float$());
    f:.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot];
    .qt.qetl.job.stream.endofday.replay[`eod_cap;((`executions;f);(`executions;f);(`eodx_open;([] time:enlist .qt.qetl.job.stream.endofday.t1; sym:`EURUSD; qty:3e6; carried_to:enlist 0Np)))];
    }

/ #2893: a carried snapshot that cannot be restored (the state gained a column
/ since it was published) was quarantined by the replay and counted nowhere -
/ guarded wraps on_batch, and the carry table never reaches it - and
/ missed_end_of_day stayed quiet, so the job came up healthy on a flat book.
.qt.qetl.job.stream.endofday.test_a_carried_snapshot_that_cannot_be_restored_is_counted_and_said:{[t]
    if[not `eod_shape in key .qetl.job.stream.jobs;
        `.qpipe.job.eod_shape.book set ([] sym:`symbol$(); qty:`float$(); avg_px:`float$());
        .qetl.job.stream.define[`eod_shape;`procname`subscribe_to`outputs`on_batch`replay`carry!(
            `eodshape1;enlist `executions;enlist `eodx_open;{[t;x] `.qpipe.job.eod_shape.book upsert select sym, qty:size, avg_px:price from x};1b;
            `state`table!(`book;`eodx_open))]];
    `.qpipe.job.eod_shape.book set 0#.qpipe.job.eod_shape.book;
    before:.qetl.stream_health.of[`eod_shape]`failed;
    / yesterday's snapshot, published before the book had an avg_px
    snap:([] time:enlist .qt.qetl.job.stream.endofday.t1; sym:enlist `EURUSD; qty:enlist 5e6; carried_to:enlist 0Np);
    msgs:((`eodx_open;snap);(`executions;.qt.qetl.job.stream.endofday.fill[`USDJPY;1;1e6;150f;`london;`spot]));
    tr:`connect`publisher`subscribe`timer`recovery!({[] };{[] {[t;x] count x}};
        {[msgs;tbls;h;replay] if[replay; {[h;m] h . m}[h] each msgs];}[msgs];{[n;p;f] };0b);
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {[tr;unused] .qetl.job.stream.start[`eod_shape;tr]}[tr]];
    h:.qetl.stream_health.of`eod_shape;
    .qunit.assertEquals[h`failed;before+2;"the snapshot that could not be restored is counted, and the job gapped for it"];
    .qunit.assertTrue[all (h`last_error) like/: ("its carried state is incomplete: *";"*lacks avg_px*";"*accept_carry`eod_shape*");"naming the column the snapshot lacks, and the way out"];
    .qunit.assertTrue[any e[;2] like "*snapshot was replayed but could not be restored*";"and the restart says the carried state is missing"]};

.qt.qetl.job.stream.endofday.test_a_snapshot_after_the_cap_is_logged_as_an_error:{[t]
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] .qt.qetl.job.stream.endofday.capped];
    .qunit.assertEquals[count e;1;"one error for the abandoned recording"];
    .qunit.assertEquals[e[0;3]`job;`eod_cap;"naming the job"];
    .qunit.assertEquals[e[0;3]`cap;1;"and the cap it overran"]};

/ #1372: a recording that overflows between two snapshots has lost only the
/ batches the later snapshot does not already hold. The job caps at 2 rows;
/ replay s1, fills at t1+01:00..t1+03:00 (the third is dropped), then s2 with
/ carried_to t1+03:00, after `extra` more fills later than that (log order
/ before s2, as when the snapshot is published late).
.qt.qetl.job.stream.endofday.capped2:{[extra]
    if[not `eod_cap2 in key .qetl.job.stream.jobs;
        `.qpipe.job.eod_cap2.book set ([] sym:`symbol$(); qty:`float$());
        .qetl.job.stream.define[`eod_cap2;`procname`subscribe_to`outputs`on_batch`replay`carry!(
            `eodcap2;enlist `executions;enlist `eodx_open;{[t;x] `.qpipe.job.eod_cap2.book upsert select sym, qty:size from x};1b;
            `state`table`cap!(`book;`eodx_open;2))]];
    `.qpipe.job.eod_cap2.book set ([] sym:`symbol$(); qty:`float$());
    fl:{[s;h] update time:.qt.qetl.job.stream.endofday.t1+h from .qt.qetl.job.stream.endofday.fill[s;1;1e6;1.1;`london;`spot]};
    s1:([] time:enlist .qt.qetl.job.stream.endofday.t1; sym:enlist `AAA; qty:enlist 1e6; carried_to:enlist 0Np);
    s2:([] time:4#.qt.qetl.job.stream.endofday.t1+0D04:00:00; sym:`AAA`BBB`CCC`DDD; qty:1e6 1e6 1e6 1e6; carried_to:4#.qt.qetl.job.stream.endofday.t1+0D03:00:00);
    seq:((`executions;fl[`BBB;0D01:00:00]);(`executions;fl[`CCC;0D02:00:00]);(`executions;fl[`DDD;0D03:00:00]));
    if[extra; seq,:enlist (`executions;fl[`EEE;0D04:00:00])];
    .qt.qetl.job.stream.endofday.replay[`eod_cap2;(enlist (`eodx_open;s1)),seq,enlist (`eodx_open;s2)];
    }

.qt.qetl.job.stream.endofday.test_a_snapshot_covering_every_dropped_batch_is_not_an_error:{[t]
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qt.qetl.job.stream.endofday.capped2[0b]}];
    .qunit.assertEquals[count e;0;"the snapshot holds the dropped batch, so nothing is missing"];
    .qunit.assertEquals[select from .qpipe.job.eod_cap2.book;([] sym:`AAA`BBB`CCC`DDD; qty:4#1e6);"and the book is the snapshot's"]};

.qt.qetl.job.stream.endofday.test_a_dropped_batch_later_than_the_snapshot_is_still_an_error:{[t]
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qt.qetl.job.stream.endofday.capped2[1b]}];
    .qunit.assertEquals[count e;1;"a batch after the snapshot's carried_to was dropped: really missing"];
    .qunit.assertEquals[e[0;3]`job;`eod_cap2;"naming the job"]};

/ #1384: past the cap, a dropped batch with no time column counts as latest
/ (0Wp), so any snapshot is short of it; an empty batch drops nothing (0Np).
/ The guard read `not[(time in cols x) and count x]`, which sent a non-empty
/ batch without time to 0Np and made the restore check pass in silence.
.qt.qetl.job.stream.endofday.test_a_dropped_batch_without_time_counts_as_latest:{[t]
    .qt.qetl.job.stream.endofday.capped2[0b];
    .qetl.job.stream.carry_log[`eod_cap2]:(`recording;2;();0Np);
    .qetl.job.stream.record[`eod_cap2;`eodx_notime;([] sym:`AAA`BBB; qty:1 2f);()];
    r:.qetl.job.stream.carry_log`eod_cap2;
    / the recording is this test's alone: the next test's replay must not inherit it
    .qetl.job.stream.carry_log:(enlist `eod_cap2) _ .qetl.job.stream.carry_log;
    .qunit.assertEquals[r 0;`full;"the batch overran the cap"];
    .qunit.assertEquals[r 3;0Wp;"and, with no time to say otherwise, it is the latest dropped"]};

.qt.qetl.job.stream.endofday.test_an_empty_batch_past_the_cap_drops_nothing:{[t]
    .qt.qetl.job.stream.endofday.capped2[0b];
    .qetl.job.stream.carry_log[`eod_cap2]:(`full;3;();0Np);
    .qetl.job.stream.record[`eod_cap2;`eodx_notime;([] sym:`symbol$(); qty:`float$());()];
    r:.qetl.job.stream.carry_log`eod_cap2;
    .qetl.job.stream.carry_log:(enlist `eod_cap2) _ .qetl.job.stream.carry_log;
    / max over two nulls is -0Wp: below every carried_to, so the restore check stays quiet
    .qunit.assertTrue[(r 3) in (0Np;-0Wp);"nothing was dropped, so nothing is latest"]};

/ --- a missed end of day (#1072) -------------------------------------------

/ The errors missed_end_of_day logs for fx_positions with `marker` as the
/ last end of day it saw (0Nd: none recorded), and `status` its carry's.
.qt.qetl.job.stream.endofday.missed:{[marker;status]
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    system "rm -f ",p,"*";
    if[not null marker; .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist marker)]];
    if[not null status; .qetl.job.stream.carry_log[`fx_positions]:(status;0;();0Np)];
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qetl.job.stream.missed_end_of_day[`fx_positions;.z.D]}];
    .qetl.job.stream.replayed `fx_positions;
    system "rm -f ",p,"*";
    e}

.qt.qetl.job.stream.endofday.test_a_restart_after_a_missed_end_of_day_says_so:{[t]
    e:.qt.qetl.job.stream.endofday.missed[.z.D-3;`recording];
    .qunit.assertEquals[count e;1;"one error: the book lacks what was carried from before today"];
    .qunit.assertEquals[e[0;3]`last_end_of_day;.z.D-3;"naming the last end of day the job saw"]};

.qt.qetl.job.stream.endofday.test_a_flat_end_of_day_a_first_start_and_a_found_snapshot_are_quiet:{[t]
    .qunit.assertEquals[count .qt.qetl.job.stream.endofday.missed[.z.D-1;`recording];0;"yesterday's end of day was seen - its book was just flat"];
    .qunit.assertEquals[count .qt.qetl.job.stream.endofday.missed[0Nd;`recording];0;"a first start has no end of day to have missed"];
    .qunit.assertEquals[count .qt.qetl.job.stream.endofday.missed[.z.D-3;`restored];0;"a snapshot was found, so nothing is missing"]};

.qt.qetl.job.stream.endofday.test_end_of_day_records_the_day_a_carrying_job_saw_end:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    `.qetl.job.stream.running set enlist `fx_positions;
    .qetl.job.stream.end_of_day .qt.qetl.job.stream.endofday.d0;
    m:first (.qetl.job.bounded.state.durable_get p)`last_end_of_day;
    system "rm -f ",p,"*";
    .qunit.assertEquals[m;.qt.qetl.job.stream.endofday.d0;"the date that ended, kept beside the ledgers"]};

/ The carry marker of fx_positions after `end_of_day` with a seeded marker
/ (d0-1) and a publisher that does `pub`; 0Nd when none was recorded.
.qt.qetl.job.stream.endofday.marker_after:{[pub]
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    system "rm -f ",p,"*";
    .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist .qt.qetl.job.stream.endofday.d0-1)];
    .qetl.job.stream.wire[`fx_positions;pub];
    (.qetl.job.stream.handler `fx_positions)[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    `.qetl.job.stream.running set enlist `fx_positions;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qetl.job.stream.end_of_day .qt.qetl.job.stream.endofday.d0}];
    m:.qetl.job.stream.last_end_seen `fx_positions;
    system "rm -f ",p,"*";
    (m;e)}

.qt.qetl.job.stream.endofday.test_a_snapshot_the_plant_refused_leaves_the_end_of_day_marker_alone:{[t]
    r:.qt.qetl.job.stream.endofday.marker_after {[t;x] '"plant refused: ",string t};
    .qunit.assertEquals[r 0;.qt.qetl.job.stream.endofday.d0-1;"the end of day was not carried, so it is not recorded"];
    .qunit.assertEquals[count r 1;1;"and the failure is logged once"]};

.qt.qetl.job.stream.endofday.test_a_snapshot_the_publish_check_withheld_leaves_the_end_of_day_marker_alone:{[t]
    r:.qt.qetl.job.stream.endofday.marker_after {[t;x] .qetl.job.stream.withhold[`fx_positions;t;x;"test withhold";();count x]};
    .qunit.assertEquals[r 0;.qt.qetl.job.stream.endofday.d0-1;"a withheld snapshot did not carry the book across"];
    .qunit.assertTrue[any {(x[3]`error) like "*withheld by the publish check*"} each r 1;"and the failure says it was withheld"]};

.qt.qetl.job.stream.endofday.test_a_withheld_snapshot_is_an_error_not_a_count:{[t]
    .qetl.job.stream.wire[`fx_positions;{[t;x] .qetl.job.stream.withhold[`fx_positions;t;x;"test withhold";();count x]}];
    (.qetl.job.stream.handler `fx_positions)[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]];
    .qunit.assertThrows[{[j] .qetl.job.stream.snapshot j};`fx_positions;"*carry snapshot withheld by the publish check*";"snapshot refuses to report a withheld batch as published"]};

/ Two snapshots in one replay (catch_up, then today's log, #1308): each is
/ amended by the fills logged before it but not in it.
.qt.qetl.job.stream.endofday.test_every_snapshot_in_a_replay_is_amended_by_the_fills_it_lacks:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    h:.qetl.job.stream.handler `fx_positions;
    f1:.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot];
    f2:update time:.qt.qetl.job.stream.endofday.t1+0D01 from .qt.qetl.job.stream.endofday.fill[`GBPUSD;1;1e6;1.27;`london;`spot];
    g:update time:.qt.qetl.job.stream.endofday.t1+0D02 from .qt.qetl.job.stream.endofday.fill[`USDJPY;1;1e6;150f;`london;`spot];
    h[`executions;f1]; .qetl.job.stream.snapshot `fx_positions;
    h[`executions;f2]; .qetl.job.stream.snapshot `fx_positions;
    h[`executions;g];
    s:.qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    s1:select from s where carried_to=.qt.qetl.job.stream.endofday.t1;
    s2:select from s where carried_to=.qt.qetl.job.stream.endofday.t1+0D01;
    live:.qpipe.job.fx_positions.positions;
    .qetl.job.stream.reset `fx_positions;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;((`fx_position_open;s1);(`executions;f2);(`executions;g);(`fx_position_open;s2))];
    .qunit.assertEquals[.qpipe.job.fx_positions.positions;live;"the replayed book is the live one: the second snapshot did not drop g"];
    .qunit.assertEquals[count .qpipe.job.fx_positions.positions;3;"three positions"]};

/ A snapshot that restores keeps the recording for the next: a second snapshot in the same replay holds an older
/ state, and the fill logged ahead of both is applied again over it (it was dropped with the first restore's recording).
.qt.qetl.job.stream.endofday.test_a_second_snapshot_in_a_replay_is_amended_by_a_fill_logged_before_both:{[t]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    h:.qetl.job.stream.handler `fx_positions;
    f1:.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot];
    f2:update time:.qt.qetl.job.stream.endofday.t1+0D01 from .qt.qetl.job.stream.endofday.fill[`GBPUSD;1;1e6;1.27;`london;`spot];
    h[`executions;f1]; .qetl.job.stream.snapshot `fx_positions;
    h[`executions;f2];
    s:.qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    live:.qpipe.job.fx_positions.positions;
    .qetl.job.stream.reset `fx_positions;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;((`executions;f2);(`fx_position_open;s);(`fx_position_open;s))];
    .qunit.assertEquals[.qpipe.job.fx_positions.positions;live;"the fill f2 survives the second restore"]};

/ A redelivery the live job dropped is dropped again on a restore, though the ledger of applied fills was pruned
/ (by the newest fill's time) between the redelivery and the snapshot that arrives behind it.
.qt.qetl.job.stream.endofday.restored_book:{[]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    h:.qetl.job.stream.handler `fx_positions;
    f:.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot];
    dup:update time:.qt.qetl.job.stream.endofday.t1+0D00:00:01 from f;
    g:update time:.qt.qetl.job.stream.endofday.t1+2D from .qt.qetl.job.stream.endofday.fill[`GBPUSD;1;1e6;1.27;`london;`spot];
    h[`executions;f]; .qetl.job.stream.snapshot `fx_positions;
    h[`executions;dup]; h[`executions;g];
    s:.qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    live:.qpipe.job.fx_positions.positions;
    .qetl.job.stream.reset `fx_positions;
    .qt.qetl.job.stream.endofday.replay[`fx_positions;((`executions;f);(`executions;dup);(`executions;g);(`fx_position_open;s))];
    (live;.qpipe.job.fx_positions.positions;.qpipe.job.fx_positions.applied)}

.qt.qetl.job.stream.endofday.test_a_redelivery_dropped_live_is_dropped_on_a_restore_too:{[t]
    r:.qt.qetl.job.stream.endofday.restored_book[];
    .qunit.assertEquals[r 1;r 0;"the restored book is the live one: the redelivered fill is netted once"];
    .qunit.assertEquals[count r 2;1;"and the ledger is as the live job left it, pruned"]};

/ A carry with no `inputs` also records the job's own replayed output (fx_limit_breach): a batch without the ledger's key columns is recorded
/ with no entries, not refused, so the breach throttle is restored and nothing is quarantined.
.qt.qetl.job.stream.endofday.test_a_replayed_breach_row_restores_the_throttle_and_is_not_quarantined:{[t]
    b:(cols .qetl.plant.shape`fx_limit_breach) xcols enlist (first each flip .qetl.plant.shape`fx_limit_breach),`time`sym`book`product`metric`observed`cap`severity!(.qt.qetl.job.stream.endofday.t1;`EURUSD;`london;`spot;`base_qty;2f;1f;`warn);
    .qetl.job.stream.reset `fx_positions;
    `.qetl.job.stream.replaying set 1b;
    r:.[(.qetl.job.stream.handler `fx_positions);(`fx_limit_breach;b);{"THREW ",x}];
    `.qetl.job.stream.replaying set 0b;
    n:count .qpipe.job.fx_positions.alerts;
    .qetl.job.stream.reset `fx_positions;
    .qunit.assertTrue[not 10h=type r;"the breach row is handled, not thrown"];
    .qunit.assertEquals[n;1;"and the throttle holds the breach it published before the restart"]};

.qt.qetl.job.stream.endofday.test_a_carry_seen_must_name_a_keyed_table_the_job_defines:{[t]
    d:`procname`subscribe_to`outputs`on_batch`replay`carry!(`eodcar1;enlist `executions;enlist `eodx_open;{[t;x]};1b;`state`table`seen!(`book;`eodx_open;`nowhere));
    .qunit.assertThrows[.qetl.job.stream.define[`eod_car;];d;"*seen names nowhere, which*";"a ledger the job lacks"];
    `.qpipe.job.eod_car.book set ([] sym:`symbol$(); qty:`float$());
    d[`carry]:`state`table`seen!(`book;`eodx_open;`book);
    .qunit.assertThrows[.qetl.job.stream.define[`eod_car;];d;"*must be a keyed table*";"a ledger that is not keyed"];
    delete book from `.qpipe.job.eod_car};

/ --- the remedy: replay the days it was down across (#1072) ----------------

/ A plant whose logs run from the day after `marker` to today. The first log
/ opens with the snapshot of a book carrying 1mm EURUSD (the job was running
/ at that roll); each log then holds one 100k fill, and no later roll wrote a
/ snapshot - the job was down. Returns the marker's date.
.qt.qetl.job.stream.endofday.missed_logs:{[marker] .qt.qetl.job.stream.endofday.missed_logs_to[marker;1b;.z.D]}

/ The same, carrying a book (`seeded` 1b) or flat at the marker (0b - no
/ snapshot is written then), with the plant's last log being `through`.
.qt.qetl.job.stream.endofday.missed_logs_to:{[marker;seeded;through]
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    if[seeded; .qpipe.job.fx_positions.on_batch[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]]];
    .qetl.job.stream.snapshot `fx_positions;
    opening:.qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    dir:first system "mktemp -d";
    .qetl.tick.reset[];
    .qetl.tick.open_log[dir;`eodgap;marker+1];
    if[seeded; .qetl.tick.publish[`fx_position_open;opening]];
    days:(marker+1)+til through-marker;
    {[dt] if[not dt=.qetl.tick.log_date; .qetl.tick.roll dt]; .qetl.tick.publish[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e5;1.1;`london;`spot]]} each days;
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    system "rm -f ",p,"*";
    .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist marker)];
    marker}

/ The transport a local restart uses: today's log through the handler, and
/ the earlier days from the plant's logs.
.qt.qetl.job.stream.endofday.gap_transport:{[]
    `connect`publisher`subscribe`timer`earlier_days`plant_day`has_log!(
        {[] };
        {[] {[t;x] count x}};
        {[tbls;h;replay] .qetl.tick.replay[.qetl.tick.log_path;{[tbls;h;t;r] if[t in tbls; h[t;r]]}[tbls;h]]};
        {[n;p;f] };
        {[tbls;a;b] .qetl.tick.earlier_days[tbls;a;b]};
        {[] .qetl.tick.plant_day[]};
        {[dt] .qetl.tick.has_log dt})}

/ Restart fx_positions after `missed_logs[marker]`; the errors it logged, and
/ the book it holds.
.qt.qetl.job.stream.endofday.restart_after:{[marker]
    .qt.qetl.job.stream.endofday.missed_logs marker;
    .qetl.job.stream.reset `fx_positions;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qetl.job.stream.start[`fx_positions;.qt.qetl.job.stream.endofday.gap_transport[]]}];
    book:exec base_qty from .qpipe.job.fx_positions.positions;
    system "rm -f ",.qetl.job.stream.carry_marker_path `fx_positions;
    .qetl.tick.reset[];
    (e;book)}

.qt.qetl.job.stream.endofday.test_a_job_down_across_one_end_of_day_restarts_with_its_carried_book:{[t]
    r:.qt.qetl.job.stream.endofday.restart_after[.z.D-2];
    .qunit.assertEquals[r 1;enlist 1.2e6;"1mm carried, plus yesterday's and today's 100k - not flat"];
    .qunit.assertEquals[count r 0;0;"and nothing is reported missing"]};

.qt.qetl.job.stream.endofday.test_a_job_down_across_two_end_of_days_restarts_with_its_carried_book:{[t]
    r:.qt.qetl.job.stream.endofday.restart_after[.z.D-3];
    .qunit.assertEquals[r 1;enlist 1.3e6;"1mm carried, plus three days' 100k fills"];
    .qunit.assertEquals[count r 0;0;"and nothing is reported missing"]};

/ Restart fx_positions after the given logs; (errors; book).
.qt.qetl.job.stream.endofday.restart_flat:{[marker;seeded;through]
    .qt.qetl.job.stream.endofday.missed_logs_to[marker;seeded;through];
    .qetl.job.stream.reset `fx_positions;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qetl.job.stream.start[`fx_positions;.qt.qetl.job.stream.endofday.gap_transport[]]}];
    book:exec base_qty from .qpipe.job.fx_positions.positions;
    system "rm -f ",.qetl.job.stream.carry_marker_path `fx_positions;
    .qetl.tick.reset[];
    (e;book)}

.qt.qetl.job.stream.endofday.test_a_job_flat_at_its_last_end_of_day_catches_up_without_an_error:{[t]
    r:.qt.qetl.job.stream.endofday.restart_flat[.z.D-3;0b;.z.D];
    .qunit.assertEquals[r 1;enlist 3e5;"no snapshot anywhere: the three days' fills are the whole book"];
    .qunit.assertEquals[count r 0;0;"and nothing is reported lost (#1189)"]};

/ #2323: a missed day whose log is gone is a gap, not a completeness claim -
/ whether the first day's log carried a snapshot or the book was flat. Restart
/ fx_positions down since .z.D-3 with the .z.D-1 log removed; the errors.
.qt.qetl.job.stream.endofday.restart_with_gap:{[seeded]
    .qt.qetl.job.stream.endofday.missed_logs_to[.z.D-3;seeded;.z.D];
    system "rm -f ",1_string .qetl.tick.day_log .z.D-1;
    .qetl.job.stream.reset `fx_positions;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qetl.job.stream.start[`fx_positions;.qt.qetl.job.stream.endofday.gap_transport[]]}];
    system "rm -f ",.qetl.job.stream.carry_marker_path `fx_positions;
    .qetl.tick.reset[];
    e}

.qt.qetl.job.stream.endofday.test_a_missing_middle_log_is_reported_not_caught_up:{[t]
    e:.qt.qetl.job.stream.endofday.restart_with_gap[0b];
    gap:e where e[;2] like "no log for some of the days*";
    .qunit.assertEquals[count gap;1;"the missing day is reported"];
    .qunit.assertEquals[(first gap)[3]`missing;enlist .z.D-1;"by date"];
    .qunit.assertEquals[count e;2;"and the job is not caught up, so missed_end_of_day reports the lost state too"]};

.qt.qetl.job.stream.endofday.test_a_missing_middle_log_is_reported_after_a_restored_snapshot:{[t]
    e:.qt.qetl.job.stream.endofday.restart_with_gap[1b];
    .qunit.assertEquals[count e;1;"the first day's snapshot is restored, so only catch_up can say a later day is gone"];
    .qunit.assertEquals[e[0;3]`missing;enlist .z.D-1;"and it names the day"]};

.qt.qetl.job.stream.endofday.test_a_restart_before_the_plant_rolls_replays_each_log_once:{[t]
    / the job's clock is on .z.D but the plant is still on yesterday's log
    / flat at the marker: no snapshot at the head of the log to mask a double replay
    r:.qt.qetl.job.stream.endofday.restart_flat[.z.D-2;0b;.z.D-1];
    .qunit.assertEquals[r 1;enlist 1e5;"yesterday's one 100k fill, not applied twice (#1190)"];
    .qunit.assertEquals[count r 0;0;"and no end of day is judged missed"]};

.qt.qetl.job.stream.endofday.test_a_transport_without_earlier_days_still_reports_the_gap:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    .qetl.job.stream.reset `fx_positions;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qetl.job.stream.start[`fx_positions;(`connect`publisher`subscribe`timer#.qt.qetl.job.stream.endofday.gap_transport[]),enlist[`recovery]!enlist 0b]}];
    system "rm -f ",.qetl.job.stream.carry_marker_path `fx_positions;
    .qetl.tick.reset[];
    .qunit.assertEquals[count e;1;"the existing detection still speaks"];
    .qunit.assertEquals[exec base_qty from .qpipe.job.fx_positions.positions;enlist 1e5;"and the book is today's fill alone"]};

/ #3506: a carrying job's first start is the first marker. Without one, a job that ran its first day and was then down
/ across its first end of day restarted as if for the first time: no catch-up, no error, the day's book gone.
.qt.qetl.job.stream.endofday.test_a_job_down_across_its_first_end_of_day_catches_up_from_its_first_start:{[t]
    .qt.qetl.job.stream.endofday.missed_logs_to[.z.D-1;0b;.z.D];
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    system "rm -f ",p,"*";
    .qetl.job.stream.reset `fx_positions;
    .qetl.job.stream.start[`fx_positions;.qt.qetl.job.stream.endofday.gap_transport[]];
    first_day:(.qetl.job.stream.last_end_seen `fx_positions;exec base_qty from .qpipe.job.fx_positions.positions);
    / the plant rolls while the job is down, and logs a fill of the new day
    .qetl.tick.roll .z.D+1;
    .qetl.tick.publish[`executions;.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e5;1.1;`london;`spot]];
    .qetl.job.stream.reset `fx_positions;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qetl.job.stream.start[`fx_positions;.qt.qetl.job.stream.endofday.gap_transport[]]}];
    book:exec base_qty from .qpipe.job.fx_positions.positions;
    system "rm -f ",p,"*";
    .qetl.tick.reset[];
    .qunit.assertEquals[first_day;(.z.D-1;enlist 1e5);"the first start records the day before its first log, with that day's fill in the book"];
    .qunit.assertEquals[book;enlist 2e5;"restarted after the first end of day it was down for, it replays the day it ran: both days' fills"];
    .qunit.assertEquals[count e;0;"and nothing is reported lost"]};

/ #2310: a marker that is there but unreadable, .bak and all, is not a first
/ start - the restart says what it cannot tell, rather than replay quietly.
.qt.qetl.job.stream.endofday.test_an_unreadable_carry_marker_is_reported_not_a_first_start:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-2;
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    {[f] system "echo not-a-marker > ",f} each (p;p,".bak");
    .qunit.assertThrows[.qetl.job.stream.last_end_seen;`fx_positions;"*is unreadable (*";"the marker reads as broken, not absent"];
    .qetl.job.stream.reset `fx_positions;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {.qetl.job.stream.start[`fx_positions;.qt.qetl.job.stream.endofday.gap_transport[]]}];
    system "rm -f ",p,"*";
    .qetl.tick.reset[];
    .qunit.assertEquals[count e;1;"the restart still runs, and says once that the carried state may be missing"];
    .qunit.assertTrue[e[0;2] like "*the marker of the last end of day this job saw cannot be read*";"naming the marker as the reason"]};

/ --- the plant's day, not the job's (#1212) ---------------------------------

/ Start fx_positions after logs from `marker`, on a transport whose plant is on
/ `plant`; the errors logged, and the days catch_up asked earlier_days for.
.qt.qetl.job.stream.endofday.plant_on:{[marker;plant]
    .qt.qetl.job.stream.endofday.missed_logs marker;
    .qetl.job.stream.reset `fx_positions;
    `.qt.qetl.job.stream.endofday.asked set ();
    tr:.qt.qetl.job.stream.endofday.gap_transport[];
    tr[`plant_day]:{[p;unused] p}[plant];
    tr[`earlier_days]:{[tbls;a;b] `.qt.qetl.job.stream.endofday.asked set (a;b); ()};
    tr[`has_log]:{[dt] 0b};
    tr[`subscribe]:{[tbls;h;replay] };
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {[tr;unused] .qetl.job.stream.start[`fx_positions;tr]}[tr]];
    system "rm -f ",.qetl.job.stream.carry_marker_path `fx_positions;
    .qetl.tick.reset[];
    (e;.qt.qetl.job.stream.endofday.asked)}

.qt.qetl.job.stream.endofday.test_a_plant_a_day_ahead_of_the_job_replays_and_judges_by_the_plants_day:{[t]
    / the job's clock says the marker (yesterday) is current; the plant, a day on, says it missed a day
    r:.qt.qetl.job.stream.endofday.plant_on[.z.D-1;.z.D+1];
    .qunit.assertEquals[r 1;(.z.D;.z.D);"catch_up replays the plant's yesterday, which is the job's today"];
    .qunit.assertEquals[r[0;0;3]`missing;enlist .z.D;"catch_up names the plant's yesterday as having no log (#2323)"];
    .qunit.assertEquals[count r 0;2;"missed_end_of_day judges it against the plant's day and reports the lost state"];
    .qunit.assertEquals[r[0;1;3]`today;.z.D+1;"naming the plant's day"]};

.qt.qetl.job.stream.endofday.test_a_plant_a_day_behind_the_job_replays_nothing_and_reports_nothing:{[t]
    / the job's clock would call the marker two days stale; the plant, a day back, has seen it through yesterday
    r:.qt.qetl.job.stream.endofday.plant_on[.z.D-2;.z.D-1];
    / the day it is on is not a missed one, but fx_positions' memory (1 day) still replays the plant's yesterday
    .qunit.assertEquals[r 1;(.z.D-2;.z.D-2);"no missed day is the plant's to replay: only the memory day"];
    .qunit.assertEquals[count r 0;0;"and nothing is judged missed"]};

/ X1: a fill delivered again after midnight is dropped after a restart too, though its first delivery was
/ in yesterday's log: the job replays `memory` days of earlier log, so what it dedups against survives.
.qt.qetl.job.stream.endofday.test_a_fill_redelivered_after_midnight_is_dropped_after_a_restart:{[t]
    f:{[tm] update time:tm, source_time:tm, fill_id:enlist `F1 from .qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]};
    f1:f 2026.09.18D23:59:59;
    f2:f 2026.09.19D00:00:01;
    .qt.qetl.job.stream.endofday.record[`fx_positions];
    h:.qetl.job.stream.handler `fx_positions;
    h[`executions;f1];
    .qetl.job.stream.snapshot `fx_positions;
    snap:update time:2026.09.19D00:00:00 from .qt.qetl.job.stream.endofday.sent_on[`fx_position_open];
    .qetl.job.stream.reset `fx_positions;
    p:.qetl.job.stream.carry_marker_path `fx_positions;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist 2026.09.18)];
    tr:`plant_day`earlier_days!({[unused] 2026.09.19};{[m;tbls;a;b] m}[enlist (`executions;f1)]);
    .qetl.job.stream.replaying:1b;
    .qetl.job.stream.catch_up[`fx_positions;tr;`executions`fx_position_open;h];
    h[`fx_position_open;snap];
    h[`executions;f2];
    .qetl.job.stream.replaying:0b;
    .qetl.job.stream.replayed `fx_positions;
    system "rm -f ",p,"*";
    .qunit.assertEquals[exec base_qty from .qpipe.job.fx_positions.positions;enlist 1e6;"the redelivered fill is not netted twice"]};

/ X2: the same for posbook, whose book would double rather than hold.
.qt.qetl.job.stream.endofday.test_posbook_drops_a_fill_redelivered_after_midnight_after_a_restart:{[t]
    f:{[tm] update time:tm, source_time:tm, fill_id:enlist `F1 from .qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]};
    f1:f 2026.09.18D23:59:59;
    f2:f 2026.09.19D00:00:01;
    .qt.qetl.job.stream.endofday.record[`posbook];
    h:.qetl.job.stream.handler `posbook;
    h[`executions;f1];
    .qetl.job.stream.snapshot `posbook;
    snap:update time:2026.09.19D00:00:00 from .qt.qetl.job.stream.endofday.sent_on[`position_open];
    .qetl.job.stream.reset `posbook;
    p:.qetl.job.stream.carry_marker_path `posbook;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist 2026.09.18)];
    tr:`plant_day`earlier_days!({[unused] 2026.09.19};{[m;tbls;a;b] m}[enlist (`executions;f1)]);
    .qetl.job.stream.replaying:1b;
    .qetl.job.stream.catch_up[`posbook;tr;`executions`position_open;h];
    h[`position_open;snap];
    h[`executions;f2];
    .qetl.job.stream.replaying:0b;
    .qetl.job.stream.replayed `posbook;
    system "rm -f ",p,"*";
    .qunit.assertEquals[exec qty from .qpipe.job.posbook.book;enlist 1e6;"the redelivered fill is not netted twice"]};

/ Catch posbook up from a marker of `marker` to plant day 2026.09.19 over day logs of (day; (table; rows)).
.qt.qetl.job.stream.endofday.posbook_caught_up:{[marker;logs]
    h:.qetl.job.stream.handler `posbook;
    p:.qetl.job.stream.carry_marker_path `posbook;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist marker)];
    tr:`plant_day`earlier_days!({[unused] 2026.09.19};{[l;tbls;a;b] l[;1] where l[;0] within (a;b)}[logs]);
    .qetl.job.stream.replaying:1b;
    .qetl.job.stream.catch_up[`posbook;tr;`executions`position_open;h];
    .qetl.job.stream.replaying:0b;
    .qetl.job.stream.replayed `posbook;
    system "rm -f ",p,"*";
    h}

/ Down across an end of day: memory counted back from the plant's day replayed only the missed day, so a fill
/ redelivered on it, first delivered the day before, was netted twice.
.qt.qetl.job.stream.endofday.test_memory_counts_back_from_the_first_day_caught_up:{[t]
    f:{[tm] update time:tm, source_time:tm, fill_id:enlist `F1 from .qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot]};
    f1:f 2026.09.17D23:59:59;
    .qt.qetl.job.stream.endofday.record[`posbook];
    (.qetl.job.stream.handler `posbook)[`executions;f1];
    .qetl.job.stream.snapshot `posbook;
    snap:update time:2026.09.18D00:00:00 from .qt.qetl.job.stream.endofday.sent_on[`position_open];
    .qetl.job.stream.reset `posbook;
    .qt.qetl.job.stream.endofday.posbook_caught_up[2026.09.17;((2026.09.17;(`executions;f1));(2026.09.18;(`position_open;snap));(2026.09.18;(`executions;f f1[`time]+0D00:00:02)))];
    .qunit.assertEquals[exec qty from .qpipe.job.posbook.book;enlist 1e6;"the redelivered fill is not netted twice"]};

/ A first start (marker: the day before) replays yesterday for memory only: the book starts flat today.
.qt.qetl.job.stream.endofday.test_a_first_start_does_not_net_yesterday_into_the_book:{[t]
    f1:update time:2026.09.18D10:00, source_time:2026.09.18D10:00, fill_id:enlist `F1 from .qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot];
    .qt.qetl.job.stream.endofday.record[`posbook];
    .qetl.job.stream.reset `posbook;
    h:.qt.qetl.job.stream.endofday.posbook_caught_up[2026.09.18;enlist (2026.09.18;(`executions;f1))];
    .qunit.assertEquals[count .qpipe.job.posbook.book;0;"yesterday's fill is not in today's book"];
    h[`executions;update time:2026.09.19D09:00 from f1];
    .qunit.assertEquals[count .qpipe.job.posbook.book;0;"but it is remembered: its redelivery is dropped"]};

/ --- the recovery contract (#1220) -----------------------------------------

/ Start fx_positions on gap_transport[] with `tr` altering it; the errors logged.
.qt.qetl.job.stream.endofday.start_with:{[alter]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-2;
    .qetl.job.stream.reset `fx_positions;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {[alter;unused] .qetl.job.stream.start[`fx_positions;alter .qt.qetl.job.stream.endofday.gap_transport[]]}[alter]];
    system "rm -f ",.qetl.job.stream.carry_marker_path `fx_positions;
    .qetl.tick.reset[];
    e}

.qt.qetl.job.stream.endofday.test_a_carrying_transport_with_all_three_recovery_keys_starts_quietly:{[t]
    .qunit.assertEquals[count .qt.qetl.job.stream.endofday.start_with[::];0;"all of earlier_days, plant_day and has_log: nothing to say"]};

.qt.qetl.job.stream.endofday.test_a_carrying_transport_with_some_recovery_keys_is_refused_by_name:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-2;
    .qetl.job.stream.reset `fx_positions;
    tr:`earlier_days`plant_day _ .qt.qetl.job.stream.endofday.gap_transport[];
    .qunit.assertThrows[.qetl.job.stream.start[`fx_positions;];tr;"start: the transport for fx_positions has some recovery keys but not all - missing earlier_days, plant_day";"half a recovery contract"];
    .qetl.job.stream.reset `fx_positions;
    system "rm -f ",.qetl.job.stream.carry_marker_path `fx_positions;
    .qetl.tick.reset[]};

.qt.qetl.job.stream.endofday.test_a_carrying_transport_with_no_recovery_keys_logs_an_error_naming_the_job:{[t]
    e:.qt.qetl.job.stream.endofday.start_with {[tr] `earlier_days`plant_day`has_log _ tr};
    errs:e where `fx_positions=e[;3]@\:`job;
    .qunit.assertEquals[1<=count errs;1b;"an ERROR, not a WARN"];
    .qunit.assertEquals[any errs[;2] like "*restart across an end of day will lose the state this job carries*";1b;"saying what is lost"]};

.qt.qetl.job.stream.endofday.test_a_transport_that_declares_recovery_off_is_quiet:{[t]
    e:.qt.qetl.job.stream.endofday.start_with {[tr] (`earlier_days`plant_day`has_log _ tr),enlist[`recovery]!enlist 0b};
    .qunit.assertEquals[any e[;2] like "*restart across an end of day*";0b;"declared, so not an error"]};

/ #3102 item 53: recording appends in place, and the entry keeps its shape across batches.
.qt.qetl.job.stream.endofday.test_recording_batches_keeps_each_in_order_and_counts_rows:{[t]
    .qt.qetl.job.stream.endofday.capped2[0b];
    .qetl.job.stream.carry_log:(enlist `eod_cap2) _ .qetl.job.stream.carry_log;
    {.qetl.job.stream.record[`eod_cap2;`eodx_t;([] time:enlist 2026.01.01D00:00:00+x; v:enlist 1f*x);()]} each 0 1;
    r:.qetl.job.stream.carry_log`eod_cap2;
    .qetl.job.stream.carry_log:(enlist `eod_cap2) _ .qetl.job.stream.carry_log;
    .qunit.assertEquals[r 0;`recording;"still recording"];
    .qunit.assertEquals[r 1;2;"rows are counted"];
    .qunit.assertEquals[raze {(x 1)`v} each r 2;0 1f;"batches are kept, in arrival order"];
    .qunit.assertEquals[r 3;0Np;"and nothing was dropped, so no latest"]};

/ --- what a catch-up reads, and what it cannot (#3153) ---------------------

/ #3153 STREAM-8: a plant that cannot say which day it is on used to be given the
/ host's .z.D, which east of the plant's roll zone is its tomorrow: today's log was
/ replayed as a missed day and then again. A null day replays nothing and says so.
.qt.qetl.job.stream.endofday.test_a_plant_that_cannot_say_its_day_replays_nothing_and_says_so:{[t]
    r:.qt.qetl.job.stream.endofday.plant_on[.z.D-3;0Nd];
    .qunit.assertEquals[r 1;();"no earlier day is guessed at"];
    .qunit.assertTrue[r[0;0;2] like "the plant cannot say which day it is on*";"catch_up says why it replayed nothing"];
    .qunit.assertTrue[r[0;1;2] like "*the plant cannot say which day it is on*";"and missed_end_of_day that the state may be missing"]};

/ #3153 STREAM-11: a missed day's log that could not be read was swallowed - the
/ catch-up replayed nothing, called the job caught up, and nothing reported the loss.
.qt.qetl.job.stream.endofday.test_a_missed_days_log_that_cannot_be_read_is_reported_lost:{[t]
    .qt.qetl.job.stream.endofday.missed_logs .z.D-3;
    .qetl.job.stream.reset `fx_positions;
    tr:.qt.qetl.job.stream.endofday.gap_transport[];
    tr[`earlier_days]:{[tbls;a;b] '"replay: the log's messages do not fit its recorded schema"};
    tr[`has_log]:{[dt] 1b};
    tr[`subscribe]:{[tbls;h;replay] };
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {[tr;unused] .qetl.job.stream.start[`fx_positions;tr]}[tr]];
    system "rm -f ",.qetl.job.stream.carry_marker_path `fx_positions;
    .qetl.tick.reset[];
    .qunit.assertEquals[count e;2;"the unread days, and the state they leave missing"];
    .qunit.assertTrue[e[0;2] like "the logs of the days it was down across could not be read*";"catch_up names the failure"];
    .qunit.assertTrue[(e[0;3]`error) like "*do not fit its recorded schema*";"with the reason"];
    .qunit.assertTrue[e[1;2] like "replayed with no carried snapshot*";"and the job is not called caught up"]};

/ #3153 STREAM-13: a catch-up read every table the job subscribes to, so posbook
/ loaded every missed day of market_data into memory - which never changes its book.
.qt.qetl.job.stream.endofday.test_posbook_catches_up_only_the_tables_its_book_folds:{[t]
    p:.qetl.job.stream.carry_marker_path `posbook;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist .z.D-3)];
    `.qt.qetl.job.stream.endofday.asked set ();
    tr:`plant_day`earlier_days!({[unused] .z.D};{[tbls;a;b] `.qt.qetl.job.stream.endofday.asked set tbls; ()});
    .qetl.job.stream.catch_up[`posbook;tr;.qetl.job.stream.subscriptions `posbook;{[t;x]}];
    system "rm -f ",p,"*";
    .qetl.job.stream.reset `posbook;
    .qunit.assertEquals[asc .qt.qetl.job.stream.endofday.asked;`executions`position_open;"its fills and its snapshot, not market_data"]};

/ #3153 STREAM-7: every replayed batch of every table counted against the carry's
/ recording cap, so an hour of market_data ahead of the snapshot filled it and the
/ fills logged before the snapshot were lost from the restored book.
.qt.qetl.job.stream.endofday.test_market_data_does_not_spend_posbooks_carry_cap:{[t]
    .qt.qetl.job.stream.endofday.record[`posbook];
    f:.qt.qetl.job.stream.endofday.fill[`EURUSD;1;1e6;1.1;`london;`spot];
    m:.qetl.plant.shape `market_data;
    n:1+.qetl.job.stream.carry_cap `posbook;
    books:flip (cols m)!{[n;x] $[0h=type x; n#enlist `float$(); n#first x]}[n] each value flip m;
    books:update time:.qt.qetl.job.stream.endofday.t1, sym:`EURUSD, venue:`LP, market:`fx, source_time:.qt.qetl.job.stream.endofday.t1, clock:`receipt from books;
    snap:([] time:enlist .qt.qetl.job.stream.endofday.t1+0D00:00:01; sym:enlist `GBPUSD; qty:enlist 5e5; avg_price:enlist 1.3; realized_pnl:enlist 0f; carried_to:enlist .qt.qetl.job.stream.endofday.t1-1D);
    `.qpipe.job.posbook.book set 1!.qpipe.job.posbook.position_book;
    e:.qt.qetl.job.stream.endofday.errors[.qt.support.captured_log[0b] {[f;books;snap;unused]
        .qt.qetl.job.stream.endofday.replay[`posbook;((`executions;f);(`market_data;books);(`position_open;snap))]}[f;books;snap]];
    .qunit.assertEquals[count e;0;"the cap is not hit"];
    .qunit.assertEquals[exec sym!qty from .qpipe.job.posbook.book;`GBPUSD`EURUSD!5e5 1e6;"the fill logged ahead of the snapshot is in the restored book"]};

/ A carry's inputs must be tables the job subscribes to.
.qt.qetl.job.stream.endofday.test_a_carry_naming_inputs_it_does_not_subscribe_to_is_refused:{[t]
    `.qpipe.job.eod_inputs.book set ([] sym:`symbol$(); qty:`float$());
    d:`procname`subscribe_to`outputs`on_batch`replay`carry`state!(`eod_inputs1;enlist `executions;enlist `position_open;{[t;x]};1b;
        `state`table`inputs!(`book;`position_open;enlist `market_data);enlist `book);
    .qunit.assertThrows[.qetl.job.stream.define[`eod_inputs;];d;
        "*eod_inputs's carry's inputs names market_data, which the job does not subscribe to*";"refused where it is declared"]};

/ A carry's keep must be a function of the state's rows (#3429).
.qt.qetl.job.stream.endofday.test_a_carry_whose_keep_is_not_a_function_is_refused:{[t]
    `.qpipe.job.eod_keep.book set ([] sym:`symbol$(); qty:`float$());
    d:`procname`subscribe_to`outputs`on_batch`replay`carry`state!(`eod_keep1;enlist `executions;enlist `position_open;{[t;x]};1b;
        `state`table`keep!(`book;`position_open;`flat);enlist `book);
    .qunit.assertThrows[.qetl.job.stream.define[`eod_keep;];d;
        "*eod_keep's carry's keep must be a function of the state's rows, returning the rows a snapshot carries*";"refused where it is declared"]};
