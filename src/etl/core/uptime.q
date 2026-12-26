/ uptime.q - when each streaming job was up and subscribed (.qetl.uptime, #630).
/ .
/ A bounded worker's output has the coverage ledger: every window it published
/ is recorded, and a re-run fetches only what is missing. A streaming job's
/ output had nothing. When the job died for twenty minutes its table had a
/ twenty-minute hole, a restart with `replay 1b` rebuilt the job's STATE with
/ publish muted - republishing a day would duplicate it - and nothing anywhere
/ said where the hole was. This records the other side of that: the intervals
/ the job was up and subscribed, so `gaps` can name what lies between them.
/ .
/ A WEAK CLAIM, AND KEPT APART FROM COVERAGE ON PURPOSE. "Subscribed" is not
/ "published": a job can be up and publish nothing, because nothing arrived or
/ its handler filtered it all. Coverage means "these rows were written", and a
/ backfill SKIPS covered windows on the strength of it; folding this weaker
/ fact in would let a window be skipped that was never written. So it is its
/ own table, `etl_stream_uptime`, and only ever answers "when was the job
/ listening, with no batch failing". A batch that threw lost rows as surely
/ as an outage, so a session ends at the beat before one (beat, #832).
/ .
/ ONE ROW PER SESSION - one start of one job in one process. A session opens
/ once the job is wired and, if it subscribes, subscribed - a polling feed or
/ timer-only job too (#2896) - in .qetl.job.stream.start, and a timer
/ moves its last_seen every `period`. Nothing closes it: a clean exit and a
/ crash look the same, ending at the last beat. That UNDER-claims by at most
/ one period at each session's end, which is the safe direction - a gap
/ reported that was not one costs a redundant refill; a gap missed costs
/ silently missing rows.
/ .
/ Stored in the status directory beside the run and coverage ledgers, by the
/ same durable write under its own lock, so `uqs job gaps` reads it after the
/ process is gone - which is exactly when it is needed.

\d .

/ Seconds between beats. Also the most a session can under-claim at its end.
.qetl.uptime.period:0D00:01:00

/ The sessions THIS process opened, which are the only ones it beats.
.qetl.uptime.mine:0#0Ng

/ Each session this process opened, its job and start: a beat that finds its row gone from the table (a reload fell back
/ to the .bak the newest write is missing from, or retention removed it) puts it back, rather than beating nothing.
.qetl.uptime.own:([session:0#0Ng] job:`symbol$(); started_at:`timestamp$())

/ Create the root table if it is absent, and return its name.
/ Backtick form: inside \d .qetl.uptime a bare name resolves to this namespace.
.qetl.uptime.init_table:{[]
    if[not `etl_stream_uptime in tables `.;
        `etl_stream_uptime set ([] session:0#0Ng; job:`symbol$(); process:`symbol$();
            host:`symbol$(); pid:`int$(); started_at:`timestamp$(); last_seen:`timestamp$())];
    `etl_stream_uptime}

/ The root table.
.qetl.uptime.sessions:{[] .qetl.uptime.init_table[]; value `etl_stream_uptime}

/ Private: where the table is kept.
/ @private
.qetl.uptime.path:{[] (.qetl.job.bounded.state.lock_dir[]),"/etl_stream_uptime"}

/ Private: replace the in-memory table with what is on disk, if anything is.
/ @private
.qetl.uptime.reload:{[]
    .qetl.uptime.init_table[];
    p:.qetl.uptime.path[];
    if[not ()~key hsym `$p; `etl_stream_uptime set .qetl.job.bounded.state.durable_get p];
    `etl_stream_uptime}

/ Private: read, change and write back under this table's own lock, so two
/ processes beating at once cannot each write over the other's row.
/ @private
.qetl.uptime.update_shared:{[f;args]
    .qetl.job.bounded.state.with_file_lock[`etl_stream_uptime;
        {[f;args] .qetl.uptime.reload[]; r:f . args; .qetl.job.bounded.state.durable_set[.qetl.uptime.path[];.qetl.uptime.sessions[]]; r};
        (f;args)]}

/ Open a session for `job`: it is now up and subscribed.
/ @param job the streaming job's name
/ @return the session id
.qetl.uptime.begin:{[job]
    .qetl.job.bounded.state.ensure_dir .qetl.job.bounded.state.lock_dir[];
    / mint, not `first 1?0Ng`: that is the same guid in every fresh process (run.q)
    id:.qetl.run.mint[];
    now:.z.p;
    .qetl.uptime.update_shared[{[id;job;now]
        `etl_stream_uptime insert (id;job;.qetl.run.proc_name[];.z.h;.z.i;now;now)};
        (id;job;now)];
    `.qetl.uptime.mine set .qetl.uptime.mine,id;
    `.qetl.uptime.own upsert (id;job;now);
    / failed_seen is left where the last beat put it (none, in a fresh process):
    / a batch the replay before this session quarantined lost rows as surely as
    / a live one, so the first beat ends the session and writes the job failing
    / (#2895). Taken as seen here, they never read failing anywhere.
    id}

/ How long a session may go without a beat and still be one: far more than a long batch or replay holds the timer.
.qetl.uptime.slept:0D01

/ Each job's failed-batch count at the last beat, to tell what failed since.
.qetl.uptime.failed_seen:(`symbol$())!`long$()

/ Move last_seen to now for every session this process opened - except one
/ whose job had a batch fail since the last beat (.qetl.stream_health, #832).
/ That session ends at its last beat, and a fresh one starts now: the span
/ between becomes a gap, the same as a job that was down, because rows were
/ lost either way. A fresh session that fails again is moved to now rather
/ than left behind, so a job that keeps failing keeps one empty row, not one
/ per beat. Each job's stream_health file is written on the way.
/ .
/ A session not beaten for longer than `slept` ends at its last beat too: the
/ host was suspended, or the process stopped, and nothing was up in between -
/ `uqs job gaps` and a carrying job's catch-up both read the span as time up.
/ That is no failure, so it does not mark the job failing.
/ @return the number of sessions beaten
.qetl.uptime.beat:{[]
    if[0=count .qetl.uptime.mine; :0];
    now:.z.p;
    jobs:((exec session!job from .qetl.uptime.sessions[]),exec session!job from 0!.qetl.uptime.own) .qetl.uptime.mine;
    failed:{.qetl.stream_health.of[x]`failed} each jobs;
    broken:failed>0^.qetl.uptime.failed_seen jobs;
    ended:broken or .qetl.uptime.slept<now-(exec session!last_seen from .qetl.uptime.sessions[]) .qetl.uptime.mine;
    renew:.qetl.uptime.mine where ended;
    fresh:.qetl.run.mint each til count renew;
    .qetl.uptime.update_shared[{[keep;renew;fresh;now]
        / a session of this process the table lost is put back from its start; one renewing now ends there
        lost:select from 0!.qetl.uptime.own where session in (keep,renew) except exec session from `etl_stream_uptime;
        `etl_stream_uptime insert ([] session:lost`session; job:lost`job; process:count[lost]#.qetl.run.proc_name[];
            host:count[lost]#.z.h; pid:count[lost]#.z.i; started_at:lost`started_at; last_seen:lost`started_at);
        update last_seen:now from `etl_stream_uptime where session in keep;
        ended:select from .qetl.uptime.sessions[] where session in renew;
        delete from `etl_stream_uptime where session in renew, last_seen=started_at;
        `etl_stream_uptime insert update session:(renew!fresh) session, started_at:now, last_seen:now from ended};
        (.qetl.uptime.mine except renew;renew;fresh;now)];
    / only once the durable write returned: advanced before it, a write that
    / threw left the failure counted as handled, and the next beat carried
    / the old session on across the lost batch (#2333)
    `.qetl.uptime.failed_seen set .qetl.uptime.failed_seen,jobs!failed;
    `.qetl.uptime.mine set (.qetl.uptime.mine except renew),fresh;
    / the ended sessions go: own holds what mine does, not a row per renewal
    `.qetl.uptime.own set select from (.qetl.uptime.own upsert ([] session:fresh; job:jobs where ended; started_at:count[fresh]#now)) where session in .qetl.uptime.mine;
    {[job;failing] .[.qetl.stream_health.write;(job;failing);{[job;e]
        .qetl.log.ch.warn[`storage;"could not write its stream_health file";(enlist[`job]!enlist job),enlist[`error]!enlist e];}[job]]}'[
        distinct jobs;(distinct jobs) in jobs where broken];
    count .qetl.uptime.mine}

/ Where, in [range_from; range_to), was `job` not up and subscribed?
/ .
/ Every session of the job counts, from any process, so a job restarted
/ elsewhere still closes the hole it would have left. The arithmetic is the
/ coverage ledger's own (.qetl.coverage.gaps): half-open intervals, shared
/ boundaries compose, a hole is never merged away.
/ .
/ A session still running is up through now, not only to its last beat, up to
/ one period back: a range ending at now otherwise showed a healthy job down
/ for its last few seconds (#3404). Running means it is its process's latest
/ session (a failure ends one and begins the next in the same process), it beat
/ within two periods, and its pid is alive on this host; any other session ends
/ at its last beat. A session that has not beaten yet is running when its process is: it is up
/ from its start, not unknown until its first beat (#3506).
/ @param job the streaming job's name
/ @param range_from start of the range
/ @param range_to end of the range, exclusive
/ @return a table of range_from/range_to; empty when the job was up throughout
/ @eg .qetl.uptime.gaps[`nothing_streams_this;2026.09.13D00:00;2026.09.14D00:00]  ->  ([] range_from:enlist 2026.09.13D00:00; range_to:enlist 2026.09.14D00:00)
.qetl.uptime.gaps:{[job;range_from;range_to]
    j:job;
    now:.z.p;
    all_s:.qetl.uptime.sessions[];
    s:select started_at, last_seen, host, pid from all_s where job=j, last_seen>=started_at;
    / this job's sessions only: another job of the same process started later is not a restart of this one (#3537 ETL-12)
    latest:(select latest:max started_at by host,pid from all_s where job=j)[([] host:s`host; pid:s`pid);`latest];
    live:(s[`last_seen]>=now-(2*.qetl.uptime.period)) and ({lower[string x]~lower string .z.h} each s`host) and (s`started_at)=latest;
    w:where live;
    live[w]:.qetl.job.bounded.state.pid_alive each s[`pid] w;
    / a session that has not beaten yet has no length of its own: it counts only while it is running (#3506)
    up:select from ([] range_from:s`started_at; range_to:@[s`last_seen;where live;|;now]) where range_to>range_from;
    .qetl.coverage.gaps[range_from;range_to;up]}

/ The bounded workers that can refill `job`'s gaps: those whose dataset is a
/ table the job publishes. fx_markout publishes fx_markout, and
/ hdb_fx_markouts_backfill re-derives fx_markout from the HDB - so it is
/ fx_markout's twin. A job with none cannot be refilled; `uqs job gaps` says so.
/ A worker that DECLARES the live job it repairs (twin_of) is that job's twin and no other's: two jobs that publish one table (the
/ volatility feeds') each have the twin that re-derives their own rows, and refilling one with the other's would write rows the job
/ never made.
/ @param job the streaming job's name
/ @return the worker names, a symbol list
/ @eg .qetl.uptime.twins `fx_markout  ->  ,`hdb_fx_markouts_backfill
.qetl.uptime.twins:{[job]
    out:(),(.qetl.job.stream.def job)`outputs;
    workers:.qetl.job.bounded.defined[];
    workers where {[out;job;w] c:.qetl.job.bounded.def w; (c[`dataset] in out) and (null c`twin_of) or c[`twin_of]=job}[out;job] each workers}

/ Load what earlier processes recorded. Called by a reader that starts cold
/ (uqs job gaps), and harmless to call twice.
/ @return the table name
.qetl.uptime.attach:{[] .qetl.uptime.reload[]}

\d .
