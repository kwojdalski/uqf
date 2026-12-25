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

/ A job's handler for a catch-up: the handler, with an error quarantined and
/ not re-raised while trapping is 1b, and the handler exactly as it is
/ otherwise (live batches keep their own semantics).
/ @param job the streaming job's name
/ @param h the handler, a function of (table; rows)
/ @param t the table
/ @param x the rows
/ @return what the handler returns, or 0 for a quarantined batch
/ @eg .qetl.job.stream.tolerant[`eg_job;{[t;x] 'boom};`fills;()]  / throws 'boom while trapping is 0b
.qetl.job.stream.tolerant:{[job;h;t;x]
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

/ What recovers the days a job missed: its restart's catch-up where it has a carry (while replaying) or a restore_from, and
/ otherwise nothing - the restart reads no earlier day's log - so the bounded twin's exact backfill, or the word that none refills it.
/ @param job the streaming job's name
/ @param from_day the first day missed
/ @param to_day the day after the last one missed
/ @return a string, the remedy
/ @eg .qetl.job.stream.gap_advice[`eg_job;2026.10.08;2026.10.10]
.qetl.job.stream.gap_advice:{[job;from_day;to_day]
    d:$[job in key .qetl.job.stream.jobs; .qetl.job.stream.def job; ()!()];
    if[$[count d; ((d`replay) and `carry in key d) or .qetl.job.stream.restores job; 0b]; :"Restart the job - its catch-up replays the days from the plant's logs"];
    tw:@[.qetl.uptime.twins;job;{[e] `symbol$()}];
    stay:" The gap stays reported across restarts until it is cleared (.qetl.stream_health.clear_gap, or remove ",@[.qetl.stream_health.gap_path;job;{[e] "its stream_gap file"}],")";
    $[count tw;
        "A restart replays nothing for this job (no carry, no restore_from); refill the days with: uqs job backfill ",string[first tw]," --from ",ssr[string from_day;".";"-"]," --to ",ssr[string to_day;".";"-"],"; or run `uqs job gaps ",string[job],"` for the ranges with the source version.",stay;
        "A restart replays nothing for this job (no carry, no restore_from) and no bounded twin refills it: the rows of those days stay missing.",stay]}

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
    if[job in key .qetl.stream_health.gapped; :1b];
    if[.qetl.job.stream.replaying or not job in key .qetl.job.stream.subscribed_hook; :0b];
    / start stores the hook enlisted (registry convention), which is the argument list .[;;] takes
    r:.[{(1b;x[])};.qetl.job.stream.subscribed_hook job;{(0b;x)}];
    if[$[first r; last r; 1b]; :0b];
    why:"was not subscribed to every table when the plant's day ",string[dt]," ended - a table was still resubscribing, so the rows it missed and the state they carried are not applied. ",.qetl.job.stream.gap_advice[job;dt;dt+1],". Until then it publishes no carry snapshot and moves no end-of-day marker";
    .qetl.log.ch.err[`ipc;"end of day reached the job with a table unsubscribed - ",why;`job`date!(job;dt)];
    .qetl.stream_health.gap[job;why];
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
