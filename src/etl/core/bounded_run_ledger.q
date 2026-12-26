/ bounded_run_ledger.q - a bounded run's row in the run ledger (etl_runs) (.qetl.job.bounded).
/ .
/ Split from bounded_worker.q, held to its line budget (q-module-size, #3575): a pure move.

\d .
/ Private: open this execution's run, tolerating an absent .qetl.run.
/ .
/ Wrapped for the same reason .qetl.coverage.current_run is: run.q is not a load-time
/ dependency of this file, and a worker loaded by one of the minimal test
/ loaders should still run. Attribution is an addition to what a run records,
/ never a precondition for running one.
/ .
/ It records what the run was asked to do - dataset, source_version, range
/ and window width - the same columns for every worker, so etl_runs reads as
/ one table of every backfill.
/ @private
.qetl.job.bounded.begin_run:{[worker]
    / Not on a dry run: a rehearsal's row in etl_runs reads as a run.
    if[not .qetl.job.bounded.runtime.allows`record_run; :(::)];
    / Attached HERE, as init attaches the coverage ledger: a runner that did not
    / (scripts/jobs/run_backfill.q, or any script driving a worker) got a begin
    / that failed silently, then an end that could not record, and a run that
    / did all its work reported `failed and exited 1.
    @[{[w] cfg:.qetl.job.bounded.def w; s:.qetl.job.bounded.spec w;
        .qetl.run.attach[];
        .qetl.run.begin[w;`dataset`source_version`range_from`range_to`width!
            (cfg`dataset;s`source_version;s`range_from;s`range_to;cfg`width)]; if[count f:.qetl.window_order.run_facts[],.qetl.settings.run_facts[],.qetl.job.bounded.conflict.run_facts[.qetl.job.bounded.on_conflict w],(.qetl.job.bounded.days.run_facts w),.qetl.source.skew_facts[]; .qetl.run.record[cfg`dataset;s`range_from;s`range_to;f]]};
      worker;{[w;e] .qetl.log.ch.warn[`coverage;"could not open a run in the run ledger";(enlist[`worker]!enlist w),enlist[`error]!enlist e];}[worker]]}

/ Private: close this execution's run with its outcome.
/ .
/ The run's state is the worker's own result state - `completed, `partial or
/ `idle - rather than a separate vocabulary, so a reader of etl_runs and a
/ reader of the worker's log see the same word for the same outcome.
/ .
/ With the run's counts: windows planned, completed and failed, and rows
/ published.
/ Never throws - it runs after the status file already says how the run
/ ended - but no longer swallows: (1b;"") when the row is closed or none was
/ opened (begin_run warned, #3338), (0b;error) when the close failed, for advance_phase to act
/ on (#675). A close that failed silently left the file `completed and the
/ row `running for good.
/ @private
.qetl.job.bounded.end_run:{[worker;state;counts]
    if[(not .qetl.job.bounded.runtime.allows`record_run) or not .qetl.run.is_running[]; :(1b;"")];
    / a fact that cannot be recorded must not leave the run unclosed
    @[.qetl.job.bounded.record_clip;worker;{[w;e] .qetl.log.ch.warn[`coverage;"could not record the run's clipped_to";(enlist[`worker]!enlist w),enlist[`error]!enlist e];}[worker]];
    .[{.qetl.run.finish_for[x;y;z]; (1b;"")};(worker;state;counts);{[e] (0b;$[10h=type e; e; .Q.s1 e])}]}

/ Private: record where the run's plan stopped short of its range (clipped_to) as a run fact, so a reader of the run
/ ledger - the coverage chart, once the status file is overwritten - draws the run only over what it covered.
/ @private
.qetl.job.bounded.record_clip:{[worker]
    c:@[.qetl.job.bounded.read_state[worker;];`clipped_to;{[e] 0Np}];
    if[not $[-12h=type c; not null c; 0b]; :0];
    s:.qetl.job.bounded.spec worker;
    .qetl.run.record[(.qetl.job.bounded.def worker)`dataset;s`range_from;s`range_to;enlist[`clipped_to]!enlist c]}

/ Private: the counts the worker's progress holds, as end_run records them.
/ @private
.qetl.job.bounded.run_totals:{[worker]
    p:.qetl.job.bounded.read_state[worker;`progress];
    .qetl.job.bounded.run_counts[p`windows_planned;p`windows_completed;p`windows_failed;p`rows_published]}

/ Private: a run's counts, as end_run records them.
/ @private
.qetl.job.bounded.run_counts:{[planned;completed;failed;rows]
    `windows_planned`windows_completed`windows_failed`rows_published!(planned;completed;failed;rows)}

/ Private: withdraw the claims of this run's range that an earlier run, its clock ahead, made over windows that have not happened,
/ before the plan reads the ledger (.qetl.coverage.withdraw_future). Not in a run that records no coverage.
/ @private
.qetl.job.bounded.withdraw_future:{[worker]
    if[not .qetl.job.bounded.runtime.allows`publish_coverage; :0];
    s:.qetl.job.bounded.spec worker; cfg:.qetl.job.bounded.def worker;
    .qetl.coverage.withdraw_future[cfg`dataset;cfg`partition;s`source_version;s`range_from;s`range_to;1b]}

/ Refuse a run into an HDB whose volume is not mounted (.qetl.io.require_mounted), by the claims of its own dataset, partition and
/ release over its own range. A launcher that writes an HDB calls it before anything is opened, and in every mode, so that a
/ plan, a rehearsal and --once say what the run would.
/ @param worker the worker's name
/ @param spec the run asked for: source_version, range_from, range_to
/ @param root the HDB root, a file symbol
/ @return the root
/ @throws as .qetl.io.require_mounted
.qetl.job.bounded.require_mounted:{[worker;spec;root]
    cfg:.qetl.job.bounded.def worker;
    .qetl.io.require_mounted[root;(cfg`dataset;cfg`partition;.qetl.job.bounded.runtime.run_version[cfg;spec`source_version]);spec`range_from;spec`range_to]}

\d .
