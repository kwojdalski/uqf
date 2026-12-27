// run_backfill_process.q - the bounded lifecycle across real processes.
//
// What separates this lane from q-unit is not the assertions but the
// ENVIRONMENT. These checks are meaningless in-process:
//
//   - a single-instance lock only means something against a real filesystem,
//     and only proves anything if a SECOND process tries to take it. A
//     same-process test can assert acquire_lock throws, but that is q's own
//     refusal, not the mutual exclusion the lock exists to provide.
//   - resumption across a RESTART is the case the checkpoint exists for. A
//     same-process resume never discards its own in-memory state, so it
//     cannot show that the state on disk was sufficient.
//
// Run via tests/qrun/test_process_runners.py, which gives each run a fresh
// UQF_STATUS_DIR - a stale directory would make a leftover lock look like a
// passing exclusion test.

\c 400 1000

\l tests/lib/qunit.q
\l tests/lib/support.q
\l src/init.q
\l src/etl/core/status.q
\l src/etl/core/backfill_state.q
\l src/etl/core/backfill_checkpoint.q
\l src/etl/core/intervals.q
\l src/etl/core/materialisation.q
\l src/etl/core/materialisation_versions.q
\l src/etl/core/process_name.q
\l src/etl/core/append_log.q
\l src/etl/core/run.q
\l src/etl/core/config_snapshot.q
\l src/etl/core/worker_config.q
\l src/etl/core/window_order.q
\l src/etl/core/worker_runtime.q

if[""~getenv `UQF_STATUS_DIR;
    -1 "run_backfill_process: UQF_STATUS_DIR is unset - refusing to run against a shared default, since a stale lock there would make this lane pass spuriously";
    exit 2];

statusdir:getenv `UQF_STATUS_DIR;
system"mkdir -p ",statusdir;
.qt.support.reset_coverage_ledger[];

Q:.qt.support.q_interpreter[];

failures:0;
/ `label`, not `desc`: desc is a q BUILTIN (descending sort), so using it as
/ a parameter name gives a bare `nyi at CALL time rather than an error at
/ definition - the same trap torq_pipeline.q's timer_desc names around.
check:{[label;ok]
    -1 $[ok;"pass  ";"FAIL  "],label;
    if[not ok; `failures set failures+1];
    ok}

/ --- single instance, against a real second process ---------------------

lockworker:`crossproc;
.qetl.job.bounded.state.release_lock lockworker;
held:.qetl.job.bounded.state.acquire_lock lockworker;
check["this process holds the lock";.qetl.job.bounded.state.lock_held lockworker];

/ A genuinely separate q process, which is the only thing that tests mutual
/ exclusion rather than q's own bookkeeping. It must FAIL to acquire.
/ Two details that are not stylistic. `< /dev/null`: the child inherits this
/ process's stdin, and a q child left reading it hangs the parent's `system`
/ call indefinitely - which looks like a slow test rather than a deadlock.
/ And no `-q`: under KDB-X that flag suppressed the child's `-1` output
/ entirely, so every check below would have failed for want of a line to
/ match rather than for want of the behaviour. The banner it re-enables is
/ harmless, since the checks match a line rather than the whole output.
child:"QHOME=",getenv[`QHOME]," UQF_STATUS_DIR=",statusdir," ",Q,
      " tests/q/try_acquire.q < /dev/null 2>/dev/null";
out:@[{system x};child;{enlist "SPAWN-FAILED: ",x}];
check["a second process is refused the lock";any out like\: "REFUSED*"];

.qetl.job.bounded.state.release_lock lockworker;
check["the lock is gone after release";not .qetl.job.bounded.state.lock_held lockworker];

/ ...and a second process CAN take it once released, which is what makes the
/ refusal above meaningful rather than a process that always fails.
out2:@[{system x};child;{enlist "SPAWN-FAILED: ",x}];
check["a second process acquires a released lock";any out2 like\: "ACQUIRED*"];
.qetl.job.bounded.state.release_lock lockworker;

/ --- resumption across a restart ----------------------------------------

d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)};
spec:`source_version`range_from`range_to!(`v1;d 1;d 4);
rworker:`restartproc;
.qetl.job.bounded.state.clear_checkpoint rworker;
.qetl.job.bounded.state.save_checkpoint[rworker;spec;d 2];

/ Read the checkpoint from a FRESH process, which shares nothing with this
/ one but the directory. That is the actual requirement: the state on disk
/ must be sufficient to resume.
rchild:"QHOME=",getenv[`QHOME]," UQF_STATUS_DIR=",statusdir," ",Q,
       " tests/q/read_checkpoint.q < /dev/null 2>/dev/null";
rout:@[{system x};rchild;{enlist "SPAWN-FAILED: ",x}];
check["a fresh process resumes from the cursor on disk";any rout like\: "CURSOR:2026.09.12D00:00:00.000000000*"];

.qetl.job.bounded.state.clear_checkpoint rworker;
cout:@[{system x};rchild;{enlist "SPAWN-FAILED: ",x}];
check["a cleared checkpoint gives a fresh process nothing to resume from";any cout like\: "CURSOR:0Np*"];

/ --- the coverage ledger survives the process -------------------

/ The requirement calls etl_coverage the channel for "durable cross-process
/ completeness". It was neither: an in-memory table created by attach, never
/ written anywhere, so a bounded worker - which runs a range and exits - took
/ its coverage with it and skip-what-is-covered could not fire
/ across runs. Nothing caught that, because a single long-lived process
/ behaves correctly.
/ .
/ This is the check that would have. Stage here, read from a process that
/ shares nothing with this one but the directory.

.qetl.coverage.attach[];
.qetl.coverage.stage_completion[`durable_ds;`;`v1;d 1;d 2;7];

cchild:"QHOME=",getenv[`QHOME]," UQF_STATUS_DIR=",statusdir," ",Q,
       " tests/q/read_coverage.q < /dev/null 2>/dev/null";
covout:@[{system x};cchild;{enlist "SPAWN-FAILED: ",x}];
check["a fresh process sees coverage this one staged";any covout like\: "ROWS:1*"];
check["and can answer is_covered from it";any covout like\: "COVERED:yes*"];

/ A withdrawn claim must stay withdrawn across a restart - a supersession
/ that did not persist would let a claim come back from the dead, which is
/ the worst failure this ledger has.
.qetl.coverage.supersede[`durable_ds;`;`v1;d 1;d 2];
supout:@[{system x};cchild;{enlist "SPAWN-FAILED: ",x}];
check["a supersession survives the process too";any supout like\: "COVERED:no*"];

/ --- the run ledger survives the process too ------------------------------

/ etl_coverage carries a run_id. Until the run ledger persisted as well,
/ that was a key into a table that died with the process that wrote it: a
/ second process could read the coverage row, see the run id, and resolve
/ nothing. And unfinished[] - which exists to find executions that began and
/ never reported an outcome - could not see them, because a dead process
/ takes its own rows with it. A backfill runs in its own process and exits,
/ so that was every backfill.

.qetl.run.attach[];
runid:.qetl.run.begin[`durable_worker;()!()];
/ A DIFFERENT dataset from the coverage checks above, which staged
/ durable_ds before any run existed - so its row carries a null run_id,
/ and `first` over durable_ds would pick that one and resolve nothing.
.qetl.coverage.stage_completion[`run_ds;`;`v1;d 2;d 3;11];
.qetl.run.record[`run_ds;d 2;d 3;(enlist `rows)!enlist 11];
/ Released, not finished: this is what a process that died mid-run leaves.
.qetl.run.release[];

rchild2:"QHOME=",getenv[`QHOME]," UQF_STATUS_DIR=",statusdir," ",Q,
        " tests/q/read_runs.q < /dev/null 2>/dev/null";
runout:@[{system x};rchild2;{enlist "SPAWN-FAILED: ",x}];
check["a fresh process sees the run ledger";any runout like\: "RUNS:1*"];
check["and finds the interrupted run";any runout like\: "UNFINISHED:1*"];
check["a coverage row's run_id resolves to the run that made it";any runout like\: "RESOLVES:yes*"];
check["and names the worker that ran it";any runout like\: "WORKER:durable_worker*"];

/ --- configuration snapshots survive the process that recorded them (#1999) ---------------

.qt.support.reset_snapshots[];
snap:.qetl.snapshot.record[`markout;`horizons`report_ccy`rates!(0D00:00:01 0D00:00:10;`USD;(enlist `USDT)!enlist 1f);"process check"];
schild:"QHOME=",getenv[`QHOME]," UQF_STATUS_DIR=",statusdir," ",Q," tests/q/read_snapshots.q < /dev/null 2>/dev/null";
sout:@[{system x};schild;{enlist "SPAWN-FAILED: ",x}];
check["a fresh process loads the snapshot store";any sout like "SNAPSHOTS:1*"];
check["with every digest checked and good";any sout like "DIGESTS_OK:1*"];
check["and finds the snapshot by the id it was recorded under";any sout like "IDS:",string snap];
check["with its parameters intact";any sout like "*USDT*"];
/ the file is edited behind the interface's back: the next process refuses it by id
p:.qetl.snapshot.path[];
.qetl.job.bounded.state.durable_set[p;update digest:`deadbeefdeadbeefdeadbeefdeadbeef from .qetl.job.bounded.state.durable_get p];
sout2:@[{system x};schild;{enlist "SPAWN-FAILED: ",x}];
check["a changed digest is refused by the next process, by id";any sout2 like "REFUSED:snapshot: the digest of ",string[snap]," does not match its content*"];

-1 "";
-1 "==================== q-backfill-process ====================";
-1 $[0=failures; "all checks passed"; (string failures)," check(s) FAILED"];
-1 "============================================================";
exit $[0=failures; 0; 1];
