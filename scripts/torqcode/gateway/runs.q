/ runs.q - the run ledger's rows, for the frontend's backfill coverage chart
/ (.uqf.worker_runs, #3516).
/ .
/ A worker's status file is one per process and each run overwrites it, so the
/ chart read from status files alone showed only the LAST run of a worker: a day
/ an earlier run completed was drawn "not covered" as soon as the worker ran any
/ other range. etl_runs keeps every run (src/etl/core/run.q), as a file the
/ workers persist beside their status files - like the coverage ledger, no RDB or
/ HDB holds it - so the gateway reads it from there, as it reads the coverage
/ ledger (.qetl.coverage.claims).
/ .
/ Read-only, and a NAME the gateway serves rather than a lambda sent to it, so a
/ role is granted it as it is granted .uqf.browse (permissions/gateway.q). It
/ takes no path: the directory is the stack's status directory, and the file in it
/ is etl_runs. Needs .qetl.status.status_dir, .qetl.job.bounded.state, .qetl.alog and
/ .qetl.coverage, which gateway1 loads (stack/procs.py VENDORED_LOAD_OVERLAY).

\d .uqf

/ The columns of etl_runs a reader of runs needs.
worker_runs_cols:`run_id`worker`status`range_from`range_to`started_at`ended_at`windows_planned`windows_completed`windows_failed

/ Private: no run yet - the ledger's columns, typed, with no rows, and the two facts.
worker_runs_empty:{[] ([] run_id:0#0Ng; worker:`symbol$(); status:`symbol$(); range_from:`timestamp$(); range_to:`timestamp$(); started_at:`timestamp$(); ended_at:`timestamp$(); windows_planned:`long$(); windows_completed:`long$(); windows_failed:`long$(); covered:(); dates:(); clipped_to:`timestamp$())}

/ Private: the run facts a chart needs to draw a run over only what it covered - the days a run over separate days was
/ given (`dates`, "" for a range) and where a run's plan stopped short of its range (`clipped_to`, 0Np for none) - read
/ from etl_run_meta and its tail (src/etl/core/run.q, append_log.q). Each label is grouped once and looked up by run_id.
/ An unreadable metadata file leaves the facts out, not the runs: the chart still draws every run, as it did without them.
/ @private
worker_runs_facts:{[dir;t]
    p:dir,"/etl_run_meta";
    m:@[{[p] raze $[()~key hsym `$p; (); enlist .qetl.job.bounded.state.durable_get_exact["uqf.worker_runs";p]],(.qetl.alog.scan p,".tail")`records};p;
        {[e] -2 "uqf.worker_runs: the run facts could not be read, so runs are drawn without them: ",e; ()}];
    m:$[98h=type m; select run_id,label,text from m where label in `dates`clipped_to; ([] run_id:0#0Ng; label:`symbol$(); text:())];
    fact:{[m;l;ids] k:exec last text by run_id from m where label=l; k:(`u#key k)!value k; $[count k; k ids; (count ids)#enlist ""]}[m];
    update dates:fact[`dates;run_id], clipped_to:"P"$fact[`clipped_to;run_id] from t}

/ Where the coverage ledger still claims what each run published, or found covered, inside its range: a run is history, and a
/ clean, a replay, a seed or retention withdraws the claims of the days it takes. `covered` is "from/to from/to", each the
/ nanoseconds since 1970, "" for nowhere, and "?" for every run when the ledger cannot be read. The claims that count are of the run's dataset, release and
/ slice - the slice its own claims name, withdrawn ones too; one that made none (idle) counts every slice's.
/ @private
worker_runs_covered:{[t]
    led:@[.qetl.coverage.read_disk;::;{[e] -2 "uqf.worker_runs: the coverage ledger could not be read, so no run is said to be covered: ",e; ()}];
    if[not 98h=type led; :update covered:(count t)#enlist enlist "?" from t];
    at:led[`run_id]?t`run_id;
    k:([] dataset:t`dataset; source_version:t`source_version; slice:led[`partition] at; own:at<count led);
    held:select dataset, source_version, partition, range_from, range_to from led where superseded_at=.qetl.coverage.still_current, range_to>range_from;
    iv:{[held;r] .qetl.coverage.compose select range_from, range_to from held where dataset=r`dataset, source_version=r`source_version, (not r`own) or partition=r`slice}[held] each u:distinct k;
    text:{[iv;i;a;b]
        c:iv i;
        j:1+c[`range_to] bin a;
        c:c j+til 0|(c[`range_from] binr b)-j;
        ns:{[t] string `long$t-1970.01.01D00:00};
        " " sv ns[a|c`range_from],'"/",/:ns b&c`range_to}[iv];
    update covered:text'[u?k;t`range_from;t`range_to] from t}

/ Every run of a worker, or of every worker, as the persisted run ledger holds it.
/ @param w a worker's name; the null symbol for every worker
/ @return table: worker_runs_cols, then dates and clipped_to (worker_runs_facts), and covered (worker_runs_covered) before them, oldest first; empty when no worker has run
/ @throws error when the ledger is unreadable (not replaced by its .bak) or
/   predates the run's range and counts (`uqs job runs upgrade`)
/ @eg .uqf.worker_runs[`demo_deals_backfill]
worker_runs:{[w]
    if[not -11h=type w; '"uqf.worker_runs: the worker is a symbol, or the null symbol for all"];
    path:(.qetl.status.status_dir[]),"/etl_runs";
    if[()~key hsym `$path; :worker_runs_empty[]];
    t:.qetl.job.bounded.state.durable_get_exact["uqf.worker_runs";path];
    if[count absent:worker_runs_cols except cols t;
        '"uqf.worker_runs: etl_runs is missing ",(", " sv string absent)," - run `uqs job runs upgrade` once"];
    t:worker_runs_covered `started_at xasc $[null w; t; select from t where worker=w];
    worker_runs_cols xcols worker_runs_facts[.qetl.status.status_dir[];(worker_runs_cols,`covered)#t]}

\d .
