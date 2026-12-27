/ metrics.q - job counters that leave the process (.qetl.metrics, #3597).
/ .
/ A job's counts used to live in log lines and in process variables, so nothing outside
/ the process could ask "how many rows did that job withhold yesterday". This file keeps
/ them as (job; name) series and, on TorQ's timer, publishes the ones that moved as rows
/ of the plant table job_metrics (src/etl/plant_tables.q).
/ .
/ NAMES ARE DECLARED UP FRONT, in .qetl.metrics.registry (core series, and a job's own from its `metrics` key): a mistyped
/ name is refused, naming the declared ones, instead of starting a series nobody reads.
/ .
/ A COUNTER that moved publishes the DELTA since its last flush and its running total (one progress reads, every flush); a GAUGE publishes
/ its current value and a null delta. A restart starts every total at zero and takes a new
/ run_id, so a consumer sums deltas per run_id and nothing is counted twice.
/ .
/ Publishing is a hook, .qetl.metrics.sink, because src/ never calls .qtorq: the TorQ
/ process script sets it and schedules .qetl.metrics.flush. With no sink (plain q, a
/ test) flush publishes nothing and keeps nothing pending. A sink that throws leaves
/ the deltas to be sent again by the next flush: an under-claim, never an over-claim.

\d .

/ The registry of series: one row per (job; name), null job for a CORE series every job may count, a job's own name for one
/ its declaration added (its `metrics` key). `kind` is `counter or `gauge, `unit what one is of (rows, windows, seconds), `about
/ what it means. Add a series with define (core) or define_for (a job's) before counting it.
.qetl.metrics.registry:([job:`symbol$(); name:`symbol$()] kind:`symbol$(); unit:`symbol$(); about:())

/ Private: refuse a series spec that is not a dict of kind (`counter or `gauge), unit (a symbol) and about (a non-empty string).
/ @private
.qetl.metrics.check_spec:{[nm;spec]
    who:"metrics: ",string nm;
    if[not 99h=type spec; 'who," needs a dict of kind, unit and about"];
    / inline, not .qetl.declared.refuse_unknown: declared.q loads after this file (src/etl/init.q)
    if[count u:(key spec) except `kind`unit`about; 'who," declares ",(", " sv string u),", which a metric does not take - the keys are kind, unit, about"];
    if[not all `kind`unit`about in key spec; 'who," needs a dict of kind, unit and about"];
    if[not spec[`kind] in `counter`gauge; 'who,"'s kind must be `counter or `gauge"];
    if[not -11h=type spec`unit; 'who,"'s unit must be a symbol"];
    if[not (10h=type spec`about) and 0<count spec`about; 'who,"'s about must be a non-empty string"];
    nm}

/ Refuse a job's `metrics` declaration that define_job would refuse, registering nothing: how a define checks it early.
/ @param jb the job
/ @param decl a dict of series name to its spec
/ @return the names
/ @throws metrics: ... when decl is not a dict or a spec is malformed
/ @eg .qetl.metrics.check_job[`eg_job;()!()]  ->  `symbol$()
.qetl.metrics.check_job:{[jb;decl]
    if[not 99h=type decl; '"metrics: ",string[jb],"'s metrics must be a dict of series name to kind, unit and about"];
    .qetl.metrics.check_spec'[key decl;value decl]; `symbol$key decl}

/ Register a series for a job, or for every job when the job is null.
/ @param jb the job whose own series this is, or ` for a core one
/ @param nm the series' name
/ @param spec a dict of kind (`counter or `gauge), unit (a symbol) and about (a non-empty string)
/ @return the name
/ @throws metrics: ... when spec lacks a key, has a bad kind, unit or about, or the name is already held as the other kind
/ @eg .qetl.metrics.define_for[`eg_job;`eg_seen;`kind`unit`about!(`counter;`rows;"rows the example saw")]  ->  `eg_seen
.qetl.metrics.define_for:{[jb;nm;spec]
    .qetl.metrics.check_spec[nm;spec];
    held:exec kind from .qetl.metrics.registry where (name=nm)&(job=jb)|null job;
    if[any held<>spec`kind; '"metrics: ",string[nm]," is already declared as a ",string[first held],", not a ",string spec`kind];
    `.qetl.metrics.registry upsert (jb;nm;spec`kind;spec`unit;spec`about);
    nm}

/ Register a core series: one every job may count.
/ @param nm the series' name
/ @param spec a dict of kind, unit and about, as define_for takes
/ @return the name
/ @throws metrics: ... as define_for
/ @eg .qetl.metrics.define[`eg_core;`kind`unit`about!(`gauge;`rows;"an example")]  ->  `eg_core
.qetl.metrics.define:{[nm;spec] .qetl.metrics.define_for[`;nm;spec]}

/ Register the series a job's declaration names under its `metrics` key.
/ @param jb the job
/ @param decl a dict of series name to its spec (kind, unit, about); empty for none
/ @return the names registered
/ @throws metrics: ... as define_for, or when decl is not a dict
/ @eg .qetl.metrics.define_job[`eg_job;()!()]  ->  `symbol$()
.qetl.metrics.define_job:{[jb;decl]
    .qetl.metrics.check_job[jb;decl];
    .qetl.metrics.define_for[jb]'[key decl;value decl]; `symbol$key decl}

/ the core names, in registration order
.qetl.metrics.core:{.qetl.metrics.define[x 0;`kind`unit`about!x 1 2 3]} each (
    (`withheld_batches;`counter;`batches;"batches a publish check or the plant contract withheld, whole or in part");
    (`withheld_rows;`counter;`rows;"rows those batches held");
    (`withheld_check;`counter;`batches;"batches withheld by the job's own publish check");
    (`withheld_contract;`counter;`batches;"batches withheld by the plant's contract for the table");
    (`withheld_undeclared;`counter;`batches;"batches for a table the job does not declare in outputs");
    (`reordered_rows;`counter;`rows;"rows whose book arrived behind a later one of the same sym");
    (`markout_excluded;`counter;`fills;"fills left out of a markout, by reason (item)");
    (`rows_in;`counter;`rows;"rows handed to the job's batch handler");
    (`rows_out;`counter;`rows;"rows the job published");
    (`rows_refused;`counter;`rows;"rows the job withheld, by reason (item)");
    (`batches;`counter;`batches;"batches handed to the job's batch handler");
    (`lag_seconds;`gauge;`seconds;"how far behind the clock the latest batch's newest row was");
    (`last_beat;`gauge;`seconds;"when the job last showed life, in seconds since 2000.01.01");
    (`stale_after;`gauge;`seconds;"seconds without a beat after which the job reads stalled: 3 flush periods for a stream, 3 longest windows (at least 10 minutes) for a run");
    (`deadline;`gauge;`seconds;"when the run's max_duration passes, in seconds since 2000.01.01");
    (`windows_planned;`gauge;`windows;"windows the run planned");
    (`windows_completed;`counter;`windows;"windows the run completed");
    (`windows_failed;`counter;`windows;"windows the run gave up on");
    (`rows_fetched;`counter;`rows;"rows the run fetched from its source");
    (`rows_published;`counter;`rows;"rows the run published");
    (`cursor_lag_seconds;`gauge;`seconds;"how far behind the clock the run's cursor is");
    (`reactions_owed;`gauge;`reactions;"reactions the run owes after publishing");
    (`run_ended;`gauge;`runs;"1 once the run has ended, under its end state (item): completed, idle, partial, failed or stopped"))

/ Seconds between flushes, as a timespan.
.qetl.metrics.period:0D00:00:30

/ This process's run: its start time in nanoseconds, as the streaming feeds stamp theirs, so a restart is a new one.
.qetl.metrics.run_id:`long$.z.p

/ A series may carry an ITEM (a venue, a sym, a reason): inc_item and gauge_item name it, and the plain inc and
/ gauge are the null item. A breakdown is read by item; the null-item row is the job's whole.
/ One row per (job; name; item): the total so far and what the last flush sent (null: never sent).
.qetl.metrics.state:([job:`symbol$(); name:`symbol$(); item:`symbol$()] total:`float$(); sent:`float$())

/ Where a flush sends its rows: a function of one table, or :: for nowhere.
.qetl.metrics.sink:(::)

/ The kind of a job's series, its own first and then a core one; null for none.
/ @param jb the job
/ @param nm the series' name
/ @return `counter, `gauge or the null symbol
/ @eg .qetl.metrics.kind_of[`eg_job;`rows_in]  ->  `counter
.qetl.metrics.kind_of:{[jb;nm]
    k:exec kind from .qetl.metrics.registry where (name=nm)&(job=jb)|null job;
    $[count k; first k; `]}

/ Private: refuse a name that was not declared for the job (its own or core), or declared as the other kind.
/ @private
.qetl.metrics.require:{[jb;nm;kind]
    k:.qetl.metrics.kind_of[jb;nm];
    if[null k; '"metrics: `",string[nm]," is not declared - declared: ",", " sv string exec name from .qetl.metrics.registry where (job=jb)|null job];
    if[not kind=k; '"metrics: `",string[nm]," is a ",string[k],", not a ",string kind]}

/ Private: set a series' total, keeping what it last sent: null for a new one, so its first flush sends it even at 0 (a
/ dry run's rows_published, a clean run's windows_failed were never published).
/ @private
.qetl.metrics.put:{[jb;nm;it;v]
    p:exec sent from .qetl.metrics.state where job=jb,name=nm,item=it;
    `.qetl.metrics.state upsert (jb;nm;it;v;first p,0Nf);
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
    .qetl.metrics.require[jb;nm;`counter];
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
/ @eg .qetl.metrics.kind_of[`eg_job;`withheld_rows]  ->  `counter
.qetl.metrics.gauge_item:{[jb;nm;it;v]
    .qetl.metrics.require[jb;nm;`gauge];
    .qetl.metrics.put[jb;nm;it;`float$v]}

/ Set a gauge.
/ @param jb the job the value belongs to
/ @param nm a declared gauge
/ @param v its value now
/ @return the value
/ @throws metrics: ... is not declared / is a counter
/ @eg .qetl.metrics.kind_of[`eg_job;`withheld_rows]  ->  `counter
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

/ One job's total of a counter since the process started: what a job's own publish moved, not what another job's did
/ while the publish ran (a local plant delivers a downstream job's batches inside it).
/ @param jb the job
/ @param nm a declared counter
/ @return the total, a long
/ @eg .qetl.metrics.total_of[`eg_job;`withheld_batches]  ->  0
.qetl.metrics.total_of:{[jb;nm]
    .qetl.metrics.require[jb;nm;`counter];
    `long$exec sum total from .qetl.metrics.state where job=jb,name=nm}

/ A counter's total over every job since the process started (a flush never lowers it). The
/ publish seams read it to see that a batch was withheld during a call.
/ @param nm a declared counter
/ @return the total, a long
/ @eg .qetl.metrics.total`reordered_rows  ->  0
.qetl.metrics.total:{[nm]
    / a counter some job declared, or a core one
    if[not `counter in exec kind from .qetl.metrics.registry where name=nm; .qetl.metrics.require[`;nm;`counter]];
    `long$exec sum total from .qetl.metrics.state where name=nm}

/ Publish the counters that moved since the last flush, those progress reads and every gauge, through .qetl.metrics.sink. A gauge is a
/ reading, sent each flush: sent once, a run older than `job progress --last` lost its windows_planned and read as a stream.
/ A counter that has not moved goes with a delta of 0, so a sum of deltas is what it was.
/ @return the rows sent
/ @eg .qetl.metrics.flush[]  ->  0
.qetl.metrics.flush:{[]
    t:0!.qetl.metrics.state;
    counter:`counter=.qetl.metrics.kind_of'[t`job;t`name];
    go:(not counter) or (t[`total]<>t`sent) or t[`name] in .qetl.metrics.progress_counters;
    moved:t where go;
    if[0=count moved; :0];
    if[(::)~.qetl.metrics.sink; update sent:total from `.qetl.metrics.state; :0];
    n:count moved;
    delta:?[counter where go; (moved`total)-0f^moved`sent; n#0Nf];
    out:flip `sym`job`run_id`name`item`delta`current!(n#.qetl.run.proc_name[];moved`job;n#.qetl.metrics.run_id;moved`name;moved`item;delta;moved`total);
    .qetl.metrics.sink out;
    / what was sent, not the totals now: a count the sink itself caused goes with the next flush. Whole rows: PeachQ's
    / upsert of some columns nulls the others.
    k:`job`name`item#moved;
    `.qetl.metrics.state upsert k,'([] total:(.qetl.metrics.state k)`total; sent:moved`total);
    count out}

/ This process's counters, and where every job in it stands.
/ @return a dict of process (its name), at (the time), counters (each series: job, name, item, total) and jobs (.qetl.metrics.progress over them)
/ @eg count .qetl.metrics.snapshot[]  ->  4
.qetl.metrics.snapshot:{[]
    t:0!.qetl.metrics.state;
    rows:select job,run_id:.qetl.metrics.run_id,name,item,current:total,time:.z.p from t;
    `process`at`counters`jobs!(.qetl.run.proc_name[];.z.p;select job,name,item,total from t;.qetl.metrics.progress rows)}

/ The snapshot as JSON at full precision: .j.j writes floats at the display precision (\P, 7 digits), so a total of
/ 12345678 read 12345680 and a last_beat was 13 s off.
/ @return the JSON text
/ @eg 10h=type .qetl.metrics.snapshot_json[]  ->  1b
.qetl.metrics.snapshot_json:{[]
    p:system"P"; system"P 0";
    r:@[.j.j;.qetl.metrics.snapshot[];{[p;e] system"P ",string p; 'e}[p]];
    system"P ",string p;
    r}

/ Show a job's life: set its last_beat to now, in seconds since 2000.01.01 (a float holds them exactly).
/ @param jb the job
/ @return the beat
/ @eg .qetl.metrics.touch[`eg_job]>0f  ->  1b
.qetl.metrics.touch:{[jb] .qetl.metrics.gauge[jb;`last_beat;(`long$.z.p)%1000000000]}

/ A job's regular beat: its life, and how long without one reads it as stalled - three times the slower of the flush period
/ and its own beat period, which is handed in so this file reads no job module.
/ @param jb the job
/ @param every the job's beat period, a timespan
/ @return the beat
/ @eg .qetl.metrics.beat[`eg_job;0D00:01]>0f  ->  1b
.qetl.metrics.beat:{[jb;every]
    .qetl.metrics.gauge[jb;`stale_after;3*(`long$.qetl.metrics.period|every)%1000000000];
    .qetl.metrics.touch jb}

/ Count what the framework sees of a streaming job, never throwing: a batch handed to its handler (`rows_in`, `batches`, the
/ lag of its newest row) or rows it published (`rows_out`). A metric must not fail the batch it describes.
/ @param jb the job
/ @param what `in or `out
/ @param n rows
/ @param lag seconds the newest row is behind the clock, null when unknown
/ @return 1b
/ @eg .qetl.metrics.stream[`eg_job;`out;0;0n]  ->  1b
.qetl.metrics.stream:{[jb;what;n;lag]
    .[{[jb;what;n;lag]
        $[what=`in; [.qetl.metrics.inc[jb;`rows_in;n]; .qetl.metrics.inc[jb;`batches;1]; if[not null lag; .qetl.metrics.gauge[jb;`lag_seconds;lag]]];
          .qetl.metrics.inc[jb;`rows_out;n]];
        .qetl.metrics.touch jb};(jb;what;n;lag);{[e] 0b}];
    1b}

/ TorQ monitor checks (scripts/torqconfig rows, stack/monitor_checks.py): each is run on a job's process and answers 1b while healthy,
/ the form TorQ's `truefalse` result checker reads. A process holding no job answers 1b.
/ @return 0b when a job in this process has stopped beating (its last_beat is older than .qetl.metrics.stale_after)
/ @eg .qetl.metrics.beat_ok[]  ->  1b
.qetl.metrics.beat_ok:{[] not any `stalled=(.qetl.metrics.snapshot[]`jobs)`state}

/ @return 0b when a job in this process is past its deadline and not finished
/ @eg .qetl.metrics.deadline_ok[]  ->  1b
.qetl.metrics.deadline_ok:{[] not any (.qetl.metrics.snapshot[]`jobs)`past_deadline}
