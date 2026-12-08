/ bounded_contract.q - the bounded worker lifecycle contract (.qetl.job.bounded.state).
/ .
/ The distinction this file exists to name:
/   a BOUNDED worker takes an explicit [range_from;range_to) request, a
/   resumable run specification, a private state file, and has a terminal
/   completion path. .qetl.job.bounded.define builds every one from the
/   same declaration, stamping the lifecycle methods below and the range
/   globals into the worker's namespace, so no separate check runs at init:
/   a worker built through define cannot lack them (#2719, #3432).
/   a CONTINUOUS worker is a long-running poll-and-cursor loop. That is an
/   established pattern with NO registry and no contract, and the
/   asymmetry is deliberate - see issue #62.
/ .
/ "A bounded worker must not silently become an unbounded tailer" is the
/ sentence the whole contract exists to make true.
/ .
/ Its own file because backfill_state.q - the same namespace's locks, durable state
/ files and checkpoints - is held to its line budget (q-module-size), and the
/ contract is a separate concern from them (#2986).

\d .

/ ---------------------------------------------------------------- CONTRACT

/ Every bounded worker has these functions in its own namespace: define
/ stamps each one the worker does not define itself (bounded_worker.q). Chosen to match the lifecycle the framework actually drives: acquire a
/ request, turn a cursor into windows, fetch one window, publish it, then
/ record the cursor that acknowledges it.
.qetl.job.bounded.state.bounded_worker_methods:`init`plan`fetch`publish`checkpoint

/ worker name -> the namespace symbol holding its implementation.
.qetl.job.bounded.state.bounded_workers:(`symbol$())!`symbol$()

/ Private: the names defined in a namespace, or an empty list if the
/ namespace does not exist. Wrapped because `key` on an absent namespace
/ throws rather than returning empty, and define asks it of a namespace it
/ is about to create.
/ @private
.qetl.job.bounded.state.ns_names:{[ns] @[{key x};ns;`symbol$()]}

/ Register a bounded worker: record which namespace holds its implementation.
/ Nothing is validated here - define stamps the contract's names into that
/ namespace itself (#3432).
/ @param worker the worker's name, e.g. `markout_backfill
/ @param ns the namespace symbol holding its implementation, e.g.
/   `.qpipe.job.markout_backfill - .qetl.job.bounded.define derives it, so only a worker
/   built without the shell passes one by hand
/ @return the worker name
/ @eg .qetl.job.bounded.state.register[`demo_deals_backfill;`.qpipe.job.demo_deals_backfill]
.qetl.job.bounded.state.register:{[worker;ns]
    .qetl.job.bounded.state.bounded_workers[worker]:ns;
    worker}

/ Every registered bounded worker, for introspection and for tests.
.qetl.job.bounded.state.registered:{[] key .qetl.job.bounded.state.bounded_workers}
