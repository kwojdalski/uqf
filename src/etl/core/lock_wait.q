/ lock_wait.q - what a process waiting for a lock says while it waits (#3076).
/ .
/ take_lock_file (backfill_state.q) waits for a lock another live process holds: an HDB root's write lock
/ (.qetl.io.hdb_lock, up to .qetl.io.hdb_lock_wait) or a ledger's mutex. It used to wait in silence, so a
/ backfill behind a long compression sat for ten minutes saying nothing and then failed. Here is what it
/ says instead:
/ .
/   waiting         once the wait has lasted lock_report_after
/   still_waiting   every lock_heartbeat after that
/   took            the lock came free, after a reported wait
/   timed_out       the wait ran out, after a reported wait
/ .
/ Each report names the lock, its holder (with the operation it recorded), how long this process has waited
/ and how long it will still wait. A wait shorter than lock_report_after - a ledger's usual contention - says
/ nothing at all.
/ .
/ A SEPARATE FILE, CALLED TRAPPED. backfill_state.q is loaded on its own by processes that never wait on an
/ HDB root (snapshots, run listings); take_lock_file calls lock_wait only when this file is loaded, as it calls
/ the log. Every process that waits for an HDB root's lock loads it: src/etl/init.q, scripts/hdb/lock.q,
/ fill.q, the offline compression and the stack's fence (uqs_hdb_fence.q). hdb/alter.q does not: it waits
/ for nothing, so it has no wait to report.
/ .
/ What a lock's holder records beside its pid is here too (op, holder_op): the operation a waiter is told it
/ waits for.
/ .
/ The holder's name is read through process_name.q, loaded here when absent (log.q does the same): it has no
/ dependencies, so a loader that never loads run.q still names itself and nothing guards the read (#3568).

if[not @[{get x; 1b}; `.qetl.run.proc_name; {[e] 0b}];
    {[]
        c:(getenv[`UQF_ROOT],"/src/etl/core/process_name.q";"src/etl/core/process_name.q";"process_name.q");
        f:c where not ()~/:key each hsym each `$c;
        if[0=count f; '"lock_wait.q: no src/etl/core/process_name.q to name the process with - load src/init.q first, or set UQF_ROOT"];
        system"l ",first f}[]];

\d .

/ How long a blocked take waits before it says so, and how often it says so again while it still waits.
.qetl.job.bounded.state.lock_report_after:0D00:00:01
.qetl.job.bounded.state.lock_heartbeat:0D00:00:30

/ What a lock wait reports at each step.
.qetl.job.bounded.state.lock_wait_text:`waiting`still_waiting`took`timed_out!(
    "waiting for a lock another process holds";
    "still waiting for a lock";
    "took the lock after waiting";
    "gave up waiting for a lock")

/ The operation a lock taken by this process records as its holder's: set by a caller that takes a lock
/ for one (scripts/hdb/lock.q, for uqs). Empty, a lock records this process's name or script (holder_op).
.qetl.job.bounded.state.op:""

/ The operation a lock taken now records as its holder's: op, else this process's TorQ name, else its
/ script.
/ @return a string
/ @eg .qetl.job.bounded.state.holder_op[]
.qetl.job.bounded.state.holder_op:{[]
    if[count .qetl.job.bounded.state.op; :.qetl.job.bounded.state.op];
    n:.qetl.run.proc_name[];
    $[(-11h=type n) and not null n; string n; string .z.f]}

/ One step of take_lock_file's wait: report it when it is due, and return the wait's state.
/ .
/ `waiting` is passed on every pass of the wait; it reports `waiting` the first time the wait has lasted
/ lock_report_after, then `still_waiting` every lock_heartbeat. `took` and `timed_out` are reported only
/ after a wait that was itself reported: a lock taken at once, or after a short wait, says nothing.
/ @param event `waiting, `took or `timed_out
/ @param path the lock directory
/ @param w the wait: (started; deadline; last report, or 0Np before the first)
/ @return w, its last report updated when one was made
/ @eg .qetl.job.bounded.state.lock_wait[`took;"/tmp/x.lock";(.z.p;.z.p;0Np)]  ->  (::)
.qetl.job.bounded.state.lock_wait:{[event;path;w]
    if[event in `took`timed_out; :$[null w 2; ::; .qetl.job.bounded.state.lock_wait_report[event;path;w]]];
    if[.z.p<(w 0)+.qetl.job.bounded.state.lock_report_after; :w];
    if[(not null w 2) and .z.p<(w 2)+.qetl.job.bounded.state.lock_heartbeat; :w];
    .qetl.job.bounded.state.lock_wait_report[$[null w 2; `waiting; `still_waiting];path;w];
    @[w;2;:;.z.p]}

/ Private: send one report through lock_say.
/ @private
.qetl.job.bounded.state.lock_wait_report:{[event;path;w]
    holder:$[event=`took; "this process"; .qetl.job.bounded.state.owner_desc[path]];
    f:`event`path`holder`waited`remaining!(event;path;holder;.z.p-w 0;0D|(w 1)-.z.p);
    .qetl.job.bounded.state.lock_say[.qetl.job.bounded.state.lock_wait_text event;f];}

/ Where a lock wait's report goes: the log's storage channel, at WARNING. Trapped, as every log call in
/ backfill_state.q is, so a process without the log is not stopped by its absence; scripts/hdb/lock.q,
/ which loads no log, sends it to stderr instead.
/ @param text what happened
/ @param f the fields: event, path, holder, waited, remaining
/ @return nothing
.qetl.job.bounded.state.lock_say:{[text;f] .[{.qetl.log.ch.warn[`storage;x;y]};(text;f);::];}
