/ run_complete_through_hdb.q - HDB twins' complete_through hooks against a REAL partitioned HDB. Run as a CHILD process
/ through .qt.support.complete_through_on_hdb: q tests/q/run_complete_through_hdb.q <scratch dir> <source> [<source> ...]
/ .
/ Builds three dates of market_data, executions, crypto_book and crypto_public_trades under the directory, the newest date EMPTY (its
/ directory made, no row landed), maps them, and prints one RESULT|<source>|<answer> line per source named on the command
/ line (`.qpipe.source.<source>.complete_through`). It names no source itself, so a feature's removal takes only its own test. The hooks are sent
/ through a loopback handle, so the lambda each one ships runs here, against the mapped partitions - where KDB-X refuses
/ `exec` on a partitioned table with 'nyi. A test that stubs the handle never runs the lambda and cannot see that.

dir:first .z.x; root:hsym `$dir;
sy:`X`Y; vn:`V1`V2;
t0:2026.09.15D10:00:00;
mk:{[d;n] t:(`timestamp$d)+10:00:00.000000000+0D00:00:01*til n;
    r:([] time:t; sym:n#sy; venue:n#vn; market:`crypto; source_time:t; bid:n#1f; ask:n#1.1; clock:`venue;
        bid_prices:n#enlist 1 0.9; bid_sizes:n#enlist 1 1f; ask_prices:n#enlist 1.1 1.2; ask_sizes:n#enlist 1 1f);
    `sym`venue`source_time xasc r};
{[root;d;n]
    market_data::mk[d;n]; .Q.dpft[root;d;`sym;`market_data];
    executions::select time, sym, source_time, venue:`LPX, side:1, size:1f, price:1f, fill_id:"f", clock:`venue from mk[d;n];
    .Q.dpft[root;d;`sym;`executions];
    crypto_public_trades::select time, sym, source_time, venue:`V1, price:1f, size:1f from mk[d;n];
    .Q.dpft[root;d;`sym;`crypto_public_trades];
    crypto_book::select time, sym, venue, source_time, bid_prices, bid_sizes, ask_prices, ask_sizes from mk[d;n];
    .Q.dpft[root;d;`sym;`crypto_book]}[root]'[2026.09.15 2026.09.16 2026.09.17;4 6 0];
system "l src/init.q"; system "l src/etl/init.q";
system "l ",dir;
h:{value x};
say:{[n;v] -1 "RESULT|",string[n],"|",string v};
{[n] say[n;(get `$".qpipe.source.",string[n],".complete_through") h]} each `$1_.z.x;
exit 0
