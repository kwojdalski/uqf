/ test_io_hdb_adopt.q - a q child adopts the root hold its parent took for it (.qetl.io.adopt_hold, #3106).
/ .
/ The parent here is this test process: it takes the root exclusively as itself, so the owner the lock
/ records is its pid, and a real child q is started with `-holder <pid>`. The child is exec'd straight from the
/ shell, so its parent is this process and no intermediate shell.

.qt.qetl.io.adopt.beforeNamespace_scratch:{[]
    system"rm -rf build/test-adopt";
    system"mkdir -p build/test-adopt/hdb"};

.qt.qetl.io.adopt.root:hsym `$"build/test-adopt/hdb"

/ The child's script: take the root's writes as the flags say, and report what happened.
.qt.qetl.io.adopt.child:{[]
    f:hsym `$"build/test-adopt/child.q";
    f 0: (
        "\\l src/etl/core/backfill_state.q";
        "\\l src/etl/core/lock_wait.q";
        "\\l src/etl/core/io_hdb.q";
        "\\l src/etl/core/io_hdb_claims.q";
        ".qetl.io.hdb_lock_wait:0D00:00:00.2;";
        "r:hsym `$.z.x 0;";
        "h:.Q.opt[.z.x]`holder;";
        "a:$[count h; .[{(1b;.qetl.io.adopt_hold[x;\"J\"$first y])};(r;h);{(0b;x)}]; (1b;\"\")];";
        "if[not first a; -1 \"ADOPT|\",last a; exit 0];";
        "b:@[{(1b;.qetl.io.locked[x;{[n] n+41};enlist 1])};r;{(0b;x)}];";
        "c:@[{(1b;.qetl.io.claimed[x;`$\"trade/*\";{[n] n+1};enlist 1])};r;{(0b;x)}];";
        "-1 \"LOCKED|\",$[first b; string last b; last b];";
        "-1 \"CLAIMED|\",$[first c; string last c; last c];";
        "exit 0")}

/ Run the child; the lines it printed. Its output comes back from `system` itself: with the output redirected
/ to a file the lines never arrive in it.
/ @param flags the child's flags after the root, a string
.qt.qetl.io.adopt.run:{[flags]
    .qt.qetl.io.adopt.child[];
    @[system;"exec env ",.qt.support.q_interpreter[]," build/test-adopt/child.q ",1_string[.qt.qetl.io.adopt.root]," ",flags," < /dev/null 2>&1";{enlist "CHILD FAILED|",x}]}

.qt.qetl.io.adopt.clear:{[]
    r:.qt.qetl.io.adopt.root;
    system"rm -rf ",.qetl.io.hdb_claims[r]," ",.qetl.io.hdb_lock[r]," ",.qetl.io.hdb_sym_lock[r];
    .qetl.io.holding:`symbol$()}

.qt.qetl.io.adopt.test_a_child_adopts_its_parents_hold_and_its_locked_calls_run_at_once:{[t]
    .qt.qetl.io.adopt.clear[];
    r:.qt.qetl.io.adopt.root;
    .qetl.io.exclusive_take[r;0D;.z.i];
    got:.qt.qetl.io.adopt.run["-holder ",string .z.i];
    .qetl.io.exclusive_give[r;.z.i];
    .qunit.assertEquals[got;("LOCKED|42";"CLAIMED|2");"locked and claimed inside the adopted hold, with no wait and no refusal"]};

.qt.qetl.io.adopt.test_a_child_without_the_flag_is_refused_by_its_parents_hold:{[t]
    .qt.qetl.io.adopt.clear[];
    r:.qt.qetl.io.adopt.root;
    .qetl.io.exclusive_take[r;0D;.z.i];
    got:.qt.qetl.io.adopt.run[""];
    .qetl.io.exclusive_give[r;.z.i];
    .qunit.assertTrue[("LOCKED|"~7#got 0) and 0<count (got 0) ss "could not take the lock within";"the hold is the parent's, so without adopting it the child waits and is refused"];
    .qunit.assertTrue[("CLAIMED|"~8#got 1) and 0<count (got 1) ss "could not take the lock within";"and a claim too"]};

.qt.qetl.io.adopt.test_only_the_parents_pid_is_adopted:{[t]
    .qt.qetl.io.adopt.clear[];
    r:.qt.qetl.io.adopt.root;
    other:"J"$first system"ps -o ppid= -p ",string .z.i;
    .qetl.io.exclusive_take[r;0D;other];
    got:.qt.qetl.io.adopt.run["-holder ",string other];
    .qetl.io.exclusive_give[r;other];
    .qunit.assertTrue[(first got) like "ADOPT|hdb hold: pid ",string[other]," is not this process's parent*";"a holder that is not the child's parent is refused, whoever the lock names"]};

.qt.qetl.io.adopt.test_a_parent_that_does_not_hold_the_root_is_not_adopted:{[t]
    .qt.qetl.io.adopt.clear[];
    got:.qt.qetl.io.adopt.run["-holder ",string .z.i];
    .qunit.assertTrue[("ADOPT|hdb hold: "~16#first got) and 0<count (first got) ss "is not held by pid ",string .z.i;"a flag cannot make up a hold the lock does not record"]};

.qt.qetl.io.adopt.test_adopting_gives_nothing_back:{[t]
    .qt.qetl.io.adopt.clear[];
    r:.qt.qetl.io.adopt.root;
    .qetl.io.exclusive_take[r;0D;.z.i];
    .qt.qetl.io.adopt.run["-holder ",string .z.i];
    .qunit.assertTrue[not ()~key hsym `$.qetl.io.hdb_lock r;"the child's exit leaves the parent's lock in place"];
    .qetl.io.exclusive_give[r;.z.i]};
