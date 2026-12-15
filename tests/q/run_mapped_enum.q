/ run_mapped_enum.q - the fixtures and the child process of test_mapped_enum.q (#3556): a real on-disk HDB whose symbol columns are
/ enumerated against more than one domain, the mapped searches run against it, and a heap measurement over a large partition.
/ .
/ Loaded (not run) by the test, for the builder and the cases. Run as a child, from the repository root:
/   q tests/q/run_mapped_enum.q build <dir> <rows per (sym; source)> <dates> [domain of sym]
/   q tests/q/run_mapped_enum.q native <dir> <out file>    every case where the HDB is loaded - what an HDB process answers over IPC
/   q tests/q/run_mapped_enum.q heap <dir>                  the heap two searches add, local and native, printed as RESULT|...
/ The HDB's sym file starts with padding symbols and its `venue` domain is in another order, so a column read against the wrong
/ domain is the wrong symbol and not merely a longer list.

.qt.fixture.mapped_enum.syms:`EURUSD`GBPUSD`USDJPY

/ The domains: sym's file is padded, `venue` holds the sources in another order, `instr` the instruments in another again.
.qt.fixture.mapped_enum.pad:`pad1`pad2`pad3
.qt.fixture.mapped_enum.venue:`Z9`VEN2`VEN1
.qt.fixture.mapped_enum.instr:`ZZZ`USDJPY`GBPUSD`EURUSD`NOTUSED

/ Write an HDB: market_data on <dates> consecutive dates from 2026.01.05, each with <rows> rows for every (sym; source), sorted by
/ sym, source, source_time with p# on sym. sym is enumerated against `sym`, or against `instr` when asked; source against `venue`.
/ This process's own `sym`, `venue` and `instr` are put back.
.qt.fixture.mapped_enum.build:{[d;rows;dates;sd]
    root:hsym `$d;
    system "mkdir -p ",d;
    keep:{[n] $[n in key `.; (1b;get n); (0b;::)]} each `sym`venue`instr;
    (` sv root,`sym) set .qt.fixture.mapped_enum.pad;
    sym::.qt.fixture.mapped_enum.pad;
    venue::.qt.fixture.mapped_enum.venue;
    instr::.qt.fixture.mapped_enum.instr;
    (` sv root,`venue) set venue;
    (` sv root,`instr) set instr;
    one:{[root;rows;sd;dt]
        g:.qt.fixture.mapped_enum.syms cross `VEN1`VEN2;
        t:raze {[dt;rows;g] ([] sym:rows#g 0; source:rows#g 1; source_time:(`timestamp$dt)+0D10+`timespan$1000000000*til rows)}[dt;rows] each g;
        n:count t;
        t:update bid:n?1.2, ask:n?1.3, clock:`LOCAL, market:`MKT from t;
        t:`sym`source`source_time xasc t;
        t:update rid:til n from t;
        e:.Q.en[root;select sym, source_time, bid, ask, clock, market, rid from t];
        e:update source:`venue$t`source from e;
        if[not sd=`sym; e:update sym:sd$t`sym from e];
        tp:` sv root,(`$string dt),`market_data`;
        tp set e;
        @[tp;`sym;`p#];
        n};
    n:one[root;rows;sd] each 2026.01.05+til dates;
    {[n;k] $[k 0; n set k 1; ![`.;();0b;enlist n]]}'[`sym`venue`instr;keep];
    sum n}

/ The searches, each a function of nothing that returns what the HDB's mapped readers give, run where the books are mapped.
.qt.fixture.mapped_enum.cases:{
    `runs_all`runs_firsts`runs_absent`runs_null`runs_only_null`keys_for`asof`asof_absent_null`asof_match`tob_at`tob_at_absent`tob_at_null`tob_at_venues`last_tops`newest`win_market`win_events`win_events_absent`win_events_null!(
        {.qetl.mapped.runs[`sym`source`source_time;.qetl.mapped.part[`sym`source`source_time!`sym`source`source_time;2026.01.05];`]};
        {.qetl.mapped.runs[`sym`source`source_time;.qetl.mapped.part[`sym`source`source_time!`sym`source`source_time;2026.01.05];`GBPUSD`EURUSD]};
        {.qetl.mapped.runs[`sym`source`source_time;.qetl.mapped.part[`sym`source`source_time!`sym`source`source_time;2026.01.05];`NOSUCH`pad1x]};
        {.qetl.mapped.runs[`sym`source`source_time;.qetl.mapped.part[`sym`source`source_time!`sym`source`source_time;2026.01.05];(`;`EURUSD)]};
        {.qetl.mapped.runs[`sym`source`source_time;.qetl.mapped.part[`sym`source`source_time!`sym`source`source_time;2026.01.05];enlist `]};
        {.qetl.mapped.keys_for[`sym`source`source_time;.qetl.mapped.part[`sym`source`source_time!`sym`source`source_time;2026.01.05];`USDJPY`NOSUCH]};
        {a:`sym`source`source_time`bid`ask`clock`rid; p:.qetl.mapped.part[a!a;2026.01.05]; .qetl.mapped.asof[`sym`source`source_time;p;([] sym:`EURUSD`GBPUSD; source:`VEN1`VEN2; source_time:2#2026.01.05D10:00:10)]};
        {a:`sym`source`source_time`bid`ask`clock`rid; p:.qetl.mapped.part[a!a;2026.01.05]; .qetl.mapped.asof[`sym`source`source_time;p;([] sym:`NOSUCH``EURUSD; source:`VEN1`VEN1`NOVEN; source_time:3#2026.01.05D10:00:10)]};
        {a:`sym`source`source_time`bid`ask`clock`rid; p:.qetl.mapped.part[a!a;2026.01.05]; .qetl.mapped.asof_where[`sym`source`source_time;p;([] sym:`EURUSD`GBPUSD; source:`VEN1`VEN2; source_time:2#2026.01.05D10:00:10);`symbol$();(enlist `source)!enlist `VEN2]};
        {.qetl.mapped.tob_at `order`probes`read_from`skew`venues!(`sym`source`source_time;([] sym:`EURUSD`GBPUSD`NOSUCH; time:3#2026.01.05D10:00:10);2026.01.05D00;1;`all)};
        {.qetl.mapped.tob_at `order`probes`read_from`skew`venues!(`sym`source`source_time;([] sym:enlist `NOSUCH; time:enlist 2026.01.05D10:00:10);2026.01.05D00;1;`all)};
        {.qetl.mapped.tob_at `order`probes`read_from`skew`venues!(`sym`source`source_time;([] sym:`EURUSD`; time:2#2026.01.05D10:00:10);2026.01.05D00;1;`all)};
        {.qetl.mapped.tob_at `order`probes`read_from`skew`venues!(`sym`source`source_time;([] sym:`EURUSD`GBPUSD; time:2#2026.01.05D10:00:10);2026.01.05D00;1;`VEN2`NOSUCH)};
        {.qetl.mapped.last_tops `order`read_from`before!(`sym`source`source_time;2026.01.05D00;2026.01.06D23)};
        {.qetl.mapped.newest `order`market!(`sym`source`source_time;`)};
        {.qetl.mapped.win.market `order`syms`times`venues`window`stale`skew`method`tau`cap!(`sym`source`source_time;`EURUSD`NOSUCH`GBPUSD;3#2026.01.05D10:00:15;`all;0D00:00:05;0D00:01;1;`twap_mid;0D00:00:05;1000)};
        {.qetl.mapped.win.market_events `order`syms`venues`from`to`skew!(`sym`source`source_time;`EURUSD`NOSUCH;`VEN2`NOSUCH;2026.01.05D10:00:02;2026.01.05D10:00:05;1)};
        {.qetl.mapped.win.market_events `order`syms`venues`from`to`skew!(`sym`source`source_time;enlist `NOSUCH;`all;2026.01.05D10:00:02;2026.01.05D10:00:05;1)};
        {.qetl.mapped.win.market_events `order`syms`venues`from`to`skew!(`sym`source`source_time;(`EURUSD;`);`all;2026.01.05D10:00:02;2026.01.05D10:00:05;1)})}

/ A call's answer: (1b; the result; its meta, for a table), or (0b; the error text; ()). Errors are data here: a case that throws
/ must differ from one that returns, and say what it threw.
.qt.fixture.mapped_enum.res:{[f] r:@[{(1b;x[])};f;{(0b;x)}]; $[first r; (1b;last r;$[98h=type last r; meta last r; ()]); (0b;last r;())]}

/ Every case, run locally through the HDB's directory: name -> answer.
.qt.fixture.mapped_enum.local:{[root;cases]
    {[root;f] .qetl.source.hdb_call[root;`market_data;{[f;x] .qt.fixture.mapped_enum.res f}[f];enlist 0]}[root] each cases}

/ Every case run where the HDB is loaded: name -> answer.
.qt.fixture.mapped_enum.native:{[cases] .qt.fixture.mapped_enum.res each cases}

/ What a search adds to the heap, retained (.Q.w[] `used, after a collection) and the widest value `plain` was asked to decode -
/ the one door a column could be decoded whole through. `how` is `native (where the HDB is loaded), `local (through the HDB's
/ directory) or `control: a whole column decoded, which a measurement that cannot see must be shown to see.
.qt.fixture.mapped_enum.measure:{[how;root;k]
    pr:([] sym:k#.qt.fixture.mapped_enum.syms; time:2026.01.05D10:00:00+1000000000*til k);
    arg:`order`probes`read_from`skew`venues!(`sym`source`source_time;pr;2026.01.05D00;1;`all);
    f:{[arg;u] (.qetl.mapped.tob_at arg; count .qetl.mapped.runs[`sym`source`source_time;.qetl.mapped.part[`sym`source`source_time!`sym`source`source_time;2026.01.05];`])}[arg];
    if[how=`control; f:{[u] (value (.qetl.mapped.part[(enlist `sym)!enlist `sym;2026.01.05])`sym; 0)}];
    plain:.qetl.mapped.plain;
    `.qetl.mapped.plain set {[plain;x] `.qt.fixture.mapped_enum.widest set (.qt.fixture.mapped_enum.widest|count x); plain x}[plain;];
    `.qt.fixture.mapped_enum.widest set 0;
    .Q.gc[];
    w0:.Q.w[];
    r:$[how=`local; .qetl.source.hdb_call[root;`market_data;{[f;x] f x}[f];enlist 0]; f 0];
    w1:.Q.w[];
    `.qetl.mapped.plain set plain;
    `how`probes`books`runs`used`widest!(how;k;count first r;$[how=`control;0;last r];(w1`used)-w0`used;.qt.fixture.mapped_enum.widest)}

.qt.fixture.mapped_enum.main:{[]
    a:.z.x;
    m:`$a 0;
    if[m=`build; .qt.fixture.mapped_enum.build[a 1;"J"$a 2;"J"$a 3;$[4<count a;`$a 4;`sym]]; :()];
    / the HDB load changes this process's directory: every path is made absolute first
    ab:{[p] $[p like "/*"; p; (first system "pwd"),"/",p]};
    dir:ab a 1;
    out:$[2<count a; ab a 2; ""];
    system "l src/init.q";
    system "l src/etl/init.q";
    system "l ",dir;
    root:hsym `$dir;
    if[m=`native; (hsym `$out) set .qt.fixture.mapped_enum.native .qt.fixture.mapped_enum.cases[]; :()];
    if[m=`heap;
        / a small search first: the first call loads code and caches
        .qt.fixture.mapped_enum.measure[`native;root;4];
        {-1 "RESULT|",.Q.s1 x} each ({[root;x] .qt.fixture.mapped_enum.measure[x 0;root;x 1]}[root] each (`native`local) cross 50 400),enlist .qt.fixture.mapped_enum.measure[`control;root;0]];
    }

if[0<count .z.x; if[(`$first .z.x) in `build`native`heap; .qt.fixture.mapped_enum.main[]; exit 0]]
