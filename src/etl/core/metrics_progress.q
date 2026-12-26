/ metrics_progress.q - where a job is, how far done and how fast: ONE definition (.qetl.metrics.progress, #3603).
/ .
/ progress reads job_metrics-shaped rows (job, run_id, name, item, current, time), IN THE ORDER THEY WERE WRITTEN, and
/ answers one row per job from the job's LATEST run: the one whose rows were written last. Not the one with the highest
/ run_id, which is a clock's: after a clock set back, a run from before it outranked every later one until it caught up. The same function runs in the process (.qetl.metrics.snapshot, over its own counters) and over the
/ rows a plant holds (the gateway runs it for `uqs job progress`), so the two cannot disagree about "how far done".
/ .
/ A BOUNDED job (it has a windows_planned gauge) gets pct_complete = (completed + failed) / planned and an ETA from the
/ windows' rate; a STREAMING job has no end, so it gets no percent and no ETA - only its lag, throughput and refusal
/ rate. Rates are over the run: its counter divided by the seconds from run_id (the run's start) to the newest row.
/ A last_beat or deadline gauge is in seconds since 2000.01.01, as q's clock counts them.
/ .
/ Loaded alone on gateway1, so it reads no other file of the ETL tree.

\d .

/ Seconds without a beat after which a job that is not done is `stalled, when the job published no stale_after of its own: a bounded
/ run's is 3 times its longest window so far, never under this (bounded_metrics.q); a stream's is 3 flush periods (metrics.q beat).
.qetl.metrics.stale_after:600f

/ How far ahead of this clock a beat may be stamped and still be believed: two hosts' clocks differ a little. One further
/ ahead was written before a clock was set back, so its age is unknown and it is no proof of life.
.qetl.metrics.ahead:60f

/ The counters progress reads. A flush sends these whether they moved or not (metrics.q), as it does a gauge: the rows a
/ reader takes are the last stretch's (`uqs job progress --last`), and a run whose windows failed before it read as 0.7 done.
.qetl.metrics.progress_counters:`windows_completed`windows_failed`rows_published`rows_out`rows_refused

/ The rows progress answers, none of them.
.qetl.metrics.progress_empty:([] job:`symbol$(); run_id:`long$(); kind:`symbol$(); state:`symbol$(); pct_complete:`float$(); eta_seconds:`float$(); rows_per_second:`float$(); refused_per_second:`float$(); lag_seconds:`float$(); last_beat_age_seconds:`float$(); deadline:`timestamp$(); past_deadline:`boolean$(); top_items:())

/ Private: the three largest items, as "name/item=total" joined by "; ". A whole total is written as one: `string` of a
/ float over 10 million is scientific (1.234568e+07).
/ @private
.qetl.metrics.top_items:{[last_of]
    / run_ended's item is the run's end state, not a breakdown
    items:`current xdesc select from (0!last_of) where not null item, name<>`run_ended;
    n:3&count items;
    "; " sv {string[x],"/",string[y],"=",$[z=floor z; string `long$z; string z]}'[n#items`name;n#items`item;n#items`current]}

/ Private: one job's progress from its rows.
/ @private
.qetl.metrics.progress_job:{[jb;r]
    run:last r`run_id;
    r:select from r where run_id=run;
    last_of:select current:last current,time:last time by name,item from r;
    w:exec name!current from last_of where null item;
    g:{[w;n] $[n in key w; w n; 0Nf]};
    elapsed:(`float$(max r`time)-`timestamp$run)%1e9;
    per:{[n;e] $[(e>0) and not null n; n%e; 0Nf]};
    planned:g[w;`windows_planned];
    bounded:not null planned;
    done:(0f^g[w;`windows_completed])+0f^g[w;`windows_failed];
    / the refused count is written by item (check, contract, undeclared): its rows add up
    rr:exec current from last_of where name=`rows_refused,not null item;
    refused:$[`rows_refused in key w; w`rows_refused; count rr; sum rr; 0Nf];
    now:(`float$.z.p)%1e9;
    beat:g[w;`last_beat];
    ahead:beat>now+.qetl.metrics.ahead;
    age:$[(null beat) or ahead; 0Nf; 0f|now-beat];
    dl:g[w;`deadline];
    / a bounded run's end state, published with its last beat; an older one is a previous run's in this process
    lb:max exec time from last_of where name=`last_beat;
    ended:first exec item from last_of where name=`run_ended, not null item, time>=lb;
    owed:0f<0f^g[w;`reactions_owed];
    complete:bounded and done>=planned;
    finished:complete or not null ended;
    / owed reactions leave the derived data stale: `partial, which the status file reads as failed (#632)
    state:$[not null ended; $[ended in `completed`idle; $[owed; `failed; `done]; ended=`stopped; `stopped; `failed];
        complete; $[owed or 0f<0f^g[w;`windows_failed]; `failed; `done];
        ahead or (not null age) and age>$[null s:g[w;`stale_after]; .qetl.metrics.stale_after; s]; `stalled; `running];
    pct:$[bounded; $[planned>0; done%planned; 1f]; 0Nf];
    eta:$[complete; 0f; finished; 0Nf; bounded and (done>0) and elapsed>0; (planned-done)*elapsed%done; 0Nf];
    top:.qetl.metrics.top_items last_of;
    `job`run_id`kind`state`pct_complete`eta_seconds`rows_per_second`refused_per_second`lag_seconds`last_beat_age_seconds`deadline`past_deadline`top_items!(
        jb;run;$[bounded;`bounded;`streaming];state;pct;eta;
        per[g[w;$[bounded;`rows_published;`rows_out]];elapsed];
        $[bounded; 0Nf; per[refused;elapsed]];
        g[w;$[bounded;`cursor_lag_seconds;`lag_seconds]];
        age;
        $[null dl; 0Np; `timestamp$`long$dl*1e9];
        (not null dl) and (not finished) and now>dl;
        top)}

/ Where each job is, from its latest run's rows.
/ @param rows a table of job, run_id, name, item, current and time, oldest written first - job_metrics rows, or .qetl.metrics.state's
/ @return one row per job: kind (`bounded or `streaming), state (`running, `stalled, `done, `failed or `stopped), pct_complete and eta_seconds (null for a streaming job), rows_per_second, refused_per_second, lag_seconds, last_beat_age_seconds (null when there is no beat, or it is stamped in the future), deadline, past_deadline and top_items
/ @eg count .qetl.metrics.progress .qetl.metrics.progress_empty  ->  0
.qetl.metrics.progress:{[rows]
    if[0=count rows; :.qetl.metrics.progress_empty];
    (uj/) {[rows;jb] enlist .qetl.metrics.progress_job[jb;select from rows where job=jb]}[rows] each distinct rows`job}

\d .
