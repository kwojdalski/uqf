/ run_torq_load_flags.q - what a process that loads uqf through .qtorq.load_uqf does with the flags on its start line,
/ for .qt.qtorq.pipeline.test_load_uqf_lifts_the_locks_for_no_lock (#3484). Run as a CHILD process:
/   UQF_ROOT=<repo> q tests/q/run_torq_load_flags.q <its flags>
/ Prints LOCKS_LIFTED 1 or 0, and the reason; no TorQ starts and no port opens.

\l scripts/processes/torq_pipeline.q
/ the one TorQ call load_uqf ends on: no sources.csv in any layer
.proc.getconfigfile:{[f] enlist `$":/nonexistent/",f};
.qtorq.load_uqf `$();
-1 "LOCKS_LIFTED ",string `int$.qetl.io.locks_lifted[];
-1 "LOCK_REASON ",.qetl.io.lift_reason;
exit 0
