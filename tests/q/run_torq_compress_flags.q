/ run_torq_compress_flags.q - housekeeping1's compression survey loaded after the coordinator, as CMP_PROCESS_LOAD
/ loads it, for .qt.qtorq.compress.survey.test_the_start_flag_no_lock_lifts_its_locks (#3484). Run as a CHILD:
/   q tests/q/run_torq_compress_flags.q <its flags>
/ Prints LOCKS_LIFTED 1 or 0.

\l src/etl/core/log.q
\l src/etl/core/status.q
\l src/etl/core/backfill_state.q
\l src/etl/core/lock_wait.q
\l src/etl/core/io_hdb.q
\l src/etl/core/io_hdb_claims.q
\l scripts/processes/torq_compress_survey.q
-1 "LOCKS_LIFTED ",string `int$.qetl.io.locks_lifted[];
exit 0
