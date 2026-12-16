/ horizon_reference.q - how a horizon job reads and keeps its reference rows (.qetl.job.stream.horizons, #945).
/ .
/ Split out of horizon.q, in the same namespace: what a reference key has reached, which events are
/ ready under the job's rule, and which reference rows are still of use. The shell (horizon.q) defines the
/ job and runs its batches and ticks; this file is the reference's side of them. Loaded straight after it.

\d .

/ Private: per reference key, the earliest and latest reference time held -
/ the anchor and how far the reference has advanced - and `ser`, the latest
/ reference time of EACH series of the key (a series is the retain_by columns:
/ a source's rows for the key, #1523). `hi` is the best of the series, so it
/ says the key has advanced when ONE source has; `ser` says whether every
/ source has.
/ @private
.qetl.job.stream.horizons.reach:{[d;hist]
    k:hist first d`by; rt:hist d`reference_time;
    g:group k;
    sg:group d[`retain_by]#hist;
    sk:(key sg) first d`by;
    sh:max each rt value sg;
    `lo`hi`ser!(min each rt g;max each rt g;(distinct sk)!{[sk;sh;k] sh where sk=k}[sk;sh] each distinct sk)}

/ Private: each pending event's reference keys - its legs, or its own key.
/ @private
.qetl.job.stream.horizons.legs_of:{[d;pending] $[`legs in key d; (d`legs) pending; enlist each pending first d`by]}

/ Private: each pending event's alternatives (any_of): a list of key lists, none where the job declares none.
/ @private
.qetl.job.stream.horizons.alts_of:{[d;pending] $[`any_of in key d; (d`any_of) pending; (count pending)#enlist ()]}

/ Private: each pending event's close (closes), 0Wp where the job declares none: the latest instant its horizons are read at.
/ @private
.qetl.job.stream.horizons.closes_of:{[d;pending] $[`closes in key d; (d`closes) pending; (count pending)#0Wp]}

/ Private: the reference rows a transform is handed for the ready events: with declared legs, only the rows of the
/ keys those events wait on (the same keys readiness checked), so a tick pays for its ready fills' syms and not for
/ every sym's buffer (#3102). A job with no legs gets the buffer whole: it has no declared key set to cut by.
/ @private
.qetl.job.stream.horizons.reference_for:{[d;hist;ready]
    if[not `legs in key d; :hist];
    ks:distinct raze (raze .qetl.job.stream.horizons.legs_of[d;ready]),raze raze .qetl.job.stream.horizons.alts_of[d;ready];
    hist where (hist first d`by) in ks}

/ Private: why each event is not ready under `reference - "" when it is.
/ An event is ready when every key it needs has an anchor at or before
/ event_time and has advanced to event_time + horizon. Two requirements wait
/ only until the wall-clock grace event_time + horizon + lateness, after
/ which nothing stamped earlier can still arrive, so a source that never
/ delivers cannot hold an event for ever:
/   - the reach back to event_time - lookback (#1524), and past the grace any
/     anchor at all (#3015): books that start inside the lookback, or only after
/     the event, leave the horizons they cannot answer unavailable, as the
/     backfill does, instead of holding the event until it expires
/   - every series of a key must have advanced to the horizon (#1523), not just
/     the best of them: a fast source passing the horizon says nothing of a
/     slower one still in flight. Every series held, not only those whose newest
/     book is within max_age of the horizon (#2455): a feed running further
/     behind than max_age still has books stamped inside it in flight. A source
/     that has stopped is held only until the grace, and only while retain keeps
/     a book of it
/   - a book stamped exactly at the horizon covers it only from the grace on: a
/     second update stamped the same instant may still be in flight, and the
/     backfill's as-of takes the last of them (#3149)
/ Each reason is a fixed text and the keys - never a timestamp - so the
/ expired ledger it is stored in as a symbol interns no symbol per event (#3149).
/ @private
.qetl.job.stream.horizons.not_ready:{[d;r;et;legs;caps;now]
    lo:r`lo; hi:r`hi; ser:r`ser;
    {[d;lo;hi;ser;now;t;ks;cap]
        ks:(),ks;
        absent:ks where not ks in key lo;
        if[count absent; :"no reference for ",", " sv string absent];
        / a horizon past its session's close is read at the close (#3573): the grace, the horizon and the reach are the close's
        capped:cap<t+d`horizon;
        h:$[capped; cap; t+d`horizon];
        grace:now>=h+d`lateness;
        early:$[grace; `symbol$(); ks where lo[ks]>t-d`lookback];
        if[count early; :"no ",string[d`reference_time]," at or before the lookback for ",", " sv string early];
        / a book stamped exactly at the horizon may not be the last one stamped then: until the grace it does not cover it
        / a closed session is covered whatever books arrived: no book is stamped at the close, and none can follow it
        closed:capped and grace;
        short:$[closed; `symbol$(); ks where $[grace; hi[ks]<h; hi[ks]<=h]];
        if[count short; :"reference has not reached the horizon for ",", " sv string short];
        behind:$[grace; `symbol$(); ks where {[h;s] any s<=h}[h] each ser ks];
        if[count behind; :"a source has not reached the horizon for ",", " sv string behind];
        ""}[d;lo;hi;ser;now]'[et;legs;caps]}

/ Private: why each pending event is not ready under the job's rule - "" when
/ it is. `wall` reads the plant clock, `reference` the reference's coverage,
/ `both` the wall first (it is the cheaper to explain: nothing can have
/ arrived yet) and then the coverage.
/ @private
.qetl.job.stream.horizons.why_not_ready:{[d;hist;pending;now]
    et:pending d`event_time;
    / a horizon past the session's close is due at the close (#3573)
    wall:{$[x;"";"horizon has not elapsed"]} each ((et+d`horizon)&.qetl.job.stream.horizons.closes_of[d;pending])<=now;
    if[`wall=d`ready_on; :wall];
    if[`reference=d`ready_on; :.qetl.job.stream.horizons.cover[d;hist;pending;now]];
    / `both: the coverage is asked only of the events the wall lets through - the rest are already explained, and under a
    / horizon of seconds against an expiry of minutes that is nearly the whole queue (#3102)
    go:where 0=count each wall;
    if[0=count go; :wall];
    @[wall;go;:;.qetl.job.stream.horizons.cover[d;hist;pending go;now]]}

/ Private: why each of the events is not covered by the reference - "" when it is (not_ready over the history's reach).
/ @private
.qetl.job.stream.horizons.cover:{[d;hist;pending;now]
    r:.qetl.job.stream.horizons.reach[d;hist];
    et:pending d`event_time;
    legs:.qetl.job.stream.horizons.legs_of[d;pending];
    caps:.qetl.job.stream.horizons.closes_of[d;pending];
    why:.qetl.job.stream.horizons.not_ready[d;r;et;legs;caps;now];
    if[not `any_of in key d; :why];
    / an event whose legs are covered and that names alternatives is ready when ANY one alternative is covered too
    alts:.qetl.job.stream.horizons.alts_of[d;pending];
    go:where (0=count each why) and 0<count each alts;
    if[0=count go; :why];
    @[why;go;:;{[f;d;r;now;t;l;a;c] rs:f[d;r;(count a)#t;l,/:a;(count a)#c;now]; $[any 0=count each rs; ""; first rs]}[.qetl.job.stream.horizons.not_ready;d;r;now]'[et go;legs go;alts go;caps go]]}

/ Private: the as-of-safe reference rows to keep, given the earliest instant
/ any pending event can still ask about (see the header).
/ @private
.qetl.job.stream.horizons.retain:{[d;hist;earliest]
    rt:hist d`reference_time;
    / 0Wn is "as of however old" (fx_markout's spec), the same as no max_age:
    / earliest-0Wn is the 1734 floor, which would evict nothing for ever (#1480)
    aged:$[`max_age in key d; d[`max_age]<0Wn; 0b];
    cutoff:$[aged; earliest-d`max_age; earliest];
    old:where rt<cutoff;
    if[0=count old; :hist];
    / with max_age a row below the cutoff is never an answer - except as the
    / anchor ready_on `reference needs (#959)
    if[aged and not .qetl.job.stream.horizons.reads_reference[d`ready_on]; :hist where rt>=cutoff];
    / the latest pre-cutoff row per key is still an as-of answer
    / by reference time, not arrival: out-of-order rows must not evict the true as-of row (#1283)
    o:old iasc rt old;
    / a series' anchor is only an ANSWER while it is within max_age; with max_age the
    / only anchor still needed is readiness's, one per `by` key, so a source that
    / stopped quoting does not keep its last book for ever (#1410) - and a series still
    / within its liveness window keeps its newest too, so a slow source is waited for (live_series)
    series:$[aged; (),d`by; d`retain_by];
    latest:o last each value group series#hist o;
    live:.qetl.job.stream.horizons.live_series[d;hist;o;earliest];
    hist asc distinct (til[count hist] except old),latest,live}

/ Private: with max_age, the newest row below the cutoff of each series (retain_by) that is still within its own
/ liveness window - the row readiness needs to keep waiting for a source (#3516). A venue that quotes less often than
/ lateness + max_age is not stale, it is slow: its previous book is all the buffer knows of it until the next one
/ arrives, and with it gone `a source has not reached the horizon` stops naming it and an event is scored without
/ it, where the backfill's as-of uses the book in flight. A series is live while its newest row is within
/ horizon + lateness + max_age of the earliest instant a pending event can ask about; beyond that it is a source
/ that has stopped, and goes (#1410's "for ever" does not return).
/ @private
.qetl.job.stream.horizons.live_series:{[d;hist;o;earliest]
    / the lookup only when the key is there: q evaluates both sides of `and`
    if[not `max_age in key d; :`long$()];
    if[0Wn=d`max_age; :`long$()];
    window:d[`horizon]+d[`lateness]+d`max_age;
    fresh:o where (hist[d`reference_time] o)>=earliest-window;
    if[0=count fresh; :`long$()];
    fresh last each value group (d`retain_by)#hist fresh}

/ Per job, how many reference rows arrived behind a newer row of their own series (LIVE-3).
.qetl.job.stream.horizons.reordered:(`symbol$())!`long$()

/ Count, and log, the reference rows of a batch that arrived out of order within their series (a source's rows
/ for one key, retain_by): stamped before a row of the same series already held or earlier in the batch. LIVE-3:
/ readiness reads how far each series has advanced, so an event already scored never saw such a row, where the
/ bounded twin's as-of uses it. Live cannot wait for a reordering nobody bounds; it names it instead.
/ @param name the job
/ @param d the job's declaration
/ @param x the reference rows of one batch, before they are buffered
/ @return how many arrived behind
/ @eg .qetl.job.stream.horizons.note_reordered[`eg;`retain_by`reference_time!(enlist `sym;`time);([] time:`timestamp$(); sym:`symbol$())]  ->  0
.qetl.job.stream.horizons.note_reordered:{[name;d;x]
    if[`keep in key d; x:x where (d`keep) x];
    if[0=count x; :0];
    rb:(),d`retain_by; rt:d`reference_time;
    held:@[get;` sv (.qetl.job.stream.namespace name),`history;{[e] ()}];
    at:x rt; g:group rb#x;
    / the newest row of the same series before each row of the batch, and the newest held
    cm:@[(count x)#0Np;raze value g;:;raze maxs each at value g];
    behind:at<cm;
    / a buffer shared with another job that read this batch first already ends with it (horizon_shared.q)
    if[98h=type held; if[all (cols held) in cols x; if[(count held)>=count x;
        if[((cols held)#x)~(neg count x)#held; held:(neg count x)_held]]]];
    if[98h=type held; if[count held;
        gh:group rb#held;
        behind:behind or at<((key gh)!max each (held rt) value gh) rb#x]];
    if[0=n:`long$sum behind; :0];
    .qetl.job.stream.horizons.reordered[name]:n+0^.qetl.job.stream.horizons.reordered name;
    f:.qetl.job.stream.horizons.mark_rescore[name;d;at where behind];
    .qetl.log.ch.warn[`transform;"reference rows arrived behind a newer row of their own source - an event already scored did not see them; the bounded twin's as-of does, so the scored events they could reach are marked for rescore";
        (enlist[`transform]!enlist name),`rows`rescore!(n;f)];
    n}

/ Mark the scored events a reordered book could have priced (LIVE-3). Live rows are published once and cannot be
/ withdrawn, so an event scored without a book the twin's as-of uses is marked in the job's `completed` ledger (`behind`
/ is the earliest such book's time) and `rescore` lists it: the window of those events is what a rebuild through the HDB
/ twin resolves. Conservative: a book at time tb can price a probe from event_time less the horizon (a probe is never
/ later than that) to event_time plus the job's lookback (older, it is past every freshness limit), so every scored event in
/ that band is marked, whichever series the book belongs to. Needs `identity`: without it there is no ledger of scored events, and nothing is marked.
/ @param name the job
/ @param d the job's declaration
/ @param tb the stamps of the reference rows that arrived behind
/ @return how many scored events were newly marked
/ @eg .qetl.job.stream.horizons.mark_rescore[`eg;`horizon`lookback!(0D00:00:10;0D00:00:05);0#0Np]  ->  0
.qetl.job.stream.horizons.mark_rescore:{[name;d;tb]
    cq:` sv (.qetl.job.stream.namespace name),`completed;
    c:@[get;cq;{[e] ()}];
    if[98h<>type c; :0];
    if[0=count c; :0];
    ts:asc tb; et:c`event_time;
    / the book times within [event_time - lookback; event_time + horizon]: the first of them, if any
    k:1+ts bin (et-d`lookback)-1;
    hit:((1+ts bin et+d`horizon)>k) and null c`behind;
    if[not any hit; :0];
    i:where hit;
    cq set @[c;`behind;:;@[c`behind;i;:;ts k i]];
    count i}

/ The scored events a reordered reference book could have priced, still waiting for the twin to rescore them (LIVE-3).
/ @param name the job
/ @return table id, event_time, behind (the earliest reordered book's time); empty for a job without identity
/ @eg .qetl.job.stream.horizons.rescore `no_such_job  ->  ()
.qetl.job.stream.horizons.rescore:{[name]
    c:@[get;` sv (.qetl.job.stream.namespace name),`completed;{[e] ()}];
    $[98h=type c; select id, event_time, behind from c where not null behind; ()]}

/ The earliest instant any of a job's pending events can still ask about, before its lookback: the oldest
/ pending event time, or, with nothing pending, one horizon before now; moved back by the job's lateness, since
/ a late event may be older than everything pending but not than now less the lateness. What a trim keeps
/ reference rows from.
/ @param d the job's declaration
/ @param left the event times of the events still pending
/ @param now the time it is judged at
/ @return a timestamp
/ @eg .qetl.job.stream.horizons.earliest_need[`horizon`lateness!(0D00:00:10;0D);2026.09.17D10:00:00 2026.09.17D10:00:05;2026.09.17D10:01:00]  ->  2026.09.17D10:00:00.000000000
.qetl.job.stream.horizons.earliest_need:{[d;left;now]
    earliest:$[count left; min left; now-d`horizon];
    if[d[`lateness]>0D; earliest:(earliest&now)-d`lateness];
    earliest}

\d .
