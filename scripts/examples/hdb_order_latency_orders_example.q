// hdb_order_latency_orders_example.q - run the hdb_order_latency_orders_backfill bounded worker once, on its
// own fixture, into a throwaway HDB, and show what it published.
//
//   q scripts/examples/hdb_order_latency_orders_example.q          (from the repository root)
//   q scripts/examples/hdb_order_latency_orders_example.q -keep    keep what it wrote, under build/
//
// No TorQ and no running stack: everything it writes is under one directory
// in build/, removed at the end unless -keep. The worked-examples test runs it, and
// it exits 1 unless the run completes and publishes at least one row - so a
// quality check or a derive the scaffold left throwing fails it until written.

\l src/init.q
\l src/etl/init.q

\d .qhdb_order_latency_ordersex

dir:(first system"pwd"),"/build/hdb_order_latency_orders_example_",string .z.i
dst:hsym `$dir,"/destination_hdb"
fixture:.qpipe.source.hdb_ended_orders.fixture[]

/ The fixture's hour, half-open (the worker is cut to whole hours).
range_from:2026.10.09D10:00:00
range_to:2026.10.09D11:00:00

/ Run the worker over [range_from;range_to), as the backfill process does.
run:{[]
    ns:(.qetl.job.bounded.def `hdb_order_latency_orders_backfill)`ns;
    (` sv ns,`init)[`source_version`range_from`range_to!(`v1;range_from;range_to)];
    (` sv ns,`run)[]}

/ What the run left in the destination HDB, read back from disk.
published:{[] .qetl.source.local_read[dst;`order_latency;range_from;range_to]}

/ A path as one shell word: dir is the absolute workspace path, which may hold
/ spaces or quotes, and an unquoted `rm -rf` would split it into other paths.
quoted:{[path] "'",ssr[path;"'";"'\"'\"'"],"'"}

/ Exit 1 with a message when a check fails, so the worked-examples test fails too.
check:{[ok;what] $[ok; -1 "  ok    ",what; [-1 "  FAIL  ",what; exit 1]]}

\d .

-1 "\n== 1. hdb_ended_orders's fixture: ",string[count .qhdb_order_latency_ordersex.fixture]," row(s)";
-1 "  run over [",string[.qhdb_order_latency_ordersex.range_from],";",string[.qhdb_order_latency_ordersex.range_to],")";
system "rm -rf ",.qhdb_order_latency_ordersex.quoted .qhdb_order_latency_ordersex.dir;
system "mkdir -p ",.qhdb_order_latency_ordersex.quoted .qhdb_order_latency_ordersex.dir,"/status";
setenv[`UQF_STATUS_DIR;.qhdb_order_latency_ordersex.dir,"/status"];
/ No credential: the worker reads the fixture, the demo path it warns about,
/ which a run must ask for before it may write it (#1082).
setenv[`UQF_SOURCE_CRED_HDB_ENDED_ORDERS;""];
setenv[`UQF_FIXTURE_WRITES;enlist "1"];

-1 "\n== 2. run hdb_order_latency_orders_backfill into ",1_string .qhdb_order_latency_ordersex.dst;
/ Where rows go is the runner's choice: here, an HDB partitioned on `time`.
.qetl.io.default:.qetl.io.hdb[.qhdb_order_latency_ordersex.dst;`time];
r:.qhdb_order_latency_ordersex.run[];
-1 "  ",string[r`state],", ",string[r`rows_published]," row(s) published";
.qhdb_order_latency_ordersex.check[`completed~r`state;"the run completed"];

-1 "\n== 3. read order_latency back from disk";
out:.qhdb_order_latency_ordersex.published[];
show out;
.qhdb_order_latency_ordersex.check[0<count out;"at least one row was written"];
.qhdb_order_latency_ordersex.check[(count out)=r`rows_published;"every published row is on disk"];

$[`keep in key .Q.opt .z.x;
    -1 "\nkept: ",.qhdb_order_latency_ordersex.dir;
    [system "rm -rf ",.qhdb_order_latency_ordersex.quoted .qhdb_order_latency_ordersex.dir;
     -1 "\nremoved ",.qhdb_order_latency_ordersex.dir," - pass -keep to look at it"]];
exit 0
