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
/ is etl_runs. Needs .qetl.status.status_dir and .qetl.job.bounded.state, which
/ gateway1 loads (stack/procs.py VENDORED_LOAD_OVERLAY).

\d .uqf

/ The columns of etl_runs a reader of runs needs.
worker_runs_cols:`run_id`worker`status`range_from`range_to`started_at`ended_at`windows_planned`windows_completed`windows_failed

/ Private: no run yet - the ledger's columns, typed, with no rows.
worker_runs_empty:{[] ([] run_id:0#0Ng; worker:`symbol$(); status:`symbol$(); range_from:`timestamp$(); range_to:`timestamp$(); started_at:`timestamp$(); ended_at:`timestamp$(); windows_planned:`long$(); windows_completed:`long$(); windows_failed:`long$())}

/ Every run of a worker, or of every worker, as the persisted run ledger holds it.
/ @param w a worker's name; the null symbol for every worker
/ @return table: worker_runs_cols, oldest first; empty when no worker has run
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
    t:worker_runs_cols#t;
    `started_at xasc $[null w; t; select from t where worker=w]}

\d .
