/ test_lock_wait.q - what a process waiting for a lock says while it waits (src/etl/core/lock_wait.q, #3076).

/ The locks live in a scratch directory of their own, made afresh.
.qt.qetl.job.bounded.state.lock_wait.beforeNamespace_scratch:{[]
    system"rm -rf build/test-lock-wait";
    system"mkdir -p build/test-lock-wait"};

/ A lock's path in the scratch directory.
.qt.qetl.job.bounded.state.lock_wait.path:{[name] "build/test-lock-wait/",string[name],".lock"}

/ A lock directory held by pid on this host, as try_take leaves one.
.qt.qetl.job.bounded.state.lock_wait.plant:{[name;pid;host]
    path:.qt.qetl.job.bounded.state.lock_wait.path name;
    .qetl.job.bounded.state.rm_lock path;
    system"mkdir -p ",path;
    (hsym `$path,"/owner") 0: enlist .j.j `pid`started`host!(pid;.z.p;host);
    path}

/ .
/ A writer behind a long holder used to wait up to .qetl.io.hdb_lock_wait saying nothing. Each test sends the
/ reports to a recorder (lock_say), reports from the first pass and every pass after (report_after and heartbeat
/ 0D), and puts all three back.

/ Run f[path] with the wait's reports recorded into .qt.qetl.job.bounded.state.lock_wait.said, then restore.
.qt.qetl.job.bounded.state.lock_wait.reporting:{[path;f]
    saved:(.qetl.job.bounded.state.lock_say;.qetl.job.bounded.state.lock_report_after;.qetl.job.bounded.state.lock_heartbeat);
    .qt.qetl.job.bounded.state.lock_wait.said:();
    .qetl.job.bounded.state.lock_say:{[text;f] .qt.qetl.job.bounded.state.lock_wait.said,:enlist f,enlist[`text]!enlist text};
    .qetl.job.bounded.state.lock_report_after:0D;
    .qetl.job.bounded.state.lock_heartbeat:0D00:00:00.05;
    r:@[{(1b;x y)}[f];path;{(0b;x)}];
    .qetl.job.bounded.state.lock_say:saved 0;
    .qetl.job.bounded.state.lock_report_after:saved 1;
    .qetl.job.bounded.state.lock_heartbeat:saved 2;
    r}

.qt.qetl.job.bounded.state.lock_wait.test_a_wait_that_times_out_reports_as_it_waits_and_when_it_gives_up:{[t]
    path:.qt.qetl.job.bounded.state.lock_wait.plant[`wait_report;.z.i;string .z.h];
    r:.qt.qetl.job.bounded.state.lock_wait.reporting[path;{.qetl.job.bounded.state.take_lock_file[x;0D00:00:00.3;.z.i]}];
    .qunit.assertTrue[not first r;"a live holder is not broken, so the take times out"];
    .qunit.assertTrue[(last r) like "ledger lock: could not take the lock*";"with the timeout's own message"];
    ev:.qt.qetl.job.bounded.state.lock_wait.said@\:`event;
    .qunit.assertEquals[first ev;`waiting;"the first report is that it is waiting"];
    .qunit.assertTrue[`still_waiting in ev;"then a heartbeat while it still waits"];
    .qunit.assertEquals[last ev;`timed_out;"and the last that it gave up"];
    w:first .qt.qetl.job.bounded.state.lock_wait.said;
    .qunit.assertEquals[w`path;path;"each report names the lock"];
    .qunit.assertTrue[w[`holder] like "pid ",string[.z.i],"*";"and its holder"];
    .qunit.assertTrue[(w[`remaining]>0D) and w[`remaining]<=0D00:00:00.3;"and how long it will still wait"];
    .qetl.job.bounded.state.rm_lock path};

.qt.qetl.job.bounded.state.lock_wait.test_a_wait_that_ends_in_the_lock_reports_that_it_took_it:{[t]
    path:.qt.qetl.job.bounded.state.lock_wait.plant[`wait_took;.z.i;string .z.h];
    / The holder lets go the moment the waiter first reports, as a writer finishing its window would.
    let_go:{[path;text;f] .qt.qetl.job.bounded.state.lock_wait.said,:enlist f; if[`waiting=f`event; .qetl.job.bounded.state.rm_lock path]}[path];
    r:.qt.qetl.job.bounded.state.lock_wait.reporting[path;{[let_go;p] .qetl.job.bounded.state.lock_say:let_go; .qetl.job.bounded.state.take_lock_file[p;0D00:00:05;.z.i]}[let_go]];
    .qunit.assertTrue[first r;"the take succeeds once the holder lets go"];
    .qunit.assertEquals[.qt.qetl.job.bounded.state.lock_wait.said@\:`event;`waiting`took;"it said it was waiting, then that it took the lock"];
    .qunit.assertEquals[(last .qt.qetl.job.bounded.state.lock_wait.said)`holder;"this process";"the lock is now this process's"];
    .qetl.job.bounded.state.rm_lock path};

.qt.qetl.job.bounded.state.lock_wait.test_an_uncontended_take_says_nothing:{[t]
    path:.qt.qetl.job.bounded.state.lock_wait.path[`wait_quiet];
    .qetl.job.bounded.state.rm_lock path;
    r:.qt.qetl.job.bounded.state.lock_wait.reporting[path;{.qetl.job.bounded.state.take_lock_file[x;0D00:00:01;.z.i]}];
    .qunit.assertTrue[first r;"the lock is free, so it is taken"];
    .qunit.assertEquals[count .qt.qetl.job.bounded.state.lock_wait.said;0;"and nothing is reported: only a wait is"];
    .qetl.job.bounded.state.rm_lock path};

.qt.qetl.job.bounded.state.lock_wait.test_a_lock_records_the_operation_that_holds_it:{[t]
    saved:.qetl.job.bounded.state.op;
    .qetl.job.bounded.state.op:"uqs data compress";
    path:.qt.qetl.job.bounded.state.lock_wait.path[`lock_op];
    .qetl.job.bounded.state.rm_lock path;
    .qetl.job.bounded.state.take_lock_file[path;0D;.z.i];
    .qetl.job.bounded.state.op:saved;
    .qunit.assertEquals[(.qetl.job.bounded.state.read_owner path)`op;"uqs data compress";"the owner record names the operation"];
    .qunit.assertTrue[(.qetl.job.bounded.state.owner_desc path) like "*(uqs data compress)";"and a waiter's description of the holder says it"];
    .qetl.job.bounded.state.rm_lock path};

.qt.qetl.job.bounded.state.lock_wait.test_without_an_operation_set_the_holder_is_the_process_name_or_script:{[t]
    saved:.qetl.job.bounded.state.op;
    .qetl.job.bounded.state.op:"";
    got:.qetl.job.bounded.state.holder_op[];
    .qetl.job.bounded.state.op:saved;
    n:.qetl.run.proc_name[];
    .qunit.assertEquals[got;$[(-11h=type n) and not null n; string n; string .z.f];"the TorQ name, else the script"]};

/ A child q that loads lock_wait.q alone, as scripts/hdb/lock.q does without the rest of the ETL: the holder still
/ names its process through process_name.q, which lock_wait.q loads (#3568).
.qt.qetl.job.bounded.state.lock_wait.test_a_loader_without_run_q_still_names_the_holder:{[t]
    dir:first system "mktemp -d";
    f:dir,"/child.q";
    (hsym `$f) 0: ("\\l src/etl/core/lock_wait.q";"-1 .qetl.job.bounded.state.holder_op[];";"exit 0");
    out:system "(",(first .z.X)," ",f," -q </dev/null 2>&1)";
    system "rm -rf ",dir;
    .qunit.assertEquals[out;enlist f;"no TorQ name outside TorQ, so the script, and no error"]};

.qt.qetl.job.bounded.state.lock_wait.test_the_default_report_goes_to_the_log_and_never_stops_the_wait:{[t]
    f:`event`path`holder`waited`remaining!(`waiting;"/x.write.lock";"pid 1";0D00:00:01;0D00:09:59);
    .qunit.assertEquals[.qetl.job.bounded.state.lock_say["waiting for a lock another process holds";f];::;
        "it logs, and a missing or failing log is trapped, so a report can never end a wait in an error"]};

/ #3088 ETL-10: _at is a position in time, so the lock functions that take a path say _file.
.qt.qetl.job.bounded.state.lock_wait.test_the_path_lock_functions_say_file_not_at:{[t]
    names:key `.qetl.job.bounded.state;
    .qunit.assertTrue[all `take_lock_file`release_lock_file in names;"take_lock_file and release_lock_file are defined"];
    .qunit.assertTrue[not any `take_lock_at`release_lock_at in names;"the _at spellings are gone"]};
