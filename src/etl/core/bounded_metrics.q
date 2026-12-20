/ bounded_metrics.q - a bounded run's progress as job_metrics rows (.qetl.job.bounded.metrics, #3602, closes #3586).
/ .
/ The status file holds the LATEST progress of one run, on the host the run is on. These counters publish the same
/ numbers through .qetl.metrics, so a plant query can see every run over time - and a worker that died shows a
/ `last_beat` that only ages. Called by bounded_worker.q after each window and at the run's end; the sink is
/ torq_backfill.q's and is unset without a tickerplant, in which case nothing is published and the status file
/ stays the contract. Nothing here reads bounded_worker.q: it is handed the progress dict, so no import cycle.

\d .

/ What the last publish of each worker's run counted, worker -> counts, so each publish adds only the difference.
.qetl.job.bounded.metrics.seen:()!()

/ The counters a run's progress dict carries, one metric each of the same name.
.qetl.job.bounded.metrics.counters:`windows_completed`windows_failed`rows_fetched`rows_published

/ Per worker, when its last publish was and its longest window so far, as (timestamp; timespan): a window is the time between two
/ publishes, the first measured from the process's start, which a backfill process shares with its run.
.qetl.job.bounded.metrics.windows:()!()

/ The seconds without a beat that read a run as stalled: 3 times its longest window so far, and at least ten minutes.
/ @param worker the worker's name
/ @return seconds, a float
/ @eg .qetl.job.bounded.metrics.stale_after[`eg_worker]  ->  600f
.qetl.job.bounded.metrics.stale_after:{[worker]
    now:.z.p;
    w:$[worker in key .qetl.job.bounded.metrics.windows; .qetl.job.bounded.metrics.windows worker; (`timestamp$.qetl.metrics.run_id;0D)];
    `.qetl.job.bounded.metrics.windows set .qetl.job.bounded.metrics.windows,enlist[worker]!enlist (now;w[1]|now-w 0);
    600f|3*(`long$last .qetl.job.bounded.metrics.windows worker)%1000000000}

/ Add what a worker's progress gained since the last publish to its counters, set its gauges, and flush. Never throws:
/ a plant that is down must not fail a window, and the unsent deltas go with the next flush.
/ @param worker the worker's name, which is its job in job_metrics
/ @param p the run's progress dict (windows_planned, windows_completed, windows_failed, rows_fetched, rows_published, cursor, reactions_owed), with the run's deadline and phase
/ @param final 1b at the run's end, which publishes run_ended under the phase it ended in and forgets the run's counts so the next run starts from zero
/ @return the rows sent, 0 when none or when the publish failed
/ @eg .qetl.job.bounded.metrics.publish[`eg_worker;`windows_completed`windows_failed`rows_fetched`rows_published!4#1;0b]  ->  0
.qetl.job.bounded.metrics.publish:{[worker;p;final]
    if[not (99h=type p) and all .qetl.job.bounded.metrics.counters in key p; :0]; / a run that failed before its first progress
    r:.[{[worker;p;final]
        before:$[worker in key .qetl.job.bounded.metrics.seen; .qetl.job.bounded.metrics.seen worker; .qetl.job.bounded.metrics.counters!0 0 0 0];
        now:.qetl.job.bounded.metrics.counters#p;
        .qetl.metrics.inc[worker;;]'[.qetl.job.bounded.metrics.counters;0|value now-before];
        .qetl.job.bounded.metrics.seen[worker]:now;
        .qetl.metrics.gauge[worker;`windows_planned;0^p`windows_planned];
        .qetl.metrics.gauge[worker;`reactions_owed;0^p`reactions_owed];
        .qetl.metrics.gauge[worker;`stale_after;.qetl.job.bounded.metrics.stale_after worker];
        if[(`deadline in key p) and not null d:p`deadline; .qetl.metrics.gauge[worker;`deadline;(`long$d)%1000000000]];
        if[not null c:p`cursor; .qetl.metrics.gauge[worker;`cursor_lag_seconds;(.z.p-c)%1000000000]];
        / seconds since 2000.01.01: a float holds them exactly, the nanoseconds it would not
        .qetl.metrics.gauge[worker;`last_beat;(`long$.z.p)%1000000000];
        / how it ended: without it a run that stopped with windows left read running, then stalled, for good
        delete from `.qetl.metrics.state where job=worker, name=`run_ended;
        if[final and (`phase in key p) and not null ph:p`phase; .qetl.metrics.gauge_item[worker;`run_ended;ph;1f]];
        if[final; .qetl.job.bounded.metrics.seen:worker _ .qetl.job.bounded.metrics.seen; .qetl.job.bounded.metrics.windows:worker _ .qetl.job.bounded.metrics.windows];
        .qetl.metrics.flush[]};
        (worker;p;final);
        {[e] .[{.qetl.log.ch.warn[`lifecycle;"progress not published - the status file still holds it";enlist[`error]!enlist x]};enlist e;::]; 0}];
    r}

/ A window's own result, passed through once its progress is published - the form do_window uses (q evaluates arguments
/ right to left, so the progress it passes is read after the window ran), so the hook costs bounded_worker.q no line.
/ @param worker the worker's name
/ @param p the run's progress dict
/ @param ok what the window answered
/ @return ok
/ @eg .qetl.job.bounded.metrics.after[`eg_worker;()!();1b]  ->  1b
.qetl.job.bounded.metrics.after:{[worker;p;ok] .qetl.job.bounded.metrics.publish[worker;p;0b]; ok}

\d .
