/ test_stream_older_log.q - a job that reads the log of a day an earlier release wrote: the rows come in that release's
/ types, and are folded into state beside today's (.qetl.job.stream.as_declared, stream_replay_guard.q).

.qt.qetl.job.stream.older_log.beforeNamespace_isolate_status:{[] setenv[`UQF_STATUS_DIR;"build/test-status-stream-older-log"];}

/ Executions as they were logged: `ids` under fill_id, at `at`.
.qt.qetl.job.stream.older_log.fills:{[at;ids]
    n:count ids; s:.qetl.plant.shape `executions;
    given:`time`venue`sym`side`price`size`fill_id!(n#at;n#`sim;n#`EURUSD;n#1;n#1.1;n#1e6;ids);
    flip (cols s)!{[s;given;n;c] $[c in key given; given c; 0h=type s c; n#enlist ""; n#first 0#s c]}[s;given;n] each cols s}

/ A transport whose plant is on 2026.12.02 with an empty log, and whose log of the day before is `msgs`. The handler start
/ gives it stays in `.qt.qetl.job.stream.older_log.live`.
.qt.qetl.job.stream.older_log.transport:{[msgs]
    `connect`publisher`subscribe`timer`earlier_days`plant_day`has_log`plant_roll!(
        {[] };
        {[unused] {[t;x] count x}};
        {[tbls;h;replay] `.qt.qetl.job.stream.older_log.live set h;};
        {[n;p;f] };
        {[msgs;tbls;a;b] msgs where msgs[;0] in tbls}[msgs];
        {[] 2026.12.02};
        {[d] 1b};
        {[] 2026.12.02D00:00:00})}

/ `job` started on the day after an upgrade that made fill ids strings, and given a fill of yesterday again and two new ones.
/ @return its error ("" none), the ids it has applied, and the quantity it holds
.qt.qetl.job.stream.older_log.after_an_upgrade:{[job]
    d:.qetl.job.stream.def job;
    kept:{[ns;v] (n;get n:` sv ns,v)}[d`ns] each `applied,(d`carry)`state;
    path:.qetl.job.stream.carry_marker_path;
    / a marker of its own: the job last saw the end of 2026.12.01
    .qetl.job.stream.carry_marker_path:{[j] (.qetl.job.bounded.state.lock_dir[]),"/older_log_",string j};
    .qetl.job.bounded.state.durable_set[.qetl.job.stream.carry_marker_path job;([] last_end_of_day:enlist 2026.12.01)];
    {[k] (k 0) set 0#k 1} each kept;
    r:@[{[job]
        old:.qt.qetl.job.stream.older_log.fills[2026.12.01D10:00:00;`f1`f2];
        .qetl.job.stream.start[job;.qt.qetl.job.stream.older_log.transport enlist (`executions;old)];
        .qt.qetl.job.stream.older_log.live[`executions;.qt.qetl.job.stream.older_log.fills[2026.12.02D09:00:00;("f2";"f3")]];
        / and from a plant that still runs the older release
        .qt.qetl.job.stream.older_log.live[`executions;.qt.qetl.job.stream.older_log.fills[2026.12.02D09:01:00;`f3`f4]];
        ""};job;{x}];
    ids:(0!get kept[0;0])`fill_id; book:0!get kept[1;0];
    {[k] (k 0) set k 1} each kept;
    .qetl.job.stream.carry_marker_path:path;
    .qetl.job.stream.running:.qetl.job.stream.running except job;
    (r;ids iasc `$ids;sum book $[`qty in cols book; `qty; `base_qty])}

/ Yesterday's log has the ids as symbols: the ledger became a symbol column, and EVERY batch of the new day was refused
/ with a bare 'type. Positions stayed at yesterday's.
.qt.qetl.job.stream.older_log.test_ids_an_earlier_release_logged_as_symbols_are_known_as_strings:{[t]
    want:("";("f1";"f2";"f3";"f4");2e6);
    .qunit.assertEquals[.qt.qetl.job.stream.older_log.after_an_upgrade `fx_positions;want;"fx_positions: the new fills netted, yesterday's known"];
    .qunit.assertEquals[.qt.qetl.job.stream.older_log.after_an_upgrade `posbook;want;"posbook: the same"]};

.qt.qetl.job.stream.older_log.test_rows_of_a_type_that_cannot_be_read_are_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.job.stream.as_declared[`executions;];([] side:`buy`sell);
        "*executions was logged under other types than the plant declares now (side is type 11, declared 7)*";"a side that was a symbol"]};

.qt.qetl.job.stream.older_log.test_rows_that_fit_are_left_as_they_were_logged:{[t]
    x:([] size:1 2; note:("a";"b"));
    .qunit.assertEquals[.qetl.job.stream.as_declared[`executions;x];x;"a number of another width, and a column the table does not have"];
    x:([] side:enlist `buy);
    .qunit.assertEquals[.qetl.job.stream.as_declared[`no_such_table;x];x;"a table the plant does not carry"];
    .qunit.assertEquals[.qetl.job.stream.as_declared[`executions;(1 2;3 4)];(1 2;3 4);"a list of columns"]};
