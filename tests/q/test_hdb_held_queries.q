/ test_hdb_held_queries.q - the held_* reads of the two replace workers run against a real date-partitioned HDB (.qt.qetl.hdb_held).
/ .
/ `exec ... from <partitioned table> where date in ...` is 'nyi on KDB-X, so once the target had a partition every later window of both
/ workers failed; the IPC tests stub the handle with a function and never meet a partitioned table.

/ An HDB root with one partition of each table, and a child q serving it: `pid`h`root.
.qt.qetl.hdb_held.start:{[]
    root:first system"mktemp -d";
    r:hsym `$root;
    eb:.Q.en[r;([] time:2026.09.17D10:00:00 2026.09.17D11:00:00 2026.09.17D12:00:00; trade_time:2026.09.17D10:00:00 2026.09.17D11:00:00 2026.09.17D12:00:00;
        sym:`EURUSD`GBPUSD`USDJPY; feed:`fill`fill`quote; venue:3#`V1; trade_id:("f1";"f2";"f3"); benchmark:`pretrade_cost`pretrade_cost`pretrade_cost; val:1 0n 3f)];
    `exec_benchmark set eb; .Q.dpft[r;2026.09.17;`sym;`exec_benchmark]; ![`.;();0b;enlist `exec_benchmark];
    rp:.Q.en[r;([] source_time:2026.09.17D10:00:00 2026.09.17D11:00:00; sym:`EURUSD`GBPUSD; definition:`mid`touch)];
    `reference_price set rp; .Q.dpft[r;2026.09.17;`sym;`reference_price]; ![`.;();0b;enlist `reference_price];
    port:.qt.support.free_port[];
    pid:.qt.support.spawn_q["tests/q/ipc_part_hdb.q ",root;port;"";"/dev/null"];
    if[not .qt.support.wait_listening[port;100]; .qt.support.stop_pid pid; '"hdb_held: the child q did not start"];
    `pid`h`root!(pid;hopen `$":localhost:",string port;root)}

.qt.qetl.hdb_held.stop:{[c] hclose c`h; .qt.support.stop_pid c`pid; system"rm -rf ",c`root}

.qt.qetl.hdb_held.test_held_pretrade_syms_reads_a_partitioned_target:{[t]
    c:.qt.qetl.hdb_held.start[];
    r:.[.qpipe.source.hdb_exec_benchmark_fills.held_pretrade_syms;(c`h;2026.09.17D00:00:00;2026.09.18D00:00:00);{(`err;x)}];
    of:.[.qpipe.source.hdb_exec_benchmark_fills.held_pretrade;(c`h;2026.09.17D00:00:00;2026.09.18D00:00:00;("f1";"f2";"f9"));{(`err;x)}];
    .qt.qetl.hdb_held.stop c;
    .qunit.assertEquals[of;([] sym:enlist `EURUSD; venue:enlist `V1; trade_id:enlist "f1");"of the fills asked for, the one with a value"];
    .qunit.assertEquals[r;enlist `EURUSD;"the fill syms with a non-null pretrade_cost in the window"]};

.qt.qetl.hdb_held.test_held_definitions_reads_a_partitioned_target:{[t]
    c:.qt.qetl.hdb_held.start[];
    r:.[.qpipe.source.hdb_reference_price.held_definitions;(c`h;2026.09.17D00:00:00;2026.09.18D00:00:00);{(`err;x)}];
    .qt.qetl.hdb_held.stop c;
    .qunit.assertEquals[asc r;`mid`touch;"the definitions priced in the window"]};
