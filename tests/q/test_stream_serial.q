/ test_stream_serial.q - a streaming job does one unit of work at a time (#3506).
/ .
/ A job publishes with a synchronous call on the handle it is subscribed on, and q
/ runs the messages queued on that handle inside the call. The fake plant here
/ does the same: its publisher delivers a batch to the job's handler while the
/ job is still inside the publish. What is measured is what the job holds
/ afterwards, never the order of calls alone.

.qt.qetl.stream_serial.beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.qt.qetl.stream_serial]}
.qt.qetl.stream_serial.afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.qt.qetl.stream_serial]}

.qt.qetl.stream_serial.t0:2026.10.09D10:00:00

/ The handler start gave the subscription, the batches the plant will deliver inside the next publish, and the events seen.
.qt.qetl.stream_serial.handler:{[t;x] }
.qt.qetl.stream_serial.inflight:()
.qt.qetl.stream_serial.events:()
.qt.qetl.stream_serial.timer:{[tick] }

/ A transport whose publisher lets the queued batches in, as a synchronous call does.
.qt.qetl.stream_serial.transport:{[]
    `connect`publisher`subscribe`timer`recovery`subscribed!(
        {[] };
        {[unused] {[t;x]
            q:.qt.qetl.stream_serial.inflight;
            `.qt.qetl.stream_serial.inflight set ();
            {[m] .qt.qetl.stream_serial.handler . m} each q;
            count first x}};
        {[tbls;h;replay] `.qt.qetl.stream_serial.handler set h;};
        {[n;p;f] if[n=`ser_b; `.qt.qetl.stream_serial.timer set f]};
        0b;
        {[] 1b})}

.qt.qetl.stream_serial.fill:{[tm;s;sz] ([] time:enlist tm; source_time:enlist tm; sym:enlist s; venue:enlist `fx; fill_id:enlist ""; size:enlist sz; price:enlist 1.1)}

/ A bars job over the real exec_bars: a window closes ten seconds after its end.
.qt.qetl.stream_serial.bars:{
    if[not `ser_b in .qetl.job.stream.bars.defined[];
        .qetl.job.stream.at_bars[`ser_b;`procname`events`event_time`transform`outputs`width`lateness`period!(
            `ser_b1;`bt_fills;`source_time;`exec_bars;enlist `bt_bar;0D00:00:01;0D00:00:00.500;0D00:00:01)]];
    .qetl.job.stream.reset `ser_b;
    `.qt.qetl.stream_serial.published set ();
    (` sv (.qetl.job.stream.namespace `ser_b),`now) set {[] .qt.qetl.stream_serial.t0+0D00:00:10};
    `.qt.qetl.stream_serial.inflight set ();
    .qetl.job.stream.start[`ser_b;.qt.qetl.stream_serial.transport[]]}

.qt.qetl.stream_serial.published:()

/ M03: bars closing three windows; a batch for a fourth, still-open window arrives inside the publish.
/ Evicting by the positions chosen before the publish dropped it - one row of the second batch lost
/ with no log line.
.qt.qetl.stream_serial.test_a_batch_let_in_by_a_publish_is_not_evicted_with_the_windows_it_interrupted:{[t]
    .qt.qetl.stream_serial.bars[];
    t0:.qt.qetl.stream_serial.t0;
    pend:(` sv (.qetl.job.stream.namespace `ser_b),`pending);
    .qt.qetl.stream_serial.handler[`bt_fills;.qt.qetl.stream_serial.fill[t0+0D00:00:01;`EURUSD;1f]];
    .qt.qetl.stream_serial.handler[`bt_fills;.qt.qetl.stream_serial.fill[t0+0D00:00:02;`GBPUSD;2f]];
    / the plant has this one queued on the handle: its window (t0+9s) is still open at the job's clock
    `.qt.qetl.stream_serial.inflight set enlist (`bt_fills;.qt.qetl.stream_serial.fill[t0+0D00:00:09.100;`USDJPY;3f]);
    .qt.qetl.stream_serial.timer 0;
    .qunit.assertEquals[asc exec sym from get pend;enlist `USDJPY;"the batch that arrived inside the publish is still pending for its window"];
    .qunit.assertEquals[count .qt.qetl.stream_serial.inflight;0;"and was delivered"]};

/ E4: a downstream job's batch withheld inside this job's publish (a local plant delivers it synchronously) is not
/ this job's: its closed windows are still evicted, not held for a republish.
.qt.qetl.stream_serial.test_another_jobs_withheld_batch_inside_the_publish_does_not_hold_the_bars:{[t]
    .qt.qetl.stream_serial.bars[];
    t0:.qt.qetl.stream_serial.t0;
    pend:(` sv (.qetl.job.stream.namespace `ser_b),`pending);
    (` sv (.qetl.job.stream.namespace `ser_b),`publish) set {[t;x] .qetl.metrics.inc[`ser_downstream;`withheld_batches;1]; count x};
    .qt.qetl.stream_serial.handler[`bt_fills;.qt.qetl.stream_serial.fill[t0+0D00:00:01;`EURUSD;1f]];
    .qt.qetl.stream_serial.timer 0;
    .qunit.assertEquals[count get pend;0;"the closed window was evicted: nothing of this job's was withheld"]};

/ Whatever a unit does, a batch that arrived in it runs after it, in arrival order, and its own error reaches its caller.
.qt.qetl.stream_serial.test_deferred_units_run_after_the_open_one_in_arrival_order:{[t]
    `.qt.qetl.stream_serial.events set ();
    f:{[tag;n] `.qt.qetl.stream_serial.events set .qt.qetl.stream_serial.events,enlist (tag;`begin);
        if[n>0; .qetl.job.stream.serial.run[`ser_x;.qt.qetl.stream_serial.f2;(`b;0)]; .qetl.job.stream.serial.run[`ser_x;.qt.qetl.stream_serial.f2;(`c;0)]];
        `.qt.qetl.stream_serial.events set .qt.qetl.stream_serial.events,enlist (tag;`end); tag};
    `.qt.qetl.stream_serial.f2 set f;
    r:.qetl.job.stream.serial.run[`ser_x;f;(`a;1)];
    .qunit.assertEquals[r;`a;"the unit's own result is returned"];
    .qunit.assertEquals[.qt.qetl.stream_serial.events;((`a;`begin);(`a;`end);(`b;`begin);(`b;`end);(`c;`begin);(`c;`end));
        "a unit that arrives inside another waits for it, and the next after it"];
    .qunit.assertEquals[.qetl.job.stream.serial.busy;`symbol$();"nothing is left busy"]};

/ E3: a deferred unit is a unit of work too: a batch arriving inside ITS publish waits for it, never nests in it.
.qt.qetl.stream_serial.test_a_batch_arriving_inside_a_deferred_unit_waits_for_it:{[t]
    `.qt.qetl.stream_serial.events set ();
    f:{[tag;n]
        `.qt.qetl.stream_serial.events set .qt.qetl.stream_serial.events,enlist (tag;`begin);
        if[tag=`a; .qetl.job.stream.serial.run[`ser_x;.qt.qetl.stream_serial.f2;(`b;1)]];
        if[tag=`b; .qetl.job.stream.serial.run[`ser_x;.qt.qetl.stream_serial.f2;(`c;0)]];
        `.qt.qetl.stream_serial.events set .qt.qetl.stream_serial.events,enlist (tag;`end); tag};
    `.qt.qetl.stream_serial.f2 set f;
    .qetl.job.stream.serial.run[`ser_x;f;(`a;0)];
    .qunit.assertEquals[.qt.qetl.stream_serial.events;((`a;`begin);(`a;`end);(`b;`begin);(`b;`end);(`c;`begin);(`c;`end));
        "c, which arrived inside the deferred b, ran after b ended"]};

.qt.qetl.stream_serial.test_a_failing_unit_frees_the_job_and_still_runs_what_waited:{[t]
    `.qt.qetl.stream_serial.events set ();
    f:{[n] .qetl.job.stream.serial.run[`ser_x;{[n] `.qt.qetl.stream_serial.events set enlist `ran;};enlist 0]; 'boom};
    .qunit.assertThrows[.qetl.job.stream.serial.run[`ser_x;f;];enlist 1;"boom";"the unit's error reaches its caller"];
    .qunit.assertEquals[.qt.qetl.stream_serial.events;enlist `ran;"the batch that waited ran"];
    .qunit.assertEquals[.qetl.job.stream.serial.busy;`symbol$();"and the job is not left busy"]};

/ A deferred unit has no caller to take its error: it is kept, and the units behind it still run.
.qt.qetl.stream_serial.test_a_deferred_unit_that_fails_is_kept_and_the_next_still_runs:{[t]
    `.qt.qetl.stream_serial.events set ();
    `.qetl.job.stream.serial.failures set ();
    f:{[n] .qetl.job.stream.serial.run[`ser_x;{[n] 'bad};enlist 0]; .qetl.job.stream.serial.run[`ser_x;{[n] `.qt.qetl.stream_serial.events set enlist `next;};enlist 0]};
    .qetl.job.stream.serial.run[`ser_x;f;enlist 1];
    .qunit.assertEquals[.qetl.job.stream.serial.failures;enlist (`ser_x;"bad");"the failure of the deferred unit is kept with its job"];
    .qunit.assertEquals[.qt.qetl.stream_serial.events;enlist `next;"and the one behind it ran"]};
