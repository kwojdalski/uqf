/ test_no_lock.q - a run that lifts its locks (.qetl.io.lift_locks, src/etl/core/io_hdb_claims.q): the worker's
/ instance lock, and the HDB coordinator's claims, exclusive holds and sym mutex, for that process alone.
/ Load src/etl/core/status.q, backfill_state.q, lock_wait.q, io_hdb.q, io_hdb_claims.q, log.q, tests/lib/qunit.q
/ and tests/lib/support.q before this file.

.qt.qetl.io.no_lock.beforeNamespace_scratch:{[]
    setenv[`UQF_STATUS_DIR;"build/test-no-lock/status"];
    system"rm -rf build/test-no-lock";
    system"mkdir -p build/test-no-lock/status build/test-no-lock/hdb"};

.qt.qetl.io.no_lock.root:hsym `$"build/test-no-lock/hdb"

/ Every lock a root can have, as the files that would show it.
.qt.qetl.io.no_lock.files:{[]
    r:.qt.qetl.io.no_lock.root;
    {not ()~key hsym `$x} each (.qetl.io.hdb_lock r;.qetl.io.hdb_claims r;.qetl.io.hdb_sym_lock r)}

.qt.qetl.io.no_lock.tearDown_restore:{[] .qetl.io.restore_locks[]; system"rm -rf build/test-no-lock/status/*"}

/ A lock directory held by a live process other than this one (its parent, which outlives the test).
.qt.qetl.io.no_lock.plant:{[worker]
    path:.qetl.job.bounded.state.lock_path worker;
    system"mkdir -p ",path;
    holder:"J"$first system"ps -o ppid= -p ",string .z.i;
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host`proc_start!(holder;.z.p;string .z.h;.qetl.job.bounded.state.proc_start holder);
    path}

.qt.qetl.io.no_lock.test_locks_are_on_by_default:{[t]
    .qunit.assertTrue[not .qetl.io.locks_lifted[];"nothing lifts them until a run asks"];
    path:.qetl.job.bounded.state.acquire_lock`nl_default;
    .qunit.assertTrue[not ()~key hsym `$path;"acquire_lock makes its lock directory"];
    .qetl.job.bounded.state.release_lock`nl_default;
    .qunit.assertEquals[key hsym `$path;();"and release removes it"]};

.qt.qetl.io.no_lock.test_acquire_lock_takes_nothing_when_lifted:{[t]
    .qetl.io.lift_locks "";
    path:.qetl.job.bounded.state.acquire_lock`nl_lifted;
    .qunit.assertEquals[path;.qetl.job.bounded.state.lock_path`nl_lifted;"it still answers the path"];
    .qunit.assertEquals[key hsym `$path;();"and makes no lock directory"];
    .qunit.assertEquals[.qetl.job.bounded.state.release_lock`nl_lifted;path;"release is a no-op that answers the same"]};

.qt.qetl.io.no_lock.test_a_second_instance_is_not_refused_when_lifted:{[t]
    path:.qt.qetl.io.no_lock.plant`nl_second;
    .qunit.assertThrows[{.qetl.job.bounded.state.acquire_lock x};`nl_second;"*is already running*";"locked, a live holder refuses"];
    .qetl.io.lift_locks "rerun";
    .qunit.assertEquals[.qetl.job.bounded.state.acquire_lock`nl_second;path;"lifted, it is not refused"];
    .qetl.job.bounded.state.release_lock`nl_second;
    .qunit.assertTrue[not ()~key hsym `$path;"and release leaves the other holder's lock where it is"];
    system"rm -rf ",path};

.qt.qetl.io.no_lock.test_the_coordinator_runs_the_body_and_makes_no_files_when_lifted:{[t]
    r:.qt.qetl.io.no_lock.root;
    .qetl.io.lift_locks "";
    .qunit.assertEquals[.qetl.io.claimed[r;`$"trade/*";{x+1};enlist 1];2;"claimed runs the body"];
    .qunit.assertEquals[.qetl.io.claimed_within[r;`$"trade/2026.01.02";0D;{x+1};enlist 1];2;"so does claimed_within"];
    .qunit.assertEquals[.qetl.io.locked_within[r;0D;{x+1};enlist 1];2;"locked_within"];
    .qunit.assertEquals[.qetl.io.locked[r;{x+1};enlist 1];2;"locked"];
    .qunit.assertEquals[.qetl.io.sym_locked_within[r;0D;{x+1};enlist 1];2;"sym_locked_within"];
    .qunit.assertEquals[.qetl.io.sym_locked[r;{x+1};enlist 1];2;"sym_locked"];
    .qunit.assertEquals[.qt.qetl.io.no_lock.files[];000b;"and not one lock file, register or mutex was made"];
    .qunit.assertEquals[.qetl.io.holding;`symbol$();"nor did this process come to hold anything"]};

.qt.qetl.io.no_lock.test_a_hold_by_another_does_not_stop_a_lifted_run:{[t]
    r:.qt.qetl.io.no_lock.root;
    other:"J"$first system"ps -o ppid= -p ",string .z.i;
    e:.qetl.io.claim_take[r;`$"trade/*";0D;other];
    .qunit.assertThrows[{.qetl.io.claimed_within[x;`$"trade/*";0D;{x};enlist 1]};r;"*could not claim*";"locked, another's claim holds it off"];
    .qetl.io.lift_locks "";
    .qunit.assertEquals[.qetl.io.claimed_within[r;`$"trade/*";0D;{x+1};enlist 1];2;"lifted, it runs"];
    .qetl.io.claim_give e};

.qt.qetl.io.no_lock.test_arguments_are_still_validated_and_errors_still_surface:{[t]
    r:.qt.qetl.io.no_lock.root;
    .qetl.io.lift_locks "";
    .qunit.assertThrows[{.qetl.io.claimed_within[x;`trade;0D;{x};enlist 1]};r;"*is not a resource*";"a malformed resource is refused as it would be locked"];
    .qunit.assertThrows[{.qetl.io.locked_within[x;0D;{'"boom"};enlist 1]};r;"boom";"the body's own error comes through"]};

.qt.qetl.io.no_lock.test_lift_locks_says_so_with_or_without_a_reason:{[t]
    .qunit.assertEquals[.qetl.io.lift_locks "end of day rerun";"locks lifted for this run: end of day rerun";"with a reason"];
    .qunit.assertEquals[.qetl.io.lift_reason;"end of day rerun";"kept"];
    .qunit.assertEquals[.qetl.io.lift_locks "";"locks lifted for this run";"without one, no suffix"];
    .qunit.assertTrue[.qetl.io.locks_lifted[];"lifted"];
    .qetl.io.restore_locks[];
    .qunit.assertEquals[(.qetl.io.locks_lifted[];.qetl.io.lift_reason);(0b;"");"restore puts them back"]};

.qt.qetl.io.no_lock.test_the_launcher_flag_is_read_with_a_hex_reason:{[t]
    .qunit.assertTrue[not .qetl.io.use_no_lock .Q.opt ("-worker";enlist "w");"no flag, no change"];
    .qunit.assertTrue[not .qetl.io.locks_lifted[];"still locked"];
    .qunit.assertTrue[.qetl.io.use_no_lock .Q.opt ("-no_lock";"-lock_reason";"6162 63" except " ");"-no_lock alone is enough, and with a reason it is decoded"];
    .qunit.assertEquals[.qetl.io.lift_reason;"abc";"the reason round-trips"];
    .qetl.io.restore_locks[];
    .qunit.assertTrue[.qetl.io.use_no_lock .Q.opt enlist "-no_lock";"no reason is accepted"];
    .qunit.assertEquals[.qetl.io.lift_reason;"";"and records none"];
    .qetl.io.restore_locks[];
    .qunit.assertThrows[.qetl.io.use_no_lock;.Q.opt ("-no_lock";"-lock_reason";"zz");"*not hex*";"a reason that is not hex is refused"];
    .qunit.assertTrue[not .qetl.io.locks_lifted[];"and lifts nothing"]};
