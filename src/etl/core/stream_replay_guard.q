/ stream_replay_guard.q - what a streaming job does with a batch it cannot apply
/ while it is catching up from a log, and how it learns it has stopped listening
/ (.qetl.job.stream.quarantine, .qetl.job.stream.tolerant, #2195, #2201).
/ .
/ LIVE, a batch that throws costs that batch: the plant sends the next one.
/ REPLAYING, it used to cost the rest of the log. TorQ traps -11! once per log
/ file, so one error ended the replay of every later message in that file
/ and `.sub.subscribe` returned normally; the standalone runner re-raised it
/ and could not start again until the plant's day rolled, because every restart
/ replayed the same message. A restart must be a pure function of the log, so
/ a catch-up treats a bad batch as live does - counted, logged, skipped - and
/ ALSO keeps it: the batch is quarantined with its table, its position in the
/ catch-up, the error and its rows, so nothing it held is silently gone.
/ .
/ WHAT REPORTS IT. guarded (stream_job.q) has already counted the failure in
/ .qetl.stream_health before the error reaches this file, so the next uptime
/ beat ends the session and `uqs job gaps` / `uqs status` show the job
/ failing. This adds the rows, in `.qetl.job.stream.quarantined` and in the
/ status directory (stream_quarantine_<job>), where the operator can read
/ and re-apply them.
/ .
/ SUBSCRIPTION WATCH. A job whose transport reports it is no longer subscribed
/ (a tickerplant restart marks TorQ's subscription inactive) is recorded as
/ failing at every beat until it is subscribed again: that ends its uptime
/ session, so the outage is a gap and not a healthy job that receives nothing.

\d .

/ Set to 1b by a runner while it replays a log or catches up on a gap: a batch
/ that throws is then quarantined instead of re-raised.
.qetl.job.stream.trapping:0b

/ The batches this process quarantined: where they came from, why, and what
/ they held. position is the batch's ordinal in the catch-up that delivered it
/ (1 for the first message the handler was given).
.qetl.job.stream.quarantined:([] job:`symbol$(); at:`timestamp$(); table:`symbol$(); position:`long$(); error:(); rows:())

/ How many batches a job keeps the rows of, in memory and in its quarantine file
/ (#3153). A systematic error fails every batch of a day: kept whole, and the
/ file rewritten with every one, that was unbounded memory and quadratic I/O.
/ A batch past the cap is still counted (quarantine_count) and logged - it is
/ not listed, since a row per batch with its error grew without bound all the
/ same (#3261), and the file stays as it was at the cap, which says so once.
.qetl.job.stream.quarantine_cap:1000

/ Per job, how many batches it has quarantined in this process, listed or not:
/ a count kept, so a quarantine is not a scan of every row held (#3261).
.qetl.job.stream.quarantine_count:(`symbol$())!`long$()

/ Messages given to the handlers since trapping began, per job.
.qetl.job.stream.catchup_position:(`symbol$())!`long$()

/ Keep a batch a catch-up could not apply.
/ @param job the streaming job's name
/ @param t the table the batch was for
/ @param position the batch's ordinal in the catch-up
/ @param err the error, a string
/ @param rows the batch as delivered
/ @return the number of batches `job` has quarantined in this process
/ @eg .qetl.job.stream.quarantine[`eg_job;`fills;3;"bad qty";([] qty:enlist 0n)]  / 1
.qetl.job.stream.quarantine:{[job;t;position;err;rows]
    held:0^.qetl.job.stream.quarantine_count job;
    .qetl.job.stream.quarantine_count[job]:held+1;
    full:held>=.qetl.job.stream.quarantine_cap;
    if[not full; `.qetl.job.stream.quarantined insert (job;.z.p;t;position;err;rows)];
    .[{.qetl.log.ch.err[`transform;y;(enlist[`job]!enlist x),z]};(job;"batch quarantined - replay continues";`table`position`error!(t;position;err));::];
    if[full;
        if[held=.qetl.job.stream.quarantine_cap;
            .[{.qetl.log.ch.err[`transform;y;(enlist[`job]!enlist x),z]};(job;"quarantine full - later batches are counted and logged, not kept";enlist[`cap]!enlist .qetl.job.stream.quarantine_cap);::]];
        :held+1];
    / Never let keeping the evidence stop the catch-up it is evidence of.
    .[{[who] q:select from .qetl.job.stream.quarantined where job=who;
        / set makes the status directory if it is missing: no shell needed
        (hsym `$.qetl.status.status_dir[],"/stream_quarantine_",string who) set q};enlist job;
        {[job;e] .qetl.log.ch.warn[`storage;"could not write its quarantine file";(enlist[`job]!enlist job),enlist[`error]!enlist e];}[job]];
    held+1}

/ The ordinal of the next message a catch-up delivers to `job`. A runner that
/ rejects a message before the handler sees it (torq_stream.q, naming its
/ columns) takes one too, so a position counts every message delivered.
/ @param job the streaming job's name
/ @return the ordinal, 1 for the first message
/ @eg .qetl.job.stream.catching_up[`eg_job;1b]; .qetl.job.stream.next_position`eg_job  / 1
.qetl.job.stream.next_position:{[job]
    p:1+0^.qetl.job.stream.catchup_position job;
    .qetl.job.stream.catchup_position[job]:p;
    p}

/ A batch under the types the plant declares now. A day logged by an earlier release is read under the columns
/ recorded with it, in that release's types, and a job folds it into state beside today's rows: ids logged as symbols made
/ its ledger of the fills it has applied a symbol column, and it refused every fill of the new day, whose id is a string.
/ An id is the same text either way, so a symbol becomes the string. No other change of type is one the rows can answer (a
/ side that was `buy and is 1): the batch is refused by name. A column that is missing or renamed is left so: a job that
/ never reads it has lost nothing, and one that does fails naming it.
/ @param t the table
/ @param x the rows
/ @return the rows; as they are when they are not a table, or the plant declares no such table
/ @throws error naming each column whose logged type is not the declared one
/ @eg .qetl.job.stream.as_declared[`executions;([] fill_id:`f1`f2)]  ->  ([] fill_id:("f1";"f2"))
/ @eg .qetl.job.stream.as_declared[`executions;([] side:`buy`sell)]  ->  throws
.qetl.job.stream.as_declared:{[t;x]
    if[not 98h=type x; :x];
    if[(0=count x) or not t in .qetl.plant.names[]; :x];
    s:.qetl.plant.schema t;
    cs:(cols x) inter cols s;
    was:type each x cs; now:type each s cs;
    if[was~now; :x];
    ids:(was=11h) and now=0h;
    / 5 to 9 are q's numbers, which mix; a column of 0h may hold anything
    bad:cs where (not was=now) and (was>0h) and (not ids) and not (was within 5 9h) and now within 5 9h;
    if[count bad;
        '"as_declared: ",(string t)," was logged under other types than the plant declares now (",
            (", " sv {[x;s;c] (string c)," is type ",(string type x c),", declared ",string type s c}[x;s] each bad),
            "): this release cannot read these rows"];
    {[x;c] @[x;c;string]}/[x;cs where ids]}

/ Private: a handler given each batch as_declared; one refused there is counted as a batch the handler refused is (guarded).
/ @private
.qetl.job.stream.declared_first:{[job;h;t;x]
    h[t;.[.qetl.job.stream.as_declared;(t;x);{[job;e] .[.qetl.stream_health.record;(job;0b;e);::]; 'e}[job]]]}

/ A job's handler for a catch-up: the handler, with an error quarantined and
/ not re-raised while trapping is 1b, and the handler exactly as it is
/ otherwise (live batches keep their own semantics). Live too the batch comes
/ as_declared: a job restarted under a new release may be fed by a plant that
/ still runs the old one, and holds what it replayed in the new types.
/ @param job the streaming job's name
/ @param h the handler, a function of (table; rows)
/ @param t the table
/ @param x the rows
/ @return what the handler returns, or 0 for a quarantined batch
/ @eg .qetl.job.stream.tolerant[`eg_job;{[t;x] 'boom};`fills;()]  / throws 'boom while trapping is 0b
.qetl.job.stream.tolerant:{[job;h;t;x]
    h:.qetl.job.stream.declared_first[job;h];
    if[not .qetl.job.stream.trapping; :h[t;x]];
    p:.qetl.job.stream.next_position[job];
    r:.[{(1b;x[y;z])}[h];(t;x);{(0b;x)}];
    if[first r; :last r];
    .qetl.job.stream.quarantine[job;t;p;last r;x];
    0}

/ Begin or end a catch-up: while on, tolerant quarantines and numbers batches.
/ @param on 1b to begin (the position counter restarts), 0b to end
/ @return the flag
/ @eg .qetl.job.stream.catching_up[`eg_job;0b]  / 0b
.qetl.job.stream.catching_up:{[job;on]
    if[on; .qetl.job.stream.catchup_position[job]:0];
    `.qetl.job.stream.trapping set on;
    on}

/ job -> the transport's `subscribed` function (start), for a job whose transport has one: what end_of_day asks.
.qetl.job.stream.subscribed_hook:(`symbol$())!()

/ What recovers the days a job missed: its restart's catch-up where it has a carry (while replaying) or a restore_from. For any other
/ job a restart reads no earlier day's log, so the rows of the missed days stay missing - `uqs job gaps` lists the days and the
/ backfill that refills each. The twin is not looked up here: a stream process loads only its own job, so no bounded worker is known to it.
/ @param job the streaming job's name
/ @return a string, the remedy
/ @eg .qetl.job.stream.gap_advice `eg_job
.qetl.job.stream.gap_advice:{[job]
    d:$[job in key .qetl.job.stream.jobs; .qetl.job.stream.def job; ()!()];
    $[$[count d; ((d`replay) and `carry in key d) or .qetl.job.stream.restores job; 0b];
        "Restart the job - its catch-up replays the days from the plant's logs";
        "A restart does not bring them back (this job has no carry and no restore_from, so it replays no earlier day): run `uqs job gaps ",string[job]," --last 7d` (longer for an older day), which lists the days and the backfill that refills each, or says that none does"]}

/ job -> the plant days it was found unsubscribed at, so a later one is news and the same one is not said twice.
.qetl.job.stream.unsubscribed_days:(`symbol$())!()

/ At the plant's end of day, BEFORE the carry snapshot: is the job subscribed to every table it reads? A table still in
/ resubscription backoff means the plant's roll was delivered to the job through the others, so it moves its day on, publishes
/ its snapshot and moves its marker while that table's rows of the day are missing - the loss would be silent and a restart
/ would not replay them. Such a job is marked gapped (.qetl.stream_health.gap), as a resubscription that found the plant rolled
/ is. Not asked during a replay, of a job whose transport has no `subscribed`, or of one already gapped; a hook that throws
/ is taken as subscribed.
/ @param dt the date that ended
/ @param job the streaming job's name
/ @return 1b when the job is gapped
/ @eg .qetl.job.stream.gap_unsubscribed[2026.10.09;`eg_job]  / 0b
.qetl.job.stream.gap_unsubscribed:{[dt;job]
    gapped:job in key .qetl.stream_health.gapped;
    if[.qetl.job.stream.replaying or not job in key .qetl.job.stream.subscribed_hook; :gapped];
    / start stores the hook enlisted (registry convention), which is the argument list .[;;] takes
    r:.[{(1b;x[])};.qetl.job.stream.subscribed_hook job;{(0b;x)}];
    if[$[first r; last r; 1b]; :gapped];
    / a job already gapped is still told of a LATER missed day (and of that one once): its reason grows, it is not said again
    seen:$[job in key .qetl.job.stream.unsubscribed_days; first .qetl.job.stream.unsubscribed_days job; `date$()];
    if[dt in seen; :1b];
    .qetl.job.stream.unsubscribed_days[job]:enlist seen,dt;
    why:"was not subscribed to every table when the plant's day ",string[dt]," ended - a table was still resubscribing, so the rows it missed and the state they carried are not applied. ",.qetl.job.stream.gap_advice[job],". Until then it publishes no carry snapshot and moves no end-of-day marker";
    .qetl.log.ch.err[`ipc;"end of day reached the job with a table unsubscribed - ",why;`job`date!(job;dt)];
    .qetl.stream_health.gap[job;$[gapped; (raze .qetl.stream_health.gapped job),"; also the plant's day ",string[dt]," ended with a table unsubscribed"; why]];
    1b}

/ At each beat: if the transport can say whether the job is still subscribed
/ and it is not, count a failed batch and warn, so the beat ends the job's
/ uptime session. A transport that cannot say (no `subscribed` key), or whose
/ answer throws, is taken as subscribed: this must never stop the beat.
/ @param job the streaming job's name
/ @param tr the transport
/ @return 1b when the job is subscribed (or it cannot be told)
/ @eg .qetl.job.stream.watch_subscription[`eg_job;()!()]  / 1b
.qetl.job.stream.watch_subscription:{[job;tr]
    if[not `subscribed in key tr; :1b];
    r:.[{(1b;x[])};enlist tr`subscribed;{(0b;x)}];
    ok:$[first r; last r; 1b];
    if[not ok;
        .[.qetl.stream_health.record;(job;0b;"not subscribed: the tickerplant subscription is inactive");::];
        .[{.qetl.log.ch.warn[`ipc;y;(enlist[`job]!enlist x),z]};(job;"subscription inactive - receiving nothing until it is re-established";()!());::]];
    ok}

\d .
