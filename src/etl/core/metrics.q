/ metrics.q - job counters that leave the process (.qetl.metrics, #3597).
/ .
/ A job's counts used to live in log lines and in process variables, so nothing outside
/ the process could ask "how many rows did that job withhold yesterday". This file keeps
/ them as (job; name) series and, on TorQ's timer, publishes the ones that moved as rows
/ of the plant table job_metrics (src/etl/plant_tables.q).
/ .
/ NAMES ARE DECLARED UP FRONT, in .qetl.metrics.declared: a mistyped name is refused,
/ naming the declared ones, instead of starting a series nobody reads.
/ .
/ A COUNTER publishes the DELTA since its last flush and its running total; a GAUGE publishes
/ its current value and a null delta. A restart starts every total at zero and takes a new
/ run_id, so a consumer sums deltas per run_id and nothing is counted twice.
/ .
/ Publishing is a hook, .qetl.metrics.sink, because src/ never calls .qtorq: the TorQ
/ process script sets it and schedules .qetl.metrics.flush. With no sink (plain q, a
/ test) flush publishes nothing and keeps nothing pending. A sink that throws leaves
/ the deltas to be sent again by the next flush: an under-claim, never an over-claim.

\d .

/ The metric names, each a counter or a gauge. Add a name here before counting it.
.qetl.metrics.declared:`withheld_batches`withheld_rows`withheld_check`withheld_contract`withheld_undeclared`reordered_rows`markout_excluded`windows_completed`windows_failed`rows_fetched`rows_published`windows_planned`reactions_owed`cursor_lag_seconds`last_beat!`counter`counter`counter`counter`counter`counter`counter`counter`counter`counter`counter`gauge`gauge`gauge`gauge

/ Seconds between flushes, as a timespan.
.qetl.metrics.period:0D00:00:30

/ This process's run: its start time in nanoseconds, as the streaming feeds stamp theirs, so a restart is a new one.
.qetl.metrics.run_id:`long$.z.p

/ A series may carry an ITEM (a venue, a sym, a reason): inc_item and gauge_item name it, and the plain inc and
/ gauge are the null item. A breakdown is read by item; the null-item row is the job's whole.
/ One row per (job; name; item): the total so far and what the last flush sent (null: never sent a gauge).
.qetl.metrics.state:([job:`symbol$(); name:`symbol$(); item:`symbol$()] total:`float$(); sent:`float$())

/ Where a flush sends its rows: a function of one table, or :: for nowhere.
.qetl.metrics.sink:(::)

/ Private: refuse a name that was not declared, or declared as the other kind.
/ @private
.qetl.metrics.require:{[nm;kind]
    if[not nm in key .qetl.metrics.declared; '"metrics: `",string[nm]," is not declared - declared: ",", " sv string key .qetl.metrics.declared];
    if[not kind=.qetl.metrics.declared nm; '"metrics: `",string[nm]," is a ",string[.qetl.metrics.declared nm],", not a ",string kind]}

/ Private: set a series' total, keeping what it last sent.
/ @private
.qetl.metrics.put:{[jb;nm;it;v]
    p:exec sent from .qetl.metrics.state where job=jb,name=nm,item=it;
    `.qetl.metrics.state upsert (jb;nm;it;v;first p,$[`counter=.qetl.metrics.declared nm; 0f; 0Nf]);
    v}

/ Add n to a counter, under an item.
/ @param jb the job the count belongs to
/ @param nm a declared counter
/ @param it the item (a reason, a venue), a symbol
/ @param n how many, not negative
/ @return the counter's total for that job and item
/ @throws metrics: ... is not declared / is a gauge / n is negative
/ @eg .qetl.metrics.inc_item[`eg_job;`markout_excluded;`no_quote;0]  ->  0f
.qetl.metrics.inc_item:{[jb;nm;it;n]
    .qetl.metrics.require[nm;`counter];
    if[n<0; '"metrics: a counter only goes up, got ",string n];
    .qetl.metrics.put[jb;nm;it;n+exec sum total from .qetl.metrics.state where job=jb,name=nm,item=it]}

/ Add n to a counter.
/ @param jb the job the count belongs to
/ @param nm a declared counter
/ @param n how many, not negative
/ @return the counter's total for that job
/ @throws metrics: ... is not declared / is a gauge / n is negative
/ @eg .qetl.metrics.inc[`eg_job;`reordered_rows;0]  ->  0f
.qetl.metrics.inc:{[jb;nm;n] .qetl.metrics.inc_item[jb;nm;`;n]}

/ Set a gauge, under an item.
/ @param jb the job the value belongs to
/ @param nm a declared gauge
/ @param it the item, a symbol
/ @param v its value now
/ @return the value
/ @throws metrics: ... is not declared / is a counter
/ @eg .qetl.metrics.declared`withheld_rows  ->  `counter
.qetl.metrics.gauge_item:{[jb;nm;it;v]
    .qetl.metrics.require[nm;`gauge];
    .qetl.metrics.put[jb;nm;it;`float$v]}

/ Set a gauge.
/ @param jb the job the value belongs to
/ @param nm a declared gauge
/ @param v its value now
/ @return the value
/ @throws metrics: ... is not declared / is a counter
/ @eg .qetl.metrics.declared`withheld_rows  ->  `counter
.qetl.metrics.gauge:{[jb;nm;v] .qetl.metrics.gauge_item[jb;nm;`;v]}

/ Count each non-null symbol of a list as an item of a counter, for the job the log context names (its worker or job, else
/ `process): how a transform counts the reasons it left rows out without knowing which job runs it.
/ @param nm a declared counter
/ @param items symbols, null where nothing happened
/ @return the number of items counted
/ @eg .qetl.metrics.count_items[`markout_excluded;`symbol$()]  ->  0
.qetl.metrics.count_items:{[nm;items]
    c:count each group items where not null items;
    ctx:.qetl.log.context;
    jb:$[`worker in key ctx; ctx`worker; `job in key ctx; ctx`job; `process];
    {[jb;nm;r;n] .qetl.metrics.inc_item[jb;nm;r;n]}[jb;nm]'[key c;value c];
    sum 0,value c}

/ A counter's total over every job since the process started (a flush never lowers it). The
/ publish seams read it to see that a batch was withheld during a call.
/ @param nm a declared counter
/ @return the total, a long
/ @eg .qetl.metrics.total`reordered_rows  ->  0
.qetl.metrics.total:{[nm]
    .qetl.metrics.require[nm;`counter];
    `long$exec sum total from .qetl.metrics.state where name=nm}

/ Publish the series that moved since the last flush, through .qetl.metrics.sink.
/ @return the rows sent
/ @eg .qetl.metrics.flush[]  ->  0
.qetl.metrics.flush:{[]
    moved:select from (0!.qetl.metrics.state) where total<>sent;
    if[0=count moved; :0];
    if[(::)~.qetl.metrics.sink; update sent:total from `.qetl.metrics.state; :0];
    n:count moved;
    delta:?[`counter=.qetl.metrics.declared moved`name; (moved`total)-moved`sent; n#0Nf];
    out:flip `sym`job`run_id`name`item`delta`current!(n#.qetl.run.proc_name[];moved`job;n#.qetl.metrics.run_id;moved`name;moved`item;delta;moved`total);
    .qetl.metrics.sink out;
    update sent:total from `.qetl.metrics.state where total<>sent;
    count out}
