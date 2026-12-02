/ run_complete_through_hdb.q - the six HDB twins' complete_through hooks against a REAL partitioned HDB. Run as a CHILD
/ process by test_complete_through_hdb.q: q tests/q/run_complete_through_hdb.q <scratch dir>
/ .
/ Builds three dates of market_data, executions and crypto_public_trades under the directory, the newest date EMPTY (its
/ directory made, no row landed), maps them, and prints one RESULT|<source>|<answer> line per source. The hooks are sent
/ through a loopback handle, so the lambda each one ships runs here, against the mapped partitions - where KDB-X refuses
/ `exec` on a partitioned table with 'nyi. A test that stubs the handle never runs the lambda and cannot see that.

dir:first .z.x; root:hsym `$dir;
sy:`X`Y; vn:`V1`V2;
t0:2026.09.15D10:00:00;
mk:{[d;n] t:(`timestamp$d)+10:00:00.000000000+0D00:00:01*til n;
    r:([] time:t; sym:n#sy; source:n#vn; market:`crypto; source_time:t; bid:n#1f; ask:n#1.1; clock:`venue;
        bid_prices:n#enlist 1 0.9; bid_sizes:n#enlist 1 1f; ask_prices:n#enlist 1.1 1.2; ask_sizes:n#enlist 1 1f);
    `sym`source`source_time xasc r};
{[root;d;n]
    market_data::mk[d;n]; .Q.dpft[root;d;`sym;`market_data];
    executions::select time, sym, source_time, venue:`LPX, side:1, size:1f, price:1f, fill_id:"f", clock:`venue from mk[d;n];
    .Q.dpft[root;d;`sym;`executions];
    crypto_public_trades::select time, sym, source_time, venue:`V1, price:1f, size:1f from mk[d;n];
    .Q.dpft[root;d;`sym;`crypto_public_trades]}[root]'[2026.09.15 2026.09.16 2026.09.17;4 6 0];
system "l src/init.q"; system "l src/etl/init.q";
system "l ",dir;
h:{value x};
say:{[n;v] -1 "RESULT|",string[n],"|",string v};
say[`mapped_newest_stamp;.qetl.mapped.newest_stamp[`executions;`source_time]];
say[`vol_book;.qpipe.source.hdb_vol_book.complete_through h];
say[`vol_history;.qpipe.source.hdb_vol_history.complete_through h];
say[`vol_trades;.qpipe.source.hdb_vol_trades.complete_through h];
say[`exec_benchmark_fills;.qpipe.source.hdb_exec_benchmark_fills.complete_through h];
say[`exec_benchmark_history;.qpipe.source.hdb_exec_benchmark_history.complete_through h];
say[`exec_benchmark_trades;.qpipe.source.hdb_exec_benchmark_trades.complete_through h];
exit 0
