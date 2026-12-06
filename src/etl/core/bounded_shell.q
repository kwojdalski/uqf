/ bounded_shell.q - the bounded worker shell: a thrown error turned into a failed status
/ (.qetl.job.bounded.state). Split from backfill_state.q to keep that file under its
/ line cap; same namespace, loaded straight after it.

\d .

/ Convert a thrown error into a terminal failed status.
/ .
/ The convention is: deterministic code throws with a message prefixed by its
/ own name, and the worker SHELL catches once and converts. That follows
/ the existing pure/impure split rather than adding a second axis to
/ remember - the code that throws is exactly the code that split already calls
/ unit-testable, and the code that converts is exactly the shell.
/ .
/ Note an empty result is NOT an error and must not come through here: "ran,
/ found no work" is an `idle status, a success. Conflating the two is the
/ mistake, because an orchestrator that cannot tell them apart
/ retries a successful no-op forever.
/ @param worker the worker's name
/ @param spec the run specification, for the status record
/ @param progress what had been done when it failed - partial progress is
/   kept, since a failed window published nothing but earlier windows
/   in the pass did
/ @param err the caught error string
/ @return the status file path written
.qetl.job.bounded.state.fail:{[worker;spec;progress;err]
    .qetl.status.write_status[worker;worker;`failed;spec;progress;err]}

/ Run a worker's pass under the shell contract: trap, convert, release.
/ .
/ `@[f;::;handler]` rather than `.[f;();handler]` - the latter fires its
/ handler even when f SUCCEEDS on this build, discarding the real result.
/ That is documented at length in scripts/processes/torq_pipeline.q's safe_timer, and
/ it is the same trap here.
/ @param worker the worker's name
/ @param spec the run specification
/ @param pass a niladic function performing one bounded pass, returning a
/   progress dict
/ @return the progress dict on success; on failure, writes a failed status
/   and rethrows so the caller's own exit path still runs
.qetl.job.bounded.state.run_pass:{[worker;spec;pass]
    outcome:@[{(`ok;x[])};pass;{(`err;x)}];
    if[`err~first outcome;
        .qetl.job.bounded.state.fail[worker;spec;`cursor`rows_published`windows_completed!(0Np;0;0);last outcome];
        .qetl.job.bounded.state.release_lock[worker];
        '"run_pass: ",string[worker]," failed: ",last outcome];
    last outcome}

\d .
