/ q_benchmark.q - the benchmark matrix as a source (.qpipe.source.q_benchmark).
/ .
/ A source with nothing behind it but q processes. One WINDOW is one RUN: the query
/ runs every case of the matrix in a child process of every declared interpreter and
/ returns a row per case, interpreter and size. The child is the interpreter's own, so
/ the timing is its own: this process only builds a script, starts the child, reads the
/ lines it prints and keeps no time itself.
/ .
/ DECLARED INTERPRETERS are data: name, path, kind (kdbx or peachq) and version. Unless
/ UQF_BENCH_INTERPRETERS names a csv of those four columns, they are found: the KDB-X
/ q in ~/.kx/bin, the checkout's ./q, and each PeachQ build cached under
/ ~/.cache/uqf/peachq. One that is not there is reported as a `skipped` row, never faked.
/ .
/ THE CASES are registered as q lambdas (child.case) and shipped to the child as the
/ lambdas' own text: the child runs exactly what is written here. Four groups: core,
/ storage, ipc and framework. A case that throws, or is nyi, is `unsupported` with its
/ error; a child that dies takes its unreported cases to `crashed`, and each is then
/ retried alone, so one crash is one row. Data is arithmetic, never random, so every
/ interpreter times and answers on the same rows. The answer is hashed after
/ rounding floats to 1e-6 (child.canon), so two hashes differ only when two answers do.
/ .
/ SETTINGS, as UQF_<KEY> (.qetl.cfg): bench_sizes (default: the credential, the size in
/ rows), bench_reps, bench_warmup, bench_groups, bench_interpreters, bench_max_size. The credential,
/ which the mock transport reads as an integer, is the default size.
/ Memory: mem_bytes is .Q.w[]`used after a run minus before it, with its result held.

\d .

.qpipe.source.q_benchmark.source_name:`q_benchmark
.qpipe.source.q_benchmark.columns:`time`run_id`interpreter`kind`version`case_name`case_group`size`reps`median_ns`p10_ns`p90_ns`min_ns`rows_per_sec`mem_bytes`result_hash`status`error
.qpipe.source.q_benchmark.types:"pgsssssjjjjjjfjCsC"
.qpipe.source.q_benchmark.time_column:`time
/ A run_id is minted per run and is in the key, so rows of two runs never collide.
.qpipe.source.q_benchmark.row_key:`run_id`interpreter`case_name`size
.qpipe.source.q_benchmark.tz:`UTC
.qpipe.source.q_benchmark.kinds:`kdbx`peachq
.qpipe.source.q_benchmark.groups:`core`storage`ipc`framework
/ The ports a case must never use: other processes of this tree live there.
.qpipe.source.q_benchmark.reserved_ports:15108 15601 17771
/ The most rows a case may be given unless bench_max_size says otherwise: the largest case holds a few copies in memory.
.qpipe.source.q_benchmark.max_size:10000000
.qpipe.source.q_benchmark.line_tag:"QBENCH|"
.qpipe.source.q_benchmark.env_tag:"QBENCHENV|"

/ ------------------------------------------------------------ THE CHILD
/ Everything below up to `child.main` runs in the interpreter under test.

/ The cases: name -> group, determinism, rows, setup, run, teardown.
.qpipe.source.q_benchmark.child.reg:([name:`symbol$()] grp:`symbol$(); rows:(); setup:(); run:(); teardown:())
.qpipe.source.q_benchmark.child.cfg:()!()
.qpipe.source.q_benchmark.child.tree_error:""

/ Register a case. `setup` takes the size and returns the state; `run` takes the state and returns the answer; `teardown` takes the state.
/ @param name the case
/ @param grp its group
/ @param rows a function of the size: rows a run processes, for rows a second
/ @param setup {[n] state}, not timed
/ @param run {[state] answer}, timed
/ @param teardown {[state] ::}, not timed
/ @return ::
/ @eg .qpipe.source.q_benchmark.child.case[`sort_float;`core;{[n] n};{[n] til n};{[s] asc s};{[s] ::}]
.qpipe.source.q_benchmark.child.case:{[name;grp;rows;setup;run;teardown]
    `.qpipe.source.q_benchmark.child.reg upsert (name;grp;rows;setup;run;teardown);
    }

/ Deterministic float prices on a 0.01 grid, 100 to 110.
/ @param n rows
/ @return n floats
/ @eg .qpipe.source.q_benchmark.child.px 3
.qpipe.source.q_benchmark.child.px:{[n] 100f+0.01*"f"$((til n)*7919) mod 1000}

/ Synthetic trades over 50 symbols, a millisecond apart.
/ @param n rows
/ @return a table of time, sym, side, qty and px
/ @eg .qpipe.source.q_benchmark.child.trades 5
.qpipe.source.q_benchmark.child.trades:{[n]
    syms:`$"S",/:string 10+til 50;
    ([] time:2026.01.01D00:00:00.100000000+1000000*til n; sym:syms ((til n)*31) mod 50; side:(1 -1)@(til n) mod 2;
        qty:"f"$1+((til n)*17) mod 100; px:.qpipe.source.q_benchmark.child.px n)}

/ Trades and quotes over 5 symbols, built so every quote window holds quotes: quotes every 2ms from the start, a symbol every 5th.
/ @param n rows of trades
/ @return a dictionary of t (trades) and q (n div 2 quotes, sorted by sym then time, p# on sym)
/ @eg .qpipe.source.q_benchmark.child.tq 10
.qpipe.source.q_benchmark.child.tq:{[n]
    syms:`$"S",/:string til 5;
    m:2|n div 2;
    t:([] time:2026.01.01D00:00:00.100000000+1000000*til n; sym:syms (til n) mod 5; qty:"f"$1+((til n)*17) mod 100);
    q:([] time:2026.01.01D00:00:00.000000000+2000000*til m; sym:syms (til m) mod 5; bid:99f+0.01*"f"$((til m)*13) mod 100);
    q:update `p#sym from `sym`time xasc q;
    `t`q!(t;q)}

/ Reduce an answer to what two interpreters must agree on: floats to 1e-6, enums to symbols, attributes dropped.
/ @param x any answer
/ @return a q value whose serialisation is the same where the answers are
/ @eg .qpipe.source.q_benchmark.child.canon 1.0000001 2f
.qpipe.source.q_benchmark.child.canon:{[x]
    t:type x;
    $[98h=t; (cols x;.qpipe.source.q_benchmark.child.canon each value flip x);
      99h=t; (.qpipe.source.q_benchmark.child.canon key x;.qpipe.source.q_benchmark.child.canon value x);
      0h=t; .qpipe.source.q_benchmark.child.canon each x;
      / 1e6*x saturates a long above about 9.2e12: those keep their float, so two large answers do not hash alike (#3543)
      (abs t) in 8 9h; {[v] i:(null v) or 9e12>abs v; (i;"j"$1e6*?[i;v;0f];?[i;0f;v])} x;
      (abs t) within 20 76h; `$string x;
      (t>0) and t<20; `#x;
      t>99h; string x;
      x]}

/ The hash of an answer, as 32 hex characters.
/ @param x any answer
/ @return the md5 of its canonical form
/ @eg .qpipe.source.q_benchmark.child.hash 1 2 3
.qpipe.source.q_benchmark.child.hash:{[x] raze string md5 "c"$-8!.qpipe.source.q_benchmark.child.canon x}

/ The q-th quantile of sorted times, by nearest rank.
/ @param ts ascending longs
/ @param p a fraction from 0 to 1
/ @return a long
/ @eg .qpipe.source.q_benchmark.child.pct[1 2 3 4 5j;0.5]
.qpipe.source.q_benchmark.child.pct:{[ts;p] ts "j"$floor 0.5+p*(-1+count ts)}

/ Text safe on one output line: no bar, no line break.
/ @param x a string or symbol
/ @return a string of at most 300 characters
/ @eg .qpipe.source.q_benchmark.child.clean "a|b"
.qpipe.source.q_benchmark.child.clean:{[x] s:$[-11h=type x; string x; x]; s:s where not s in "|\n\r"; (300&count s)#s}

/ Time one case: setup, warmup, timed runs, teardown.
/ @param name a registered case
/ @param n the size
/ @return a dict of the facts the parent records
/ @throws whatever the case's setup or run throws, and a type error outside a benchmark child (there is no child.cfg to read)
/ @eg .qpipe.source.q_benchmark.child.measure[`sort_float;100]  ->  throws
.qpipe.source.q_benchmark.child.measure:{[name;n]
    c:.qpipe.source.q_benchmark.child.reg name;
    cfg:.qpipe.source.q_benchmark.child.cfg;
    st:c[`setup] n;
    f:{[c;st;cfg]
        do[cfg`warmup; c[`run] st];
        ts:`long$();
        do[cfg`reps; .Q.gc[]; t0:.z.p; r:c[`run] st; ts,:"j"$.z.p-t0];
        r:(::); .Q.gc[]; u0:.Q.w[]`used; r:c[`run] st; mem:0|(.Q.w[]`used)-u0;
        ts:asc ts;
        `reps`median_ns`p10_ns`p90_ns`min_ns`mem_bytes`result_hash!(count ts;"j"$med ts;.qpipe.source.q_benchmark.child.pct[ts;0.1];.qpipe.source.q_benchmark.child.pct[ts;0.9];first ts;mem;.qpipe.source.q_benchmark.child.hash r)};
    out:@[f[c;st];cfg;{[e] `err`msg!(1b;e)}];
    @[c`teardown;st;::];
    if[`err in key out; 'out`msg];
    out,enlist[`rows]!enlist c[`rows] n}

/ Print one case's line for the parent to read.
/ @param name the case
/ @param grp its group
/ @param n the size
/ @param r the result dict of `measure`, or the error text
/ @return ::
/ @eg .qpipe.source.q_benchmark.child.emit[`x;`core;1;"nyi"]
.qpipe.source.q_benchmark.child.emit:{[name;grp;n;r]
    ok:99h=type r;
    rps:$[ok;$[r[`median_ns]>0; "j"$r[`rows]%r[`median_ns]*1e-9; 0j]; 0j];
    f:$[ok;
        (`ok;r`reps;r`median_ns;r`p10_ns;r`p90_ns;r`min_ns;rps;r`mem_bytes;r`result_hash;"");
        ("unsupported";"0";"0";"0";"0";"0";"0";"0";"";.qpipe.source.q_benchmark.child.clean r)];
    -1 "QBENCH|","|" sv {$[10h=type x; x; string x]} each (name;grp;n),f}

/ The tree, loaded once, for the framework cases.
/ @return 1b, or throws what the load threw
/ @eg .qpipe.source.q_benchmark.child.tree[]
.qpipe.source.q_benchmark.child.tree:{[]
    if[count e:.qpipe.source.q_benchmark.child.tree_error; 'e];
    if[`.qf.exec.markout_at_horizons in key `.qf.exec; :1b];
    r:@[{system "l src/init.q"; system "l src/etl/core/fix.q"; ""};::;{[e] "tree load: ",e}];
    .qpipe.source.q_benchmark.child.tree_error:r;
    if[count r; 'r];
    1b}

/ Run the child's cases and print a line each, then exit.
/ @return never
/ @eg .qpipe.source.q_benchmark.child.main[]
.qpipe.source.q_benchmark.child.main:{[]
    cfg:.qpipe.source.q_benchmark.child.cfg;
    -1 "QBENCHENV|","|" sv (.Q.f[1;.z.K];string .z.k;string .z.o);
    {[cfg;nm]
        r:@[.qpipe.source.q_benchmark.child.measure[;cfg`size];nm;{[e] e}];
        .qpipe.source.q_benchmark.child.emit[nm;.qpipe.source.q_benchmark.child.reg[nm]`grp;cfg`size;r]}[cfg] each cfg`cases;
    exit 0}

/ The text the child is made of: its functions, as written here.
.qpipe.source.q_benchmark.child.lib:`.qpipe.source.q_benchmark.child.case`.qpipe.source.q_benchmark.child.px`.qpipe.source.q_benchmark.child.trades`.qpipe.source.q_benchmark.child.tq`.qpipe.source.q_benchmark.child.canon`.qpipe.source.q_benchmark.child.hash`.qpipe.source.q_benchmark.child.pct`.qpipe.source.q_benchmark.child.clean`.qpipe.source.q_benchmark.child.measure`.qpipe.source.q_benchmark.child.emit`.qpipe.source.q_benchmark.child.tree`.qpipe.source.q_benchmark.child.compress`.qpipe.source.q_benchmark.child.serve`.qpipe.source.q_benchmark.child.main

/ ------------------------------------------------------------ THE CASES
\d .

.qpipe.source.q_benchmark.child.case[`sort_float;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.px n};{[s] asc s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`xasc_table;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.trades n};{[s] `px`sym xasc s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`select_where;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.trades n};{[s] select from s where px>105, sym in `S10`S11`S12};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`group_by;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.trades n};{[s] select n:count i, q:sum qty, a:avg px by sym from s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`aj;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.tq n};{[s] aj[`sym`time;s`t;s`q]};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`wj;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.tq n};{[s] wj[(-20000000 0)+\:(s`t)`time;`sym`time;s`t;(s`q;(max;`bid);(min;`bid))]};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`lj;`core;{[n] n};{[n] `t`r!(.qpipe.source.q_benchmark.child.tq[n]`t;([sym:`$"S",/:string til 5] w:1 2 3 4 5f))};{[s] (s`t) lj s`r};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`ij;`core;{[n] n};{[n] `t`r!(.qpipe.source.q_benchmark.child.tq[n]`t;([sym:`$"S",/:string 1 2 3 7] w:1 2 3 4f))};{[s] (s`t) ij s`r};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`ej;`core;{[n] n};{[n] `t`r!(.qpipe.source.q_benchmark.child.tq[n]`t;([] sym:`$"S",/:string 1 2 3 7; w:1 2 3 4f))};{[s] ej[`sym;s`t;s`r]};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`uj;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.trades n};{[s] h:(count s) div 2; (h#s) uj (select time, sym, extra:qty from h _ s)};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`like_symbol;`core;{[n] n};{[n] (.qpipe.source.q_benchmark.child.trades n)`sym};{[s] s like "S1*"};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`ss_strings;`core;{[n] n div 10};{[n] string each til n div 10};{[s] {x ss "1"} each s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`value_string;`core;{[n] n div 100};{[n] (2|n div 100)#enlist "1+2*3-4"};{[s] value each s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`parse_string;`core;{[n] n div 100};{[n] (2|n div 100)#enlist "sum 1 2 3+til 4"};{[s] count each parse each s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`json_write;`core;{[n] n div 10};{[n] select sym, side, qty:`long$qty from .qpipe.source.q_benchmark.child.trades n div 10};{[s] .j.j s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`json_read;`core;{[n] n div 10};{[n] .j.j select sym, side, qty:`long$qty from .qpipe.source.q_benchmark.child.trades n div 10};{[s] .j.k s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`each_lambda;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.px n};{[s] {x*2f} each s};{[s] ::}] / noqa: QR004 each against a vector is what is measured
.qpipe.source.q_benchmark.child.case[`vector_op;`core;{[n] n};{[n] .qpipe.source.q_benchmark.child.px n};{[s] s*2f};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`peach_chunks;`core;{[n] n};{[n] 8 cut "f"$til n};{[s] {sum x*x} peach s};{[s] ::}]

/ Storage: each run writes under the child's scratch directory (cfg`dir), enumerated against its own sym file.
.qpipe.source.q_benchmark.child.case[`splay_set;`storage;{[n] n};{[n] .qpipe.source.q_benchmark.child.trades n};{[s] (hsym `$(.qpipe.source.q_benchmark.child.cfg`dir),"/splay/") set .Q.en[hsym `$(.qpipe.source.q_benchmark.child.cfg`dir),"/splay_sym";s]; count s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`splay_get;`storage;{[n] n};{[n] d:hsym `$(.qpipe.source.q_benchmark.child.cfg`dir),"/get/"; d set .Q.en[hsym `$(.qpipe.source.q_benchmark.child.cfg`dir),"/get_sym";.qpipe.source.q_benchmark.child.trades n]; d};{[s] t:get s; select n:count i, q:sum qty from t};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`enumerate;`storage;{[n] n};{[n] .qpipe.source.q_benchmark.child.trades n};{[s] e:.Q.en[hsym `$(.qpipe.source.q_benchmark.child.cfg`dir),"/en";s]; `$string e`sym};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`partition_write;`storage;{[n] n};{[n] `qbt set .qpipe.source.q_benchmark.child.trades n; hsym `$(.qpipe.source.q_benchmark.child.cfg`dir),"/hdb"};{[s] .Q.dpft[s;2026.01.01;`sym;`qbt]; .Q.dpft[s;2026.01.02;`sym;`qbt]; count qbt};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`mmap_read;`storage;{[n] n};{[n] `qbt set .qpipe.source.q_benchmark.child.trades n; r:(.qpipe.source.q_benchmark.child.cfg`dir),"/mmap"; .Q.dpft[hsym `$r;2026.01.01;`sym;`qbt]; r};{[s] t:get hsym `$s,"/2026.01.01/qbt/"; select n:count i, q:sum qty from t};{[s] ::}]
.qpipe.source.q_benchmark.child.compress:{[algo;level;n]
    d:.qpipe.source.q_benchmark.child.cfg`dir;
    src:hsym `$d,"/cmp_src_",string algo;
    dst:hsym `$d,"/cmp_dst_",string[algo],"_",string level;
    src set .qpipe.source.q_benchmark.child.px n;
    @[hdel;dst;::];
    -19!(src;dst;17;algo;level);
    sum get dst}
.qpipe.source.q_benchmark.child.case[`compress_gzip;`storage;{[n] n};{[n] n};{[s] .qpipe.source.q_benchmark.child.compress[2;6;s]};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`compress_snappy;`storage;{[n] n};{[n] n};{[s] .qpipe.source.q_benchmark.child.compress[3;0;s]};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`compress_lz4hc;`storage;{[n] n};{[n] n};{[s] .qpipe.source.q_benchmark.child.compress[4;9;s]};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`compress_zstd;`storage;{[n] n};{[n] n};{[s] .qpipe.source.q_benchmark.child.compress[5;3;s]};{[s] ::}]

/ IPC: a child of this interpreter on a free port, found by trying ports from 45000 up and never the reserved ones.
/ @param exe the interpreter's path
/ @param banned ports never to use
/ @return a dict of p (the port) and h (the handle)
/ @throws error when no port is free or the server does not answer
/ @eg .qpipe.source.q_benchmark.child.serve["/usr/local/bin/q";15108 15601]
.qpipe.source.q_benchmark.child.serve:{[exe;banned]
    token:"qb",string .z.i;
    ports:(45000+((.z.i mod 15000)+137*til 40) mod 15000) except banned;
    r:(::);
    i:0;
    while[(r~(::)) and i<count ports;
        p:ports i;
        i+:1;
        busy:@[{hclose hopen x; 1b};p;{[e] 0b}];
        if[not busy;
            system "(\"",exe,"\" -q -p ",string[p]," -qbtoken ",token," </dev/null >/dev/null 2>&1 &)";
            h:0N;
            tries:0;
            while[(null h) and tries<50;
                tries+:1;
                h:@[hopen;p;{[e] 0N}];
                if[null h; system "sleep 0.1"]];
            if[not null h; $[first (enlist token) in h".z.x"; r:`p`h!(p;h); hclose h]]]];  / untraced: asks a spawned child its argv, to tell it from a stranger on the port - not a source query
    if[r~(::); '"ipc: no free port answered"];
    r}

.qpipe.source.q_benchmark.child.case[`ipc_sync;`ipc;{[n] 200|n div 10};{[n] s:.qpipe.source.q_benchmark.child.serve[first .z.X;.qpipe.source.q_benchmark.reserved_ports]; s,enlist[`k]!enlist 200|n div 10};{[s] r:0; do[s`k; r:(s`h)"1+1"]; r};{[s] @[s`h;"exit 0";::]; @[hclose;s`h;::]}]
.qpipe.source.q_benchmark.child.case[`ipc_async;`ipc;{[n] 200|n div 10};{[n] s:.qpipe.source.q_benchmark.child.serve[first .z.X;.qpipe.source.q_benchmark.reserved_ports]; s,enlist[`k]!enlist 200|n div 10};{[s] do[s`k; (neg s`h)"1+1"]; (s`h)"1+1"};{[s] @[s`h;"exit 0";::]; @[hclose;s`h;::]}]
.qpipe.source.q_benchmark.child.case[`ipc_table;`ipc;{[n] n};{[n] s:.qpipe.source.q_benchmark.child.serve[first .z.X;.qpipe.source.q_benchmark.reserved_ports]; s,enlist[`t]!enlist .qpipe.source.q_benchmark.child.trades n};{[s] (s`h)({x};s`t)};{[s] @[s`h;"exit 0";::]; @[hclose;s`h;::]}]

/ Framework: the tree's own hot paths on synthetic data. The child loads src/init.q from its working directory, the tree's root.
.qpipe.source.q_benchmark.child.case[`fw_markout;`framework;{[n] n*2};{[n] .qpipe.source.q_benchmark.child.tree[]; tq:.qpipe.source.q_benchmark.child.tq n; t:tq`t; (([] sym:t`sym; time:t`time; side:(1 -1)@(til n) mod 2; price:100f+0.01*"f"$til n; pip_factor:10000j);select sym, time, mid:bid from tq`q)};{[s] .qf.exec.markout_at_horizons[s 1;s 0;0D00:00:00.010 0D00:00:00.050]};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`fw_vol_rv;`framework;{[n] n};{[n] .qpipe.source.q_benchmark.child.tree[]; ([] time:2026.01.01D00:00:00+1000000000*til n; mid:.qpipe.source.q_benchmark.child.px n)};{[s] .qf.mkt.vol_measure[`rv;s;::]};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`fw_fix_parse;`framework;{[n] 2|n div 10};{[n] .qpipe.source.q_benchmark.child.tree[]; {.qetl.fix.build["|";"FIX.4.4";35 55 54 38j;("8";"EURUSD";"1";string x)]} each 100+til 2|n div 10};{[s] .qetl.fix.parse each s};{[s] ::}]
.qpipe.source.q_benchmark.child.case[`fw_bars;`framework;{[n] n};{[n] t:.qpipe.source.q_benchmark.child.trades n; select source_time:time, sym, size:qty, price:px, bar_start:"p"$1000000000*("j"$time) div 1000000000 from t};{[s] 0!select open:first price, high:max price, low:min price, close:last price, volume:sum size, vwap:size wavg price, trades:count i by sym, bar_start from `source_time xasc s};{[s] ::}]

/ ------------------------------------------------------------ THE PARENT
\d .

/ The interpreters this run times: the rows of the csv UQF_BENCH_INTERPRETERS names, or those found on this machine.
/ @param spec the csv path, or "" for discovery
/ @return a table of name, path, kind and version
/ @throws error when the csv lacks a column or names another kind
/ @eg .qpipe.source.q_benchmark.interpreters ""
.qpipe.source.q_benchmark.interpreters:{[spec]
    t:$[count spec; ("SSSS";enlist ",")0:hsym `$spec; .qpipe.source.q_benchmark.discover[]];
    if[not `name`path`kind`version~cols t; '"bench_interpreters: the columns are name, path, kind and version"];
    if[count bad:exec distinct kind from t where not kind in .qpipe.source.q_benchmark.kinds; '"bench_interpreters: kind is kdbx or peachq, not ",", " sv string bad];
    t}

/ The interpreters at their usual places: KDB-X in ~/.kx/bin, the checkout's q, and each cached PeachQ build
/ (under ${XDG_CACHE_HOME:-~/.cache}/uqf/peachq, as scripts/peachq/resolve.py caches them). An entry is
/ <commit>-<platform>-<options digest>, so a build is named by its commit and digest: one commit built
/ with two sets of options is two interpreters.
/ @return a table of name, path, kind and version
/ @eg .qpipe.source.q_benchmark.discover[]
.qpipe.source.q_benchmark.discover:{[]
    home:getenv `HOME;
    root:$[count xdg:getenv `XDG_CACHE_HOME; xdg; home,"/.cache"];
    cached:@[system;"ls -d ",root,"/uqf/peachq/*/q 2>/dev/null";{[e] ()}];
    entry:{last "/" vs -2_x} each cached;
    commit:first each "-" vs/:entry;
    ([] name:`kdbx`peachq_checkout,`$"peachq_",/:(8#/:commit),'"_",/:last each "-" vs/:entry; path:`$(home,"/.kx/bin/q";"./q"),cached;
        kind:`kdbx`peachq,(count cached)#`peachq; version:(2#`),`$commit)}

/ Whether an interpreter's binary is there to run.
/ @param path the binary, a symbol
/ @return 1b when the file exists
/ @eg .qpipe.source.q_benchmark.present `$"/no/such/q"
.qpipe.source.q_benchmark.present:{[path] not ()~key hsym path}

/ The text of a child script: the settings, the library, the cases, then `main`.
/ @param cfg the child's settings: size, reps, warmup, dir and cases
/ @return a string
/ @eg count .qpipe.source.q_benchmark.script `size`reps`warmup`dir`cases!(10;1;0;"/tmp/x";enlist `sort_float)
.qpipe.source.q_benchmark.script:{[cfg]
    lib:{string[x],":",string value x} each .qpipe.source.q_benchmark.child.lib;
    cases:{[nm] r:.qpipe.source.q_benchmark.child.reg nm; ".qpipe.source.q_benchmark.child.case[`",string[nm],";`",string[r`grp],";",string[r`rows],";",string[r`setup],";",string[r`run],";",string[r`teardown],"]"} each exec name from .qpipe.source.q_benchmark.child.reg;
    head:(".qpipe.source.q_benchmark.reserved_ports:",(" " sv string .qpipe.source.q_benchmark.reserved_ports),"j";
        ".qpipe.source.q_benchmark.child.reg:([name:`symbol$()] grp:`symbol$(); rows:(); setup:(); run:(); teardown:())"; ".qpipe.source.q_benchmark.child.tree_error:\"\"";
        ".qpipe.source.q_benchmark.child.cfg:`size`reps`warmup`dir`cases!(",(";" sv string cfg`size`reps`warmup),";\"",(cfg`dir),"\";(),",(raze "`",/:string cfg`cases),")");
    "\n" sv head,lib,cases,enlist ".qpipe.source.q_benchmark.child.main[]"}

/ Run one child: write its script, start the interpreter on it from this process's directory, and read what it printed.
/ @param path the interpreter
/ @param cfg the child's settings
/ @return the lines the child printed that are its own
/ @throws error when a path holds a quote
/ @eg .qpipe.source.q_benchmark.run_child[`$"/usr/local/bin/q";cfg]
.qpipe.source.q_benchmark.run_child:{[path;cfg]
    if[any "'" in string[path],cfg`dir; '"run_child: a quote in a path"];
    script:(cfg`dir),"/child_",string[first cfg`cases],".q";
    hsym[`$script] 0: enlist .qpipe.source.q_benchmark.script cfg;
    / In a subshell: q reads a command that starts with cd as its own \cd.
    cmd:"(cd '",(first system "pwd"),"' && '",string[path],"' '",script,"' -q -s 2 </dev/null 2>&1; true)";
    out:@[system;cmd;{[e] ()}];
    out where (out like "QBENCH|*") or out like "QBENCHENV|*"}

/ The fields of the case lines among a child's output.
/ @param lines what the child printed
/ @return a list of field lists: tag, case, group, size, status, reps, median, p10, p90, min, rows a second, memory, hash, error
/ @eg .qpipe.source.q_benchmark.fields enlist "QBENCH|a|core|1|ok|1|2|2|2|2|3|4|h|"
.qpipe.source.q_benchmark.fields:{[lines] {"|" vs x} each lines where lines like "QBENCH|*"}

/ The interpreter's own version line, from the child.
/ @param lines what the child printed
/ @return "K-version build-date", or "" when the child said nothing
/ @eg .qpipe.source.q_benchmark.reported enlist "QBENCHENV|5.0|2026.01.01|m64"
.qpipe.source.q_benchmark.reported:{[lines]
    env:lines where lines like "QBENCHENV|*";
    $[count env; " " sv ("|" vs first env) 1 2; ""]}

/ Time cases on one interpreter. A case the child never reported - it died - is run again alone, and if that fails too it is `crashed`.
/ @param path the interpreter
/ @param cfg the settings: size, reps, warmup, dir
/ @param cases the case names
/ @return a dict of fields (as `fields`) and the interpreter's reported version
/ @eg .qpipe.source.q_benchmark.measure[`$"/usr/local/bin/q";cfg;`sort_float`aj]
.qpipe.source.q_benchmark.measure:{[path;cfg;cases]
    first1:.qpipe.source.q_benchmark.run_child[path;cfg,enlist[`cases]!enlist cases];
    got:.qpipe.source.q_benchmark.fields first1;
    missing:cases except `$got[;1];
    again:{[path;cfg;nm] .qpipe.source.q_benchmark.run_child[path;cfg,enlist[`cases]!enlist enlist nm]}[path;cfg] each missing;
    got,:raze .qpipe.source.q_benchmark.fields each again;
    lost:cases except `$got[;1];
    got,:{[cfg;nm] ("QBENCH";string nm;string .qpipe.source.q_benchmark.child.reg[nm]`grp;string cfg`size;"crashed";"0";"0";"0";"0";"0";"0";"0";"";"the child ended without reporting this case")}[cfg] each lost;
    `fields`version!(got;.qpipe.source.q_benchmark.reported first1)}

/ One interpreter's rows for one size and group: a child runs the group's cases.
/ @param spec the matrix: reps and warmup are read
/ @param dir the run's scratch directory
/ @param range_from the window's start, the rows' time
/ @param run_id the run's identity
/ @param ip a row of interpreters
/ @param pair the size and the group
/ @return a list of rows, each a list of the declared columns' values
/ @eg .qpipe.source.q_benchmark.pair_rows[spec;"/tmp/qbench_x";2026.12.01D;0Ng;first spec`interpreters;(1000;`core)]
.qpipe.source.q_benchmark.pair_rows:{[spec;dir;range_from;run_id;ip;pair]
    cfg:`size`reps`warmup`dir!(pair 0;spec`reps;spec`warmup;dir);
    reg:.qpipe.source.q_benchmark.child.reg;
    m:.qpipe.source.q_benchmark.measure[ip`path;cfg;exec name from reg where grp=pair 1];
    ver:$[null ip`version; `$m`version; ip`version];
    {[range_from;run_id;ip;ver;f] (range_from;run_id;ip`name;ip`kind;ver;`$f 1;`$f 2;"J"$f 3;"J"$f 5;"J"$f 6;"J"$f 7;"J"$f 8;"J"$f 9;"F"$f 10;"J"$f 11;f 12;`$f 4;f 13)}[range_from;run_id;ip;ver] each m`fields}

/ A run's rows: one per case and size on each interpreter present, and a `skipped` row for each that is not.
/ @param spec a dict of interpreters (table), sizes, groups, reps and warmup, and optionally max_size
/ @param range_from the window's start, the rows' time
/ @param run_id the run's identity
/ @return a table of the declared columns
/ @throws error when sizes, reps or groups are empty, unknown or out of bounds
/ @eg count .qpipe.source.q_benchmark.run_matrix[spec;2026.12.01D;0Ng]
.qpipe.source.q_benchmark.run_matrix:{[spec;range_from;run_id]
    if[not count spec`sizes; '"run_matrix: no sizes"];
    cap:$[`max_size in key spec; spec`max_size; .qpipe.source.q_benchmark.max_size];
    if[any (spec`sizes)>cap; '"run_matrix: a size above the cap of ",string[cap]," rows - raise bench_max_size to allow it"];
    if[any (spec`sizes)<100; '"run_matrix: a size below 100 rows"];
    if[1>spec`reps; '"run_matrix: reps is at least 1"];
    if[count bad:(spec`groups) except .qpipe.source.q_benchmark.groups; '"run_matrix: unknown group ",", " sv string bad];
    dir:first system "mktemp -d \"${TMPDIR:-/tmp}/qbench_XXXXXX\"";
    pairs:(spec`sizes) cross spec`groups;
    ips:spec`interpreters;
    here:.qpipe.source.q_benchmark.present each ips`path;
    rows:raze {[spec;dir;range_from;run_id;pairs;ip;here]
        $[here;
            raze .qpipe.source.q_benchmark.pair_rows[spec;dir;range_from;run_id;ip] each pairs;
            enlist (range_from;run_id;ip`name;ip`kind;ip`version;`all;`all;0j;0j;0j;0j;0j;0j;0f;0j;"";`skipped;"binary not found: ",string ip`path)]}[spec;dir;range_from;run_id;pairs]'[ips;here];
    .qpipe.source.q_benchmark.remove_scratch dir;
    $[count rows; flip .qpipe.source.q_benchmark.columns!flip rows; 0#.qpipe.source.q_benchmark.fixture[]]}

/ Delete a run's scratch directory, and only one this file made.
/ @param dir the directory run_matrix made
/ @return ::
/ @throws error for a path that is not a qbench_ scratch directory
/ @eg .qpipe.source.q_benchmark.remove_scratch "/tmp/qbench_x"
.qpipe.source.q_benchmark.remove_scratch:{[dir]
    if[not (dir like "*/qbench_*") and not any "'" in dir; '"remove_scratch: not a scratch directory: ",dir];
    system "rm -rf '",dir,"'"; }

/ The matrix a window runs, from the settings.
/ @param size the credential: the default size
/ @return a dict of interpreters, sizes, groups, reps, warmup
/ @eg .qpipe.source.q_benchmark.settings 1000
.qpipe.source.q_benchmark.settings:{[size]
    sizes:distinct $[count s:.qetl.cfg.raw `bench_sizes; "J"$"," vs s; enlist size];
    groups:$[count g:.qetl.cfg.raw `bench_groups; `$"," vs g; .qpipe.source.q_benchmark.groups];
    `interpreters`sizes`groups`reps`warmup`max_size!(.qpipe.source.q_benchmark.interpreters .qetl.cfg.raw `bench_interpreters;sizes;groups;.qetl.cfg.get_long[`bench_reps;5j];.qetl.cfg.get_long[`bench_warmup;1j];.qetl.cfg.get_long[`bench_max_size;.qpipe.source.q_benchmark.max_size])}

/ The window's rows: run the matrix, stamped with the window's start and the run's identity.
/ @param seed the credential, an integer: the default size
/ @param range_from the window's start
/ @param range_to the window's end, exclusive (unused: a run is a point in time)
/ @return a table of the declared columns
/ @eg .qpipe.source.q_benchmark.query[1000;2026.12.01D;2026.12.02D]
.qpipe.source.q_benchmark.query:{[seed;range_from;range_to] / noqa: QF016 a run is a point in time: the window's end is not read
    .qpipe.source.q_benchmark.run_matrix[.qpipe.source.q_benchmark.settings seed;range_from;.qetl.run.current[]]}

/ A tiny recorded run: what a worker with no credential reads, and what the tests assert against.
/ @return a table of the declared columns
/ @eg count .qpipe.source.q_benchmark.fixture[]
.qpipe.source.q_benchmark.fixture:{[]
    id:"G"$"00000000-0000-0000-0000-000000000001";
    ([] time:3#2026.01.02D00:00:00.000000000; run_id:3#id; interpreter:`kdbx`peachq`peachq; kind:`kdbx`peachq`peachq;
        version:`$("5.0";"abc123";"abc123"); case_name:`sort_float`sort_float`compress_zstd; case_group:`core`core`storage;
        size:3#1000j; reps:3#5j; median_ns:10000 20000 0j; p10_ns:9000 19000 0j; p90_ns:11000 21000 0j; min_ns:8000 18000 0j;
        rows_per_sec:1e8 5e7 0f; mem_bytes:8192 8192 0j; result_hash:("aa";"aa";""); status:`ok`ok`unsupported; error:("";"";"nyi"))}

\d .

.qetl.source.define[.qpipe.source.q_benchmark.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport!
    (.qpipe.source.q_benchmark.source_name;`q_benchmark;
     .qpipe.source.q_benchmark.time_column;.qpipe.source.q_benchmark.row_key;
     .qpipe.source.q_benchmark.columns;.qpipe.source.q_benchmark.types;
     .qpipe.source.q_benchmark.query;.qpipe.source.q_benchmark.fixture;
     .qpipe.source.q_benchmark.tz;`mock)];
