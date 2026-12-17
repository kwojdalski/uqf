/ stream_serial.q - one unit of work of a streaming job at a time (#3506).
/ .
/ WHY. A job publishes with a SYNCHRONOUS call on the handle it is also
/ subscribed on (.qtorq.send_batch, run_stream.q's remote transport): q runs
/ every message already queued on a handle INSIDE that call, so the plant's next
/ batch ran the job's on_batch while the previous batch's - or a timer's - was
/ half done. A handler that reads its state, publishes, then writes state back
/ (bars evicting by a positional mask, flow_segment_live recording a trade,
/ cross_arbitrage setting its active pairs) overwrote or mis-evicted what the
/ nested batch had just done: rows lost with no log line. Every such site had
/ the same fault, so the fix is here, once: a batch that arrives while the job
/ is in the middle of a unit is DEFERRED and run, in arrival order, when the
/ unit ends. Nothing a job writes after publishing can then be stale.
/ .
/ The unit is the job's own handler, timer tick and end of day; a batch for
/ ANOTHER job is never held, so a chain of jobs sharing one process (a local
/ plant) still delivers synchronously.

\d .

/ The jobs in the middle of a unit.
.qetl.job.stream.serial.busy:`symbol$()

/ Work deferred while its job was busy, in arrival order: each one (job; function; arguments).
.qetl.job.stream.serial.queue:()

/ The job whose very next run is a call from inside its own unit (the once wrapper's handler call), not a
/ message that arrived during it: that one is run in place, within the unit already open.
.qetl.job.stream.serial.pass:`

/ The last failures of deferred calls, newest last: (job; error). A deferred call has no caller to receive its
/ error; the job's own guard (guarded, timed) has already logged it and counted it in .qetl.stream_health, as for a
/ call that was never deferred, and this keeps it where a test or an operator can read it. This file calls nothing of
/ the framework, so none of it can be pulled into a dependency cycle through here.
.qetl.job.stream.serial.failures:()

/ The jobs whose queue is being drained, so only the outermost call drains.
.qetl.job.stream.serial.draining:`symbol$()

/ Hold work for when its job is idle.
/ @param job the job's name
/ @param f the function to call later, with `args`
/ @param args the arguments, a list
/ @return () always
/ @eg .qetl.job.stream.serial.defer[`eg_job;{x};enlist 1]  / ()
.qetl.job.stream.serial.defer:{[job;f;args]
    .qetl.job.stream.serial.queue,:enlist (job;f;args);
    ()}

/ Call f on args as the job's one unit of work now. When the job is already in
/ a unit - the call arrived inside a publish - nothing runs: it is deferred, and
/ called, in order, when the outermost unit ends. A failure of the unit itself
/ is raised to the caller as it would be without this; a failure of a deferred
/ call is logged (it has no caller left to receive it).
/ @param job the job's name
/ @param f the function
/ @param args its arguments, a list
/ @return f's result, () when it was deferred
/ @throws whatever f throws, once the deferred work has been run
/ @eg .qetl.job.stream.serial.run[`eg_job;{x+1};enlist 1]  / 2
.qetl.job.stream.serial.run:{[job;f;args]
    if[job=.qetl.job.stream.serial.pass; .qetl.job.stream.serial.pass:`; :f . args];
    if[job in .qetl.job.stream.serial.busy; :.qetl.job.stream.serial.defer[job;f;args]];
    .qetl.job.stream.serial.busy,:job;
    r:.[{[f;a] (1b;f . a)};(f;args);{(0b;x)}];
    .qetl.job.stream.serial.busy:.qetl.job.stream.serial.busy except job;
    .qetl.job.stream.serial.drain job;
    if[not first r; 'last r];
    last r}

/ Call f, which is itself a wrapped handler, from inside the unit the job already has open - the once wrapper
/ counting a batch around the handler - so the handler runs in place instead of deferring itself.
/ @param job the job's name
/ @param f the wrapped handler
/ @param args its arguments, a list
/ @return f's result
/ @throws whatever f throws
/ @eg .qetl.job.stream.serial.within[`eg_job;{x};enlist 1]  / 1
.qetl.job.stream.serial.within:{[job;f;args]
    .qetl.job.stream.serial.pass:job;
    r:.[{[f;a] (1b;f . a)};(f;args);{(0b;x)}];
    .qetl.job.stream.serial.pass:`;
    if[not first r; 'last r];
    last r}

/ Run what was deferred for a job, oldest first, until none is left. Work that
/ arrives while a deferred call runs joins the end of the queue.
/ @param job the job's name
/ @return the number of deferred calls run
/ @private
.qetl.job.stream.serial.drain:{[job]
    if[job in .qetl.job.stream.serial.draining; :0];
    .qetl.job.stream.serial.draining,:job;
    n:0;
    while[count i:where job=first each .qetl.job.stream.serial.queue;
        w:.qetl.job.stream.serial.queue first i;
        .qetl.job.stream.serial.queue:.qetl.job.stream.serial.queue (til count .qetl.job.stream.serial.queue) except first i;
        n+:1;
        / a deferred call is a unit too: busy, so a batch arriving inside its publish is deferred, not nested
        .qetl.job.stream.serial.busy,:job;
        r:.[{[f;a] f . a; (1b;::)};w 1 2;{(0b;x)}];
        .qetl.job.stream.serial.busy:.qetl.job.stream.serial.busy except job;
        if[not first r; .qetl.job.stream.serial.failures:-100 sublist .qetl.job.stream.serial.failures,enlist (job;last r)]];
    .qetl.job.stream.serial.draining:.qetl.job.stream.serial.draining except job;
    n}

/ A handler of (table; rows) that runs as the job's one unit of work.
/ @param job the job's name
/ @param h the handler, a function of (table; rows)
/ @return a function of (table; rows)
/ @eg .qetl.job.stream.serial.wrap[`eg_job;{[t;x] x}][`t;1]  / 1
.qetl.job.stream.serial.wrap:{[job;h] {[job;h;t;x] .qetl.job.stream.serial.run[job;h;(t;x)]}[job;h]}

/ A timer's function of one argument (the tick) that runs as the job's one unit of work.
/ @param job the job's name
/ @param f the function, of the tick
/ @return a function of the tick
/ @eg .qetl.job.stream.serial.wrap_tick[`eg_job;{x}][5]  / 5
.qetl.job.stream.serial.wrap_tick:{[job;f] {[job;f;tick] .qetl.job.stream.serial.run[job;f;enlist tick]}[job;f]}

\d .
