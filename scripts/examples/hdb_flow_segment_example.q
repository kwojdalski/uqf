// hdb_flow_segment_example.q - run the hdb_flow_segment_backfill bounded worker once, on its
// own fixture, into a throwaway HDB, and show what it published.
//
//   q scripts/examples/hdb_flow_segment_example.q          (from the repository root)
//   q scripts/examples/hdb_flow_segment_example.q -keep    keep what it wrote, under build/
//
// No TorQ and no running stack: everything it writes is under one directory
// in build/, removed at the end unless -keep. The worked-examples test runs it, and
// it exits 1 unless the run completes and publishes at least one row - so a
// quality check or a derive the scaffold left throwing fails it until written.
// Written by `uqs job new hdb_flow_segment --kind backfill`; grown with the job.
//
// The fixture is invented flow in three behaviours - informed drift, spike and revert, noise - the day before
// the window, and in it. The run fits a model on the day before and assigns the window; the example checks
// that each behaviour came out under its own label.

\l src/init.q
\l src/etl/init.q

\d .qhdb_flow_segmentex

dir:(first system"pwd"),"/build/hdb_flow_segment_example_",string .z.i
dst:hsym `$dir,"/destination_hdb"
fixture:.qpipe.source.hdb_flow_segment.fixture[]

/ The fixture's window, half-open.
range_from:first (fixture`window)`range_from
range_to:first (fixture`window)`range_to

/ Run the worker over [range_from;range_to), as the backfill process does.
run:{[]
    ns:(.qetl.job.bounded.def `hdb_flow_segment_backfill)`ns;
    (` sv ns,`init)[`source_version`range_from`range_to!(`v1;range_from;range_to)];
    (` sv ns,`run)[]}

/ What the run left in the destination HDB, read back from disk.
published:{[] .qetl.source.local_read[dst;`flow_segment;range_from;range_to]}

/ A path as one shell word: dir is the absolute workspace path, which may hold
/ spaces or quotes, and an unquoted `rm -rf` would split it into other paths.
quoted:{[path] "'",ssr[path;"'";"'\"'\"'"],"'"}

/ Exit 1 with a message when a check fails, so the worked-examples test fails too.
check:{[ok;what] $[ok; -1 "  ok    ",what; [-1 "  FAIL  ",what; exit 1]]}

\d .

-1 "\n== 1. hdb_flow_segment's fixture: ",string[count (.qhdb_flow_segmentex.fixture)`crypto_markout]," markout row(s) in the window";
-1 "  run over [",string[.qhdb_flow_segmentex.range_from],";",string[.qhdb_flow_segmentex.range_to],")";
system "rm -rf ",.qhdb_flow_segmentex.quoted .qhdb_flow_segmentex.dir;
system "mkdir -p ",.qhdb_flow_segmentex.quoted .qhdb_flow_segmentex.dir,"/status";
setenv[`UQF_STATUS_DIR;.qhdb_flow_segmentex.dir,"/status"];
/ No credential: the worker reads the fixture, the demo path it warns about,
/ which a run must ask for before it may write it (#1082).
setenv[`UQF_SOURCE_CRED_HDB_FLOW_SEGMENT;""];
setenv[`UQF_FIXTURE_WRITES;enlist "1"];

-1 "\n== 2. run hdb_flow_segment_backfill into ",1_string .qhdb_flow_segmentex.dst;
/ Where rows go is the runner's choice: here, an HDB partitioned on `time`.
.qetl.io.default:.qetl.io.hdb[.qhdb_flow_segmentex.dst;`time];
r:.qhdb_flow_segmentex.run[];
-1 "  ",string[r`state],", ",string[r`rows_published]," row(s) published";
.qhdb_flow_segmentex.check[`completed~r`state;"the run completed"];

-1 "\n== 3. read flow_segment back from disk";
out:.qhdb_flow_segmentex.published[];
show out;
.qhdb_flow_segmentex.check[0<count out;"at least one row was written"];
truth:{`$3#string x};
by_behaviour:0!select labels:distinct label by behaviour:truth each fill_id from out;
show by_behaviour;
named:exec behaviour!first each labels from by_behaviour;
.qhdb_flow_segmentex.check[(all 1=count each by_behaviour`labels) and (named `ins`spk`noi)~`informed`fast_reverting`noise;"each behaviour came out under its own label"];
.qhdb_flow_segmentex.check[(count out)=r`rows_published;"every published row is on disk"];

$[`keep in key .Q.opt .z.x;
    -1 "\nkept: ",.qhdb_flow_segmentex.dir;
    [system "rm -rf ",.qhdb_flow_segmentex.quoted .qhdb_flow_segmentex.dir;
     -1 "\nremoved ",.qhdb_flow_segmentex.dir," - pass -keep to look at it"]];
exit 0
