/ job_facts.q - the deployment facts every job declaration takes the same way,
/ whichever shell or kind declares it (#2115, #2116).
/ .
/ procname, the TorQ process that runs a job: a symbol defaulting to <job>1,
/ held by at most one declared job across the bounded and streaming registries,
/ checked at declaration. lateness, how late a row may arrive in an event-time
/ kind (bars, rolling, horizon): one name, one default rule. owns, which rows of a
/ shared output plant table are a kind's own (bars, rolling, #3153).
/ .
/ Loaded before bounded_worker.q, which calls the procname functions at
/ define time; they read the two registries only when called, so neither
/ shell has to be loaded first.

\d .

/ The process a job runs in when its declaration does not name one: `<name>1.
/ Both shells default it, so the same declaration means the same in either
/ (#2115). Kinds that build a streaming declaration call this too, so they
/ forward the name define would have resolved.
/ @param name the job's name
/ @return the default procname, e.g. `demo_markout1
/ @eg .qetl.job.default_procname `demo_markout  ->  `demo_markout1
.qetl.job.default_procname:{[name] `$string[name],"1"}

/ The procname a declaration runs under: the one it names, else the default.
/ @param name the job's name
/ @param decl the declaration dict
/ @return the declared procname, or the default when none is declared
/ @eg .qetl.job.procname_of[`demo_markout;()!()]  ->  `demo_markout1
.qetl.job.procname_of:{[name;decl]
    $[`procname in key decl; decl`procname; .qetl.job.default_procname name]}

/ Refuse a job name q would register but nothing else can read. A name is
/ `[a-zA-Z_][a-zA-Z0-9_]*`, the set uqs's declaration reader recognises: a dot is
/ q's namespace separator (`zz.dot` would sit at .qpipe.job.zz.dot, which uqs
/ reads as job `zz`), and a dash or a leading digit is not a namespace segment
/ at all (#2935).
/ @param who the error prefix, e.g. "define: demo_markout"
/ @param name the job's name
/ @return the name
/ A name starting etl_ is the framework's: the ledgers' mutexes (etl_runs,
/ etl_coverage, ...) share the status directory with worker instance locks, so a
/ worker named etl_runs held the run ledger's mutex for its whole run (#3404).
/ @throws error when the name is not a plain identifier, or starts etl_ in any case
/ @eg .qetl.job.refuse_name["define: demo_markout";`demo_markout]  ->  `demo_markout
.qetl.job.refuse_name:{[who;name]
    s:string name;
    if[not $[-11h=type name; $[count s; (first[s] in .Q.a,.Q.A,"_") and all s in .Q.an,"_"; 0b]; 0b];
        'who,"'s name must be a plain identifier - letters, digits and underscores, not starting with a digit. A dot is q's namespace separator, so a dotted name registers in one place and is read as another by uqs"];
    / in any case: on a case-insensitive filesystem Etl_runs.lock is etl_runs.lock
    if[(lower s) like "etl_*";
        'who,"'s name starts etl_, which the framework's ledgers use (etl_runs, etl_coverage, ...): their mutexes share the status directory with a worker's instance lock - name it something else"];
    name}

/ Resolve a job's procname and refuse it when another job already runs there.
/ One rule for both shells (#2115): a symbol, defaulting to `<name>1`, held by
/ at most one declared job ACROSS the bounded and streaming registries - the
/ uqs process registry merges them, so a clash between a worker and a feed
/ is the same mistake as one between two workers. Checked at declaration
/ rather than only when a process inits (claim_process stays as the runtime
/ guard). A bounded worker redeclared under its own name is not a clash with
/ itself; a streaming job never is redeclared, so `self` is null for it.
/ @param who the error prefix, e.g. "define: demo_markout"
/ @param name the job's name
/ @param decl the declaration dict
/ @param self the bounded worker allowed to already hold it, or ` for none
/ @return the resolved procname
/ @throws error when procname is not a symbol, or another job already runs there
/ @eg .qetl.job.claim_procname["define: demo_markout";`demo_markout;()!();`]  ->  `demo_markout1
.qetl.job.claim_procname:{[who;name;decl;self]
    .qetl.job.refuse_name[who;name];
    proc:.qetl.job.procname_of[name;decl];
    if[not -11h=type proc;
        'who,"'s procname must be a symbol naming the process that runs it, e.g. `",string .qetl.job.default_procname name];
    live:@[value;`.qetl.job.stream.procnames;{[e] (`symbol$())!`symbol$()}];
    held:$[proc in key live; live proc; `];
    if[null held;
        other:exec name from .qetl.job.bounded.worker_cfg where procname=proc, not name=self;
        if[count other; held:first other]];
    if[not null held;
        'who," claims procname ",string[proc]," which ",string[held]," already runs - one process runs one job"];
    proc}

/ The lateness bound of an event-time job kind (bars, rolling, horizon), under
/ ONE name and ONE default rule (#2116). `lateness` is how late a row may arrive
/ and still count: rolling and horizon measure it from the row's event_time
/ (receipt - event_time), bars from its window's end (receipt >= bar_start +
/ width + lateness, because a bar is out when its window closes, not when one
/ of its rows ages). Only the key and its default are shared.
/ .
/ When event_time is the plant's own `time there is no distinct receipt stamp, so
/ no row can be late by the clock and the bound is 0D: inferred, since it loses
/ nothing. Each kind holds to that on `time by not judging a row by the job's
/ clock - rolling skips the test, and bars (#2423) refuses a row only when its
/ window is already out - never because the plant stamped it just before a
/ boundary. When
/ event_time is a source stamp the bound is a retention decision (a horizon job
/ keeps that much more reference history) that no default should make silently,
/ so it is REQUIRED - the kind's missing-key check refuses its absence. The old
/ horizon spelling max_lateness is refused with the new name.
/ @param who the error prefix, e.g. "define: bars job exec_bars"
/ @param decl the kind's declaration dict
/ @return decl with lateness 0D filled in when event_time is `time and none is declared
/ @throws error when the declaration still uses max_lateness
/ @eg (.qetl.job.stream.with_lateness["define: bars job x";()!()])`lateness  ->  0D
/ @private
.qetl.job.stream.with_lateness:{[who;decl]
    if[`max_lateness in key decl;
        'who," declares max_lateness, which is now lateness - one name for the bound in bars, rolling and horizon jobs"];
    et:$[`event_time in key decl; decl`event_time; `time];
    if[(not `lateness in key decl) and et~`time; decl:decl,enlist[`lateness]!enlist 0D];
    decl}

/ The registries of the kinds that read their output back as their own (bars,
/ rolling): each appends its registry here, as to .qetl.job.stream.registries.
/ refuse_shared_output reads a peer's `owns` from them (#3153).
.qetl.job.stream.owning_registries:`symbol$()

/ Private: refuse a job of a kind that reads its own output back (bars, rolling)
/ when it shares that table with another job and the rows cannot be told apart
/ (#3153). Such a job takes every row on its output table - replayed, or the
/ plant's live echo - for one it published: two jobs on one table each read the
/ other's rows as their own, so a bars job evicted its open windows and a
/ rolling job skipped a grid point it never published. `owns` names the columns
/ and values that mark the job's own rows; a job sharing its output - a plant
/ table, the one a deployed job reads back - must declare it, as must a peer of
/ an owning kind, and no two alike.
/ @param who the error prefix, e.g. "define: bars job order_latency_events"
/ @param job the job's name
/ @param decl its declaration
/ @param schema an empty table of what the job publishes
/ @return nothing - it throws naming the table, the jobs sharing it and the fix
/ @private
.qetl.job.stream.refuse_shared_output:{[who;job;decl;schema]
    if[`owns in key decl;
        o:decl`owns;
        if[not $[99h=type o; $[11h=type key o; $[count o; all 0>type each value o; 0b]; 0b]; 0b];
            'who,"'s owns must be a dictionary of column -> atom, the values that mark its rows, e.g. (enlist `source)!enlist `my_input"];
        if[count lacks:(key o) except cols schema;
            'who,"'s owns names ",(", " sv string lacks),", which its output does not carry"];
        / a value of another type than its column passed, and own_rows' v=x c threw a bare 'type on every batch of the
        / job's own output (#3401); a general column takes any atom
        ct:type each schema key o;
        if[count mistyped:(key o) where (ct<>0h) and ct<>neg type each value o;
            'who,"'s owns gives ",(", " sv string mistyped)," a value of another type than its output column"]];
    js:.qetl.job.stream.defined[] except job;
    / a plant table: what a deployed job publishes onto and reads back from the plant
    outs:o where (o:(),decl`outputs) in .qetl.plant.names[];
    if[0=count outs; :()];
    js:js where {[outs;j] any outs in (),.qetl.job.stream.def[j]`outputs}[outs] each js;
    if[0=count js; :()];
    t:first outs inter raze {(),.qetl.job.stream.def[x]`outputs} each js;
    if[not `owns in key decl;
        'who," publishes onto ",string[t],", which ",(", " sv string js)," also publish",$[1=count js;"es";""],
            " - it reads that table back as its own output, so declare owns: the column values that mark its rows"];
    {[who;t;o;j]
        r:.qetl.job.stream.owning_registries where {[j;r] j in key get r}[j] each .qetl.job.stream.owning_registries;
        if[0=count r; :()];
        p:first (get first r) j;
        if[not `owns in key p;
            'who," shares ",string[t]," with ",string[j],", which declares no owns - declare it there too, so neither reads the other's rows as its own"];
        / Told apart only by a column both name, with different values: one owns a superset of the
        / other's, the same in another order, or columns the other does not name, and a row can match both.
        if[all o[c]~'(p`owns) c:(key o) inter key p`owns; / c, assigned first: the columns both name
            'who,"'s owns overlaps ",string[j],"'s, which also publishes onto ",string[t]," - a row could match both; make them differ in a column both name"]}[who;t;decl`owns] each js;
    }

/ Private: refuse a job of ANY kind that publishes onto a plant table an owning job (bars, rolling) already publishes onto
/ without declaring `owns`: that job read this one's rows as its own and dropped its open windows (#3537 ETL-8). The owning
/// kinds are held to this by refuse_shared_output when they are the later; this is the check for a job declared after them.
/ @param who the error prefix
/ @param job the job's name
/ @param decl its declaration
/ @return nothing - it throws naming the table, the owning job and the fix
/ @private
.qetl.job.stream.refuse_unowned_peer:{[who;job;decl]
    outs:o where (o:(),decl`outputs) in .qetl.plant.names[];
    if[0=count outs; :()];
    {[who;job;outs;r]
        {[who;outs;reg;j]
            if[(j in .qetl.job.stream.defined[]) and not `owns in key first reg j;
                if[count t:outs inter (),.qetl.job.stream.def[j]`outputs;
                    'who," publishes onto ",string[first t],", which ",string[j]," also publishes onto and reads back as its own output - declare owns on ",string[j]," first, so it does not take this job's rows for its own"]]}[who;outs;get r] each (key get r) except job}[who;job;outs] each .qetl.job.stream.owning_registries;
    }

/ The rows of a batch on a job's output table that are its own: those matching
/ every column -> value its kind declaration names in `owns` (#3153), or every
/ row when it declares none. A batch lacking an owns column holds none of them.
/ @param d the job's kind declaration (bars or rolling)
/ @param x the rows, a table
/ @return the rows of x the job published
/ @eg count .qetl.job.stream.own_rows[(enlist `owns)!enlist (enlist `source)!enlist `a;([] source:`a`b`a)]  ->  2
.qetl.job.stream.own_rows:{[d;x]
    if[not `owns in key d; :x];
    o:d`owns;
    if[not all (key o) in cols x; :0#x];
    x where all {[x;c;v] v=x c}[x]'[key o;value o]}
