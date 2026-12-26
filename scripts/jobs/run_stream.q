/ run_stream.q - run any registered streaming job on stock kdb+, with no
/ TorQ (.qproc.standalone).
/ .
/ The sibling of torq_stream.q, which does the same work against TorQ. The
/ two exist because a streaming job's code has never needed TorQ - it
/ calls `publish` in its own namespace and something else wires it - but
/ until this file the only thing that ever wired it was TorQ, so "the jobs
/ are TorQ-free" was a claim about the source tree rather than about
/ running one. This file makes it true of the service.
/ .
/ THREE ROLES, chosen by flags, because a tickerplant and a job are
/ different processes in production and the same one in a demo:
/ .
/   q scripts/jobs/run_stream.q -plant 5010
/       a bare tickerplant on port 5010, publishing nothing itself.
/ .
/   q scripts/jobs/run_stream.q -job fx_orders_feed -tp 5010
/       run the feed, publishing into the plant at 5010.
/ .
/   q scripts/jobs/run_stream.q -job fx_positions -tp 5010 -port 5011
/       run the service, subscribing to the plant at 5010 and listening on
/       5011 so a client can query its book.
/ .
/   q scripts/jobs/run_stream.q -job fx_positions -feed fx_orders_feed
/       ALL of it, plus the plant, in one process: the feed, the executions
/       normalizer that turns its filled orders into fills, and the service.
/       No ports, no sockets, no second terminal. -job takes a comma list.
/ .
/ UPSTREAM IS DERIVED, NOT NAMED (#927). With the plant in this process,
/ -job also starts every in-tree job upstream of it - each job publishing a
/ table it subscribes to, and theirs in turn - read from the jobs' own
/ subscribe_to/outputs, as `uqs start --profile` reads the same graph. So
/ moving a job onto a normalized table never changes its run command: the
/ executions normalizer above is started because fx_positions subscribes to
/ executions, not because the command line says so. Feeds are never added:
/ they stand in for the outside world, and which one is -feed's choice. With
/ -tp the producers run in other processes, so nothing is added.
/ .
/ RECOVERY. The plant logs every message it carries, and a job started
/ against an existing log replays it before subscribing, so a restart
/ mid-session rebuilds the book it had rather than starting flat. That is
/ the half of a tickerplant that matters most and the half a demo usually
/ skips.
/ .
/ This file may know about .qetl.tick, sockets and the clock. The job files may
/ not, and do not.

\l src/init.q
/ Only the -job's declarations and what they reach (#902); all of them without one.
/ -feed is run here too, so it is loaded with the jobs. Only with -tp: a plant
/ in this process starts each job's upstream, which the load plan does not
/ reach, so it loads the whole tree - as the bare plant always has.
if[all `job`tp in key .Q.opt .z.x;
    / raze, not raze each: a flag not given is () on PeachQ, which "," sv refused with a bare 'type
    .qetl.load.only:{x where not null x} `$"," vs "," sv raze (.Q.opt .z.x)`job`feed];
\l src/etl/init.q

\d .

/ The parsed command line: -job, -tp, -port, -plant, -feed, -logdir.
.qproc.standalone.opts:.Q.opt .z.x

/ -verbose and -trace, the same flags every uqf process script takes, applied
/ before any source is asked for anything.
.qetl.log.apply_flags .qproc.standalone.opts;

/ Private: one option's value, or a default. .Q.opt gives a list per key,
/ so a flag given once is a one-element list and a flag given twice is
/ two - taking `first` quietly accepts the second spelling, which is how
/ a typo'd duplicate becomes a silently ignored setting.
.qproc.standalone.opt:{[nm;dflt]
    if[not nm in key .qproc.standalone.opts; :dflt];
    v:.qproc.standalone.opts nm;
    if[1<count v;
        '"run_stream: -",string[nm]," was given ",string[count v]," times - which one binds would depend on argument order"];
    first v}

/ Private: a port option as a long, null when it is not given.
/ @param nm the option
/ @return the port
/ @throws error when it is not a bare whole number (localhost:5010 once meant no -tp: a private plant, silently)
.qproc.standalone.port_opt:{[nm]
    v:.qproc.standalone.opt[nm;""];
    if[0=count v; if[nm in key .qproc.standalone.opts; '"run_stream: -",string[nm]," was given with no port - give the number, as in -",string[nm]," 5010 (an unset variable?)"]; :0Nj];
    if[not (all v in .Q.n) and not null p:"J"$v;
        '"run_stream: -",string[nm]," ",v," is not a port number - give the number alone, as in -",string[nm]," 5010"];
    p}

/ Every plant table: this tree's and the vendored quote/trade/packets
/ (.qetl.plant, loaded by src/etl/init.q).
/ .
/ The plant learns its schemas from the SAME file the TorQ stack's
/ tickerplant does, so a job publishes identical rows either way. A plant
/ that invented its own schemas would be a second declaration of every
/ table, and the two would drift.
.qproc.standalone.stack_tables:{[] .qetl.plant.names[]}

/ Declare every stack table to the plant.
/ @return the table names declared
.qproc.standalone.declare_schemas:{[]
    t:.qproc.standalone.stack_tables[];
    .qetl.tick.schema'[t;.qetl.plant.schema each t];
    t}

/ Start a tickerplant in this process: schemas, a log for today, and a
/ port to listen on when one was asked for.
/ .
/ The log name is the plant's port, or `local` when it has none, so two
/ plants on one machine cannot write into each other's log.
/ @param port the port to listen on, or 0N for an in-process plant
/ @return the number of messages already in today's log
.qproc.standalone.start_plant:{[port]
    .qproc.standalone.declare_schemas[];
    existing:.qetl.tick.open_log[.qproc.standalone.opt[`logdir;"tplog"];`$"uqf",$[null port;"local";string port];.z.D];
    if[not null port; system "p ",string port];
    .qetl.log.ch.info[`lifecycle;"plant started";
        `port`log`existing_messages!(port;.qetl.tick.log_path;existing)];
    / A subscriber that drops must stop receiving, or every publish throws
    / on a dead handle and takes the plant down with it.
    `.z.pc set {[h] .qetl.tick.unsubscribe neg h;};
    existing}

/ The timers this process runs: (job; body; period; last fired).
/ .
/ ONE q timer driving many jobs, rather than one timer each - q has a
/ single \t, so a process running a feed and a service has to multiplex
/ them itself. Each job's period is honoured independently.
.qproc.standalone.timers:();

/ Fire whichever timers are due. Installed as .z.ts by start.
/ .
/ Each body is trapped: a job that throws on one tick must not stop every
/ other job's timer, and must not stop its own next tick either - a
/ service that goes quiet after one bad batch is worse than one that
/ complains every five seconds.
.qproc.standalone.tick:{[]
    now:.z.p;
    / A plant in this process rolls its own day (#943): TorQ's tickerplant
    / does that for a deployed stack. .z.D, the clock its log is named by.
    if[(not null .qetl.tick.log_handle) and .z.D>.qetl.tick.log_date;
        .qproc.standalone.end_day .z.D];
    fire:{[now;i]
        row:.qproc.standalone.timers i;
        if[not (null row 3) or now>=(row 3)+row 2; :()];
        .qproc.standalone.timers[i;3]:now;
        @[row 1;::;{[job;e] .qetl.log.ch.err[`lifecycle;"timer function failed";(enlist[`job]!enlist job),enlist[`error]!enlist e];}[row 0]];
        }[now];
    fire each til count .qproc.standalone.timers;
    }

/ End the plant's day in this process: roll the log to `today`, then hand
/ the date that ended to the jobs running here - in that order, so what they
/ publish opens the new day's log. Remote subscribers are told by the plant.
/ @param today the new date
/ @return the date that ended
.qproc.standalone.end_day:{[today]
    ended:.qetl.tick.roll today;
    .qetl.log.ch.info[`eod;"end of day";`ended`today!(ended;today)];
    .qetl.job.stream.end_of_day ended;
    ended}

/ A batch the plant here stamps after local midnight ends the day first, so it
/ goes into the new day's log even when the timer has not yet run (#3259).
.qetl.tick.on_new_day:.qproc.standalone.end_day

/ Private: the timer half both transports share.
.qproc.standalone.add_timer:{[name;period;f] `.qproc.standalone.timers set .qproc.standalone.timers,enlist (name;f;period;0Np);}

/ The UTC instant a plant's log for `day` began (#2191): this plant names and
/ rolls its log by the host's LOCAL date (.z.D), so the log begins at that
/ date's local midnight. Null for no day.
/ @private
.qproc.standalone.roll_of:{[day] .qetl.job.stream.rolling.local_day_start day}

/ The transport for a plant IN this process: .qetl.tick directly.
/ .
/ A replay reads the plant's own log - only the tables asked for, since the
/ log carries every table the plant saw - BEFORE subscribing, so the log and
/ the live stream meet exactly once, at the message replay stopped on. A
/ job subscribing first would apply live batches among historical ones.
/ .
/ `1_m` in the subscription sink drops the `upd` each message leads with -
/ NOT `1 2#m`, which is a RESHAPE: a one-element list, so `.` would apply
/ the handler to one argument and make a projection rather than an error.
/ @return the transport dictionary
.qproc.standalone.local_transport:{[]
    `connect`publisher`subscribe`timer`earlier_days`plant_day`has_log`log_fault`plant_roll!(
        {[] };
        {[] {[t;r] .qetl.tick.publish[t;r]}};
        {[tbls;handler;replay]
            if[replay;
                n:.qetl.tick.replay[.qetl.tick.log_path;{[tbls;h;t;r] if[t in tbls; h[t;r]];}[tbls;handler]];
                if[0<n; -1 "run_stream: recovered ",string[n]," message(s) from ",string .qetl.tick.log_path]];
            .qetl.tick.subscribe[tbls;{[h;m] h . 1_m}[handler]];};
        .qproc.standalone.add_timer;
        {[tbls;first_day;last_day] .qetl.tick.earlier_days[tbls;first_day;last_day]};
        {[] .qetl.tick.plant_day[]};
        {[dt] .qetl.tick.has_log dt};
        {[dt] .qetl.job.stream.log_fault .qetl.tick.day_log dt};
        {[] .qproc.standalone.roll_of .qetl.tick.plant_day[]})}

/ The handle to a plant in another process, null until connect opens it.
.qproc.standalone.h:0Ni

/ Each table a job in this process subscribes to over a remote plant, and
/ the handlers of every job subscribed to it (#2491).
.qproc.standalone.routes:(`symbol$())!()

/ The handlers routed a table, or none. Not `routes t`: a missing key in a
/ dictionary of lists gives a null, not an empty list.
/ @param t the table
/ @return the handlers, a list
.qproc.standalone.handlers_of:{[t] $[t in key .qproc.standalone.routes; .qproc.standalone.routes t; ()]}

/ Root upd under the remote transport: hand a batch to every job subscribed
/ to its table. Each handler is trapped, so one job's failure costs no other
/ job the batch.
/ @param t the table
/ @param x the rows
.qproc.standalone.route:{[t;x]
    {[t;x;h] .[h;(t;x);{[t;e] .qetl.log.ch.err[`ipc;"a job's handler threw on a batch";`table`error!(t;e)];}[t]]}[t;x]
        each .qproc.standalone.handlers_of t;}

/ The transport for a plant in ANOTHER process, on port `tp`.
/ .
/ The plant has to call this process back, so it needs a sink addressed at
/ it - which only the REMOTE can build, out of its own .z.w: send it a
/ lambda to apply. What comes back is (`upd;table;rows), evaluated here as
/ upd[table;rows] - ONE root upd for the whole process, while -job may start
/ several jobs on this transport. So root upd is a router (#2491): each job's
/ subscribe adds its handler to .qproc.standalone.routes under its tables,
/ and upd hands a batch to every handler registered for that table. Setting
/ upd to each job's handler in turn kept only the last one. The plant is
/ connected ONCE and subscribes this process once per table (its subscribe
/ ignores a sink already subscribed to a table), so a table two jobs share
/ crosses the wire once and reaches each of them once.
/ .
/ Publishing is NOT a bare handle. A handle is an integer, which
/ .qetl.job.stream.wire rejects (functions only), and `h[tbl;rows]` would
/ send a two-element message the remote evaluates as `tbl[rows]`. The
/ wrapper names the function to call over there.
/ .
/ And it is SYNCHRONOUS (#1085): it returns once the plant has logged and
/ sent the rows, and a plant that refuses them throws here. An async `neg h`
/ returned on enqueue, so a markout job evicted fills the plant had not
/ logged - a disconnect or a refusal after the send lost them, with nothing
/ left to retry. The cost is a round trip per publish, at this runner's
/ scale nothing.
/ .
/ A replay is the plant's to do - the log is in its process - so it is ASKED
/ for one (#1071): .qetl.tick.replay_then_subscribe replays the wanted tables
/ and subscribes this process in one synchronous call, and the replayed
/ batches come back as its result, applied here before any live one. A job
/ declaring replay 1b used to be warned and started without it, so
/ fx_positions rebuilt its book with the plant in its own process and started
/ flat with the plant in another.
/ .
/ A plant that goes away is SEEN (#2493): .z.pc nulls the handle when it
/ closes, and `subscribed` answers 0b from then on, so the uptime beat's
/ subscription watch records the job failing and its outage reads as a gap -
/ not a healthy job that receives nothing. It does not reconnect: a
/ restarted plant has to be met by restarting the job, which replays.
/ @param tp the plant's port
/ @return the transport dictionary
.qproc.standalone.remote_transport:{[tp]
    `connect`publisher`subscribe`timer`earlier_days`plant_day`has_log`log_fault`plant_roll`subscribed!(
        {[tp]
            if[not null .qproc.standalone.h; :()];
            `.z.pc set {[h] if[h=.qproc.standalone.h; `.qproc.standalone.h set 0Ni];};
            .qetl.log.ch.info[`ipc;"connecting to the plant";enlist[`port]!enlist tp];
            `.qproc.standalone.h set @[hopen;tp;{[tp;e]
                '"run_stream: cannot connect to the plant on port ",string[tp]," (",e,") - is it running? start one with -plant ",string tp}[tp]];}[tp];
        {[] {[h;t;x] h(`.qetl.tick.publish;t;x)}[.qproc.standalone.h]};
        {[tbls;handler;replay]
            tbls:(),tbls;
            `upd set .qproc.standalone.route;
            / the day of the log in the same call: the plant may roll before it is asked again
            r:$[replay; .qproc.standalone.h({[want] (.qetl.tick.replay_then_subscribe[want;neg .z.w];.qetl.tick.plant_day[])};tbls);
                [.qproc.standalone.h({[want] .qetl.tick.subscribe[want;neg .z.w]};tbls); (();0Nd)]];
            msgs:first r;
            {[h;m] h . m}[handler] each msgs;
            if[count msgs; -1 "run_stream: recovered ",string[count msgs]," message(s) from the plant's log"];
            / Routed only AFTER the replay: a live batch the plant sent before
            / it answered is in the replay too, and reaches this job once.
            .qproc.standalone.routes[tbls]:{[h;t] .qproc.standalone.handlers_of[t],enlist h}[handler] each tbls;
            last r};
        .qproc.standalone.add_timer;
        {[tbls;first_day;last_day] .qproc.standalone.h({[w;a;b] .qetl.tick.earlier_days[w;a;b]};tbls;first_day;last_day)};
        {[] .qproc.standalone.h({[] .qetl.tick.plant_day[]};())};
        {[dt] .qproc.standalone.h({[d] .qetl.tick.has_log d};dt)};
        {[dt] .qproc.standalone.h({[fault;d] fault .qetl.tick.day_log d};.qetl.job.stream.log_fault;dt)};  / the function sent, not named: the plant may run an older tree
        {[] .qproc.standalone.roll_of .qproc.standalone.h({[] .qetl.tick.plant_day[]};())};
        {[] not null .qproc.standalone.h})}

/ The jobs to run for `jobs` with the plant in this process: every in-tree
/ producer upstream of them, producers first, then `jobs` themselves.
/ .
/ A producer is a registered streaming job that publishes a table a wanted
/ job subscribes to, followed transitively. Feeds - jobs subscribing to
/ nothing - are never added: they stand in for an external source, and
/ -feed chooses which. Every non-feed producer of a table is added, since
/ each one publishes rows its consumers would otherwise miss. A cycle ends
/ at the jobs already chosen. A name that is not a registered job is kept
/ as given, so .qetl.job.stream.start reports it.
/ @param jobs a job name, or a symbol list of them
/ @return symbol list: the upstream jobs, nearest-to-source first, then jobs.
/   For `fx_positions it is `executions`fx_positions (test_run_stream.py)
.qproc.standalone.with_upstream:{[jobs]
    jobs:(),jobs;
    reg:.qetl.job.stream.jobs;
    known:key reg;
    subs:{[reg;j] (first reg j)`subscribe_to}[reg] each known;
    pubs:{[reg;j] (first reg j)`outputs}[reg] each known;
    makers:known where 0<count each subs;
    made:pubs where 0<count each subs;
    seen:jobs; frontier:jobs; chain:`symbol$();
    while[count frontier;
        tbls:distinct raze subs known?frontier where frontier in known;
        found:(makers where {[t;p] any p in t}[tbls] each made) except seen;
        chain:found,chain;
        seen,:found;
        frontier:found];
    chain,jobs}

/ Start everything this process was asked to run.
/ @return the jobs started
.qproc.standalone.start:{[]
    plant_port:.qproc.standalone.port_opt `plant;
    / -job takes a comma list: a job and the normalizer feeding it, say.
    jobs:distinct {x where not null x} `$"," vs .qproc.standalone.opt[`job;""];
    feed:`$.qproc.standalone.opt[`feed;""];
    tp:.qproc.standalone.port_opt `tp;
    listen:.qproc.standalone.port_opt `port;
    if[(0=count jobs) and null plant_port;
        '"run_stream: give -job <name>, or -plant <port> to run a bare tickerplant"];
    / A process with no -tp carries its own plant, so the bare-plant role
    / and the everything-in-one-process role are one code path.
    local:null tp;
    if[local;
        asked:jobs;
        jobs:.qproc.standalone.with_upstream jobs;
        if[count added:jobs except asked;
            .qetl.log.ch.info[`lifecycle;"starting what the jobs subscribe to";
                `asked`upstream!(asked;added)]];
        .qproc.standalone.start_plant plant_port];
    if[not null listen; system "p ",string listen];
    started:();
    tr:$[local; .qproc.standalone.local_transport[]; .qproc.standalone.remote_transport tp];
    started,:raze .qetl.job.stream.start[;tr] each jobs;
    if[not null feed; if[not feed in jobs; started,:.qetl.job.stream.start[feed;tr]]];
    / A process carrying its own plant needs the tick even with no job
    / timers: it is what rolls the plant's log at the date change (#943), and
    / a bare -plant process - the separate-process deployment - has no job to
    / install it, so its log never rolled and a restart after midnight found
    / nothing to replay (#1075).
    if[local or count .qproc.standalone.timers;
        `.z.ts set {[] .qproc.standalone.tick[]};
        / A fixed 250ms wakeup that each job's own period is checked
        / against, rather than \t set to some job's period: q has one
        / timer, and setting it to the shortest period would fire every
        / other job late by up to that much.
        system "t 250"];
    -1 "run_stream: ",$[count started; ", " sv string started; "tickerplant only"],
        $[local; " (plant in this process)"; " (plant at ",string[tp],")"];
    started}

\d .

/ Start only when the command line actually asked for something. Loading
/ this file with no arguments defines every function above and starts
/ nothing, so the runner's own logic is testable without a port, a log or
/ a timer.
if[count `job`plant inter key .qproc.standalone.opts; .qproc.standalone.start[]];
