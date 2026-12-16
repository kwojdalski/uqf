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
.qetl.metrics.declared:`withheld_batches`withheld_rows`withheld_check`withheld_contract`withheld_undeclared`reordered_rows!`counter`counter`counter`counter`counter`counter

/ Seconds between flushes, as a timespan.
.qetl.metrics.period:0D00:00:30

/ This process's run: its start time in nanoseconds, as the streaming feeds stamp theirs, so a restart is a new one.
.qetl.metrics.run_id:`long$.z.p

/ One row per (job; name): the total so far and what the last flush sent (null: never sent a gauge).
.qetl.metrics.state:([job:`symbol$(); name:`symbol$()] total:`float$(); sent:`float$())

/ Where a flush sends its rows: a function of one table, or :: for nowhere.
.qetl.metrics.sink:(::)

/ Private: refuse a name that was not declared, or declared as the other kind.
/ @private
.qetl.metrics.require:{[nm;kind]
    if[not nm in key .qetl.metrics.declared; '"metrics: `",string[nm]," is not declared - declared: ",", " sv string key .qetl.metrics.declared];
    if[not kind=.qetl.metrics.declared nm; '"metrics: `",string[nm]," is a ",string[.qetl.metrics.declared nm],", not a ",string kind]}

/ Private: set a series' total, keeping what it last sent.
/ @private
.qetl.metrics.put:{[jb;nm;v]
    p:exec sent from .qetl.metrics.state where job=jb,name=nm;
    `.qetl.metrics.state upsert (jb;nm;v;first p,$[`counter=.qetl.metrics.declared nm; 0f; 0Nf]);
    v}

/ Add n to a counter.
/ @param jb the job the count belongs to
/ @param nm a declared counter
/ @param n how many, not negative
/ @return the counter's total for that job
/ @throws metrics: ... is not declared / is a gauge / n is negative
/ @eg .qetl.metrics.inc[`eg_job;`reordered_rows;0]  ->  0f
.qetl.metrics.inc:{[jb;nm;n]
    .qetl.metrics.require[nm;`counter];
    if[n<0; '"metrics: a counter only goes up, got ",string n];
    .qetl.metrics.put[jb;nm;n+exec sum total from .qetl.metrics.state where job=jb,name=nm]}

/ Set a gauge.
/ @param jb the job the value belongs to
/ @param nm a declared gauge
/ @param v its value now
/ @return the value
/ @throws metrics: ... is not declared / is a counter
/ @eg .qetl.metrics.declared`withheld_rows  ->  `counter
.qetl.metrics.gauge:{[jb;nm;v]
    .qetl.metrics.require[nm;`gauge];
    .qetl.metrics.put[jb;nm;`float$v]}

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
    out:flip `sym`job`run_id`name`delta`current!(n#.qetl.run.proc_name[];moved`job;n#.qetl.metrics.run_id;moved`name;delta;moved`total);
    .qetl.metrics.sink out;
    update sent:total from `.qetl.metrics.state where total<>sent;
    count out}
