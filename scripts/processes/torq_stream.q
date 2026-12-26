/ torq_stream.q - run one streaming job as a discoverable TorQ process
/ (.qproc.stream).
/ .
/ WHAT THIS REPLACES. There were four of these: torq_cross_etl.q,
/ torq_markout_etl.q, torq_posbook_etl.q and torq_vectorize_etl.q, each
/ carrying the same twenty lines of subscribe/upd/timer wiring around one
/ job's computation, and each keeping that computation in a file of its own
/ (src/etl/transforms/stream.q) so it could be tested. A job is now one file
/ under src/etl/streaming/ holding every step, and this file runs any of
/ them - the same shape torq_backfill.q has for bounded workers, where the
/ worker is named by the environment and the process is generic.
/ .
/ WHICH job this process runs comes from the name it was started under:
/ every job declares the procname that runs it, and TorQ sets .proc.procname
/ before this file loads, so process.csv needs nothing beyond the load
/ column. `-job` on the command line overrides it for a manual run.
/ .
/ `-once` (#2798) runs ONE unit of the job - one poll, one timer cycle, or one input batch
/ and its processing - and exits with an outcome (.qetl.once, src/etl/core/once.q); `uqs
/ job run JOB --once` passes it. `-once_timeout SECONDS` bounds a subscriber's wait for its batch.
/ .
/ This file is the ONLY place a streaming job meets TorQ: .qtorq for the
/ subscription, the publish handle and the timer. The job files know nothing
/ about any of it - they call `publish` in their own namespace, which this
/ file wires. That is what lets src/etl/init.q load them in a plain q
/ process, which is what keeps them under test and in docs/man.q.

/ SOURCE: pull in uqf's own src/init.q and the ETL tree, which is where the
/ job declarations live - only this process's, the job `-job` names or the
/ ones its procname runs (#902), so a job it does not run cannot stop it.
/ A load that fails exits 1 (#3324): TorQ's loadf0 only logs a script's error
/ and carries on without -stop, which uqs never passes, so the process sat up
/ running no job and nothing that started it saw a failure. load_uqf has put
/ the working directory back before it throws.
@[.qtorq.load_uqf;$[`job in key o:.Q.opt .z.x; `$first o`job; .proc.procname];
    {[e] -2 string[.z.p]," | torq_stream: ",e," - exiting 1"; exit 1}];

\d .

/ The job this process runs: the one `-job` names, otherwise whichever job
/ claims this process's own name - which is how the stack starts every one.
/ `-job` is for running a job by hand, and is the flag run_stream.q takes for
/ the same thing. It replaced a UQF_STREAM_JOB environment variable, which
/ outlived the run it was exported for.
/ @return the job name as a symbol
/ @throws error when -job names nothing registered, or no job claims this process
.qproc.stream.which_job:{[]
    opts:.Q.opt .z.x;
    raw:$[`job in key opts; first opts`job; ""];
    if[count raw;
        job:`$raw;
        if[not job in .qetl.job.stream.defined[];
            '"torq_stream: -job names ",raw,", which is not a streaming job",.qproc.stream.not_streaming[job]];
        .qetl.log.ch.info[`config;"job chosen by -job";enlist[`job]!enlist job];
        :job];
    if[()~key `.proc;
        '"torq_stream: not running under TorQ and no -job given - one of the two has to say which job this is"];
    if[not .proc.procname in key .qetl.job.stream.procnames;
        '"torq_stream: no streaming job runs as ",string[.proc.procname],.qproc.stream.not_streaming .proc.procname];
    job:.qetl.job.stream.for_procname .proc.procname;
    .qetl.log.ch.info[`config;"job chosen by procname";`procname`job!(.proc.procname;job)];
    job}

/ Why `name` runs no streaming job here, as the tail of a refusal. This
/ process loaded only what it names (#902), so the registry holds at most its
/ own jobs: the streaming jobs it could have named come from the load plan,
/ and a bounded worker is pointed at the script that runs one (#3324).
/ @param name the -job given, or this process's procname
/ @return the text, starting " - "
.qproc.stream.not_streaming:{[name]
    $[name in .qetl.job.bounded.defined[];
        " - it is a bounded worker; scripts/processes/torq_backfill.q runs it, with -worker";
        " - the streaming jobs are: ",", " sv string .qetl.load.streaming_jobs[]]}

/ The TorQ transport for .qetl.job.stream.start: the tickerplant through
/ .qtorq, TorQ's own timers, and the plant's table check.
/ .
/ A job that subscribes to nothing (a feed) takes a publish handle and
/ nothing else: asking connect_etl for a subscriber's setup would register
/ it for a subscription it never wanted.
/ @param job the job's name
/ @return the transport dictionary
.qproc.stream.transport:{[job]
    feed:0=count .qetl.job.stream.subscriptions job;
    base:`connect`publisher`check_publishable`subscribe`timer`subscribed!(
        / A projection still owed its one argument: start calls connect[]. Fully
        / applied it ran HERE, while the transport was being built - before
        / on_start, and before anything else had a say (#1219).
        {[job;feed;unused] `.qproc.stream.h set $[feed; .qtorq.feed_handle[]; .qtorq.connect_etl job];}[job;feed];
        / The handle by NAME, not its value: a tickerplant restart closes it,
        / and .qtorq.with_reconnect reopens it into .qproc.stream.h (#1651).
        {[] .qtorq.publish_reconnecting[`.qproc.stream.h;;]};
        {[tbls] .qtorq.assert_publishable[.qproc.stream.h;tbls];};
        {[job;tbls;handler;replay]
            / The root `upd` the tickerplant calls, counting what arrives
            / (.qtorq.record_received) before the job's guarded handler.
            / Installed BEFORE subscribing: TorQ's replay calls whatever
            / `upd` is in place when the subscription is made.
            / .
            / A REPLAYED batch is not shaped like a live one. Live, the plant
            / sends a table; its log holds what .u.upd received - a list of
            / columns, `time` first - and that is what a replay delivers
            / (measured on stp1's own log). A job written against tables then
            / threw 'type on the first replayed batch, and TorQ abandoned the
            / rest of the file. The plant's column names, asked once here,
            / turn a list of columns back into the table the job expects.
            / Named from the schema each log was written under (#2195), and
            / a message that cannot be named is quarantined, not fatal.
            .qtorq.sub_arm_resubscribe[`.qproc.stream.h];
            / the plant's day, to tell a roll it was cut off across from none (torq_pipeline.q, sub_check_roll)
            `.qtorq.sub_job set job; .qtorq.assert_subscribable[job;.qproc.stream.h;tbls]; .qetl.job.stream.plant_day[job]:.qtorq.sub_read_plant_day tbls;
            .qtorq.sub_load_schemas[.qproc.stream.h;tbls];
            / A job that does not replay never asked for history: a later
            / resubscription replays what came after it started, not the day.
            if[not replay; .qtorq.sub_start_hwm[.qproc.stream.h;tbls]];
            `upd set .qtorq.sub_upd[job;handler];
            / answers the day of the log it replayed: the plant may have rolled since it was asked above
            .qtorq.subscribe_on_day[job;tbls;replay]}[job];
        {[name;period;f]
            / .qtorq.safe_timer schedules a function by NAME, so each one
            / gets a global of its own under .qproc.stream.timers.
            fn:` sv `.qproc.stream.timers,name;
            fn set f;
            .qtorq.safe_timer[name;period;fn;"Run ",(string name)," for its streaming job"];};
        / Whether TorQ still holds an active subscription for every table: a
        / tickerplant restart leaves them inactive until it resubscribes (#2201).
        {[tbls;unused] all (),tbls in exec table from .sub.SUBSCRIPTIONS where active}[.qetl.job.stream.subscriptions job]);
    / The logs of the days a carrying job was down across (#1072), the
    / plant's current log day (#1190) and whether a day's log exists
    / (#1189). They are the plant's own files, so the plant is asked
    / where it keeps them and which day it is on, and they are read
    / here - the same file system its live replay already reads from.
    / Columns are named from each log's own recorded schema (#1205), so
    / the plant's tables are not asked for. The plant is asked on a hook's
    / first use, after connect has set the handle (#1219), never here; one
    / that cannot answer costs the call its catch-up, not the job its start.
    / A feed replays nothing, so asks the plant nothing.
    / Separate statements: PeachQ throws 'type on the single-expression join.
    hooks:(`symbol$())!();
    if[not feed;
        hooks:.qtorq.plant_hooks[
            {[] .qproc.stream.h"(.stplg.kdbtplog;.proc.procname;.stplg.dldir)"};
            .qetl.job.stream.subscriptions job];
        / the plant's own roll, for a rolling job's coverage claim (#2191)
        hooks[`plant_roll]:{[] .qtorq.plant_roll .qproc.stream.h}];
    base,hooks}

/ What a polling feed's tick asks to know where a page went (#1651,
/ src/etl/core/stream_delivery.q): which keys of an in-doubt page an rdb
/ already holds, and how many rows the tickerplant has logged - the second on
/ the publish handle itself, reopened as a publish would be.
/ @return the hooks, for .qetl.job.stream.delivery.wire
.qproc.stream.delivery_hooks:{[]
    `present`logged!(
        {[t;k] .qtorq.present_keys[.qtorq.reader_handle[];t;k]};
        {[t] .qtorq.with_reconnect[`.qproc.stream.h;"logged count of ",string t;.qtorq.logged_rows[;t]]})}

/ Run ONE unit of the job and leave (#2798): the process's `-once` flag. The framework's runner
/ for the job's kind owns the unit and the exit (.qetl.job.stream.once.run); this only turns a
/ failure of the runner itself - a bad `-once_timeout`, a transport that will not connect - into
/ the `failed outcome and its exit code, so a --once process never lingers as a half-started one.
/ @param job the job's name
/ @param tr the transport, from .qproc.stream.transport
/ @return what the runner returned: the outcome document, or `waiting for a subscriber
.qproc.stream.run_once:{[job;tr]
    .[{[job;tr] .qetl.job.stream.once.run[job;tr;.qetl.once.timeout_from_flags .Q.opt .z.x]};(job;tr);
        {[job;e]
            kind:@[.qetl.once.kind_of;job;{[e] `timer}];
            .qetl.once.conclude[.qetl.once.context[.qetl.once.instance job;job;kind];`failed;e;0;0;""]}[job]]}

\d .

/ Publish the job counters (.qetl.metrics, #3597) on the tickerplant handle the job connects, every
/ .qetl.metrics.period. The handle is read at flush time, so this may run before the job connects.
.qproc.stream.metrics_on:{[]
    .qetl.metrics.sink:{[rows] .qtorq.publish_reconnecting[`.qproc.stream.h;`job_metrics;rows]};
    .qtorq.safe_timer[`job_metrics;.qetl.metrics.period;`.qetl.metrics.flush;"Publish the job counters that moved"];}

/ The HDB a restarted job reads the previous day's books from (#2460).
.qetl.job.stream.hdb_handle:{[] .qtorq.hdb_handle[]}

/ Every plant subscriber needs these at ROOT - see .qtorq's own header.
.qtorq.install_period_handlers[];

{[job]
    .qetl.job.stream.delivery.wire[job;.qproc.stream.delivery_hooks[]];
    / -once (#2798): one unit of the job and exit, by the framework's runner for its kind.
    if[not .qetl.once.requested .Q.opt .z.x; .qproc.stream.metrics_on[]];
    $[.qetl.once.requested .Q.opt .z.x;
        .qproc.stream.run_once[job;.qproc.stream.transport[job]];
        .qetl.job.stream.start[job;.qproc.stream.transport[job]]]} .qproc.stream.which_job[];
