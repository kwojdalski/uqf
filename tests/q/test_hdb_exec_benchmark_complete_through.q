/ test_hdb_exec_benchmark_complete_through.q - the execution benchmark twins' complete_through hooks run against a REAL partitioned HDB (#3102).
/ .
/ Every other test of a hook stubs the handle, so the query the hook ships never runs against a mapped partition - and
/ KDB-X refuses `exec` on a partitioned table with 'nyi, which is what these hooks used to send. This maps a small HDB
/ whose newest partition is EMPTY in a child q (.qt.support.complete_through_on_hdb) and asserts each hook answers the
/ newest row of the newest partition that holds one, never -0Wp from the empty day - capped, since #3342, by what that partition's date
/ can vouch for (.qetl.mapped.held_cap): its midnight, as a row stamped before the newest can be in the next partition. Needs KDB-X to map the HDB.

.qt.qetl.complete_through.hdb_exec_benchmark.test_every_benchmark_hook_walks_back_over_an_empty_newest_partition:{[t]
    a:.qt.support.complete_through_on_hdb `hdb_exec_benchmark_fills`hdb_exec_benchmark_history`hdb_exec_benchmark_trades;
    .qunit.assertEquals[a`hdb_exec_benchmark_history;"2026.09.16D00:00:00.000000000";"history: the newest book, capped by its partition's date"];
    / fills and trades are bounded by the books they are judged against too, a step behind the newest book
    .qunit.assertEquals[a`hdb_exec_benchmark_fills;"2026.09.15D23:59:00.000000000";"fills: their newest, less the books' reach"];
    .qunit.assertEquals[a`hdb_exec_benchmark_trades;"2026.09.15D23:59:00.000000000";"trades"]};
