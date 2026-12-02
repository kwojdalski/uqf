/ test_complete_through_hdb.q - the six HDB twins' complete_through hooks run against a REAL partitioned HDB (#3102).
/ .
/ Every other test of a hook stubs the handle with a local lambda, so the query the hook ships is never run against a
/ mapped partition - and KDB-X refuses `exec` on a partitioned table with 'nyi, which is what the hooks used to send. This
/ one maps a small HDB in a child process (tests/q/run_complete_through_hdb.q) whose newest partition is EMPTY, runs each
/ hook through a loopback handle, and asserts the instant it answers: the newest row of the newest partition that holds
/ one, never -0Wp from the empty day. Needs a q that can map a partitioned HDB: KDB-X.

/ The child's answers, as a dictionary of source name to the text it printed.
.qt.qetl.complete_through.hdb.child:{[]
    dir:first system "mktemp -d";
    out:system "env ",.qt.support.q_interpreter[]," tests/q/run_complete_through_hdb.q ",dir," -q < /dev/null 2>&1";
    system "rm -rf ",dir;
    r:"|" vs/: out where out like "RESULT|*";
    if[0=count r; '"run_complete_through_hdb: no result - ",last out];
    (`$r[;1])!r[;2]}

.qt.qetl.complete_through.hdb.test_every_hook_walks_back_over_an_empty_newest_partition:{[t]
    a:.qt.qetl.complete_through.hdb.child[];
    newest:"2026.09.16D10:00:05.000000000";
    .qunit.assertEquals[a`mapped_newest_stamp;newest;"the helper skips the empty day"];
    .qunit.assertEquals[a`vol_book;newest;"vol_book answers from the books of the day before"];
    .qunit.assertEquals[a`vol_history;newest;"vol_history"];
    .qunit.assertEquals[a`vol_trades;newest;"vol_trades"];
    .qunit.assertEquals[a`exec_benchmark_history;newest;"exec_benchmark_history"];
    / fills and trades are also bounded by the books they are judged against, a step behind the newest book
    .qunit.assertEquals[a`exec_benchmark_fills;"2026.09.16D09:59:05.000000000";"exec_benchmark_fills: the fills' newest, less the books' reach"];
    .qunit.assertEquals[a`exec_benchmark_trades;"2026.09.16D09:59:05.000000000";"exec_benchmark_trades"]};
