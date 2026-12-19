// test_io_hdb_stream.q - one date written a sym at a time into staging and swapped in once (src/etl/core/io_hdb_stream.q, #3566).
// A scratch HDB of its own; another holder's claim is planted with another live pid, as test_io_hdb_claims.q does.

.qt.qetl.io.stream.beforeNamespace_scratch:{[]
    system"rm -rf build/test-stream";
    system"mkdir -p build/test-stream/hdb"}

.qt.qetl.io.stream.root:hsym `$"build/test-stream/hdb"
.qt.qetl.io.stream.day:2026.10.09
.qt.qetl.io.stream.other:{[] "J"$first system"ps -o ppid= -p ",string .z.i}

.qt.qetl.io.stream.setUp_clean:{[]
    system"rm -rf build/test-stream/hdb build/test-stream/hdb.staging build/test-stream/hdb.write.claims build/test-stream/hdb.write.lock build/test-stream/hdb.write.sym";
    system"mkdir -p build/test-stream/hdb";
    .qetl.io.holding:`symbol$();
    }

/ market_data rows of one sym: n books of a source, deliberately out of source_time order.
.qt.qetl.io.stream.book:{[sym;src;n]
    t:.qt.qetl.io.stream.day+0D10:00:00;
    ([] time:t+`timespan$1000000000*til n; sym:n#sym; venue:n#src; market:n#`fx; source_time:t+`timespan$1000000000*reverse til n;
        bid_prices:n#enlist 1.1 1.0f; bid_sizes:n#enlist 1e6 2e6; ask_prices:n#enlist 1.2 1.3f; ask_sizes:n#enlist 1e6 2e6;
        clock:n#`venue; bid:n#1.1; ask:n#1.2; rid:n#0N; two_sided_rid:n#0N)}

/ A chunk as the rebuild hands it over: sorted by the rest of the declared sort (source, then source_time).
.qt.qetl.io.stream.chunk:{[sym;n] `venue`source_time xasc .qt.qetl.io.stream.book[sym;`a;n],.qt.qetl.io.stream.book[sym;`b;n]}

/ The date as the HDB holds it, plain.
.qt.qetl.io.stream.read:{[]
    part:hsym `$(.qetl.io.part_path[.qt.qetl.io.stream.root;.qt.qetl.io.stream.day;`market_data]),"/";
    .qetl.io.with_domains[.qt.qetl.io.stream.root;enlist part;{[part] .qetl.io.desym select from get part};enlist part]}

/ the date is committed whole: sorted by the declared rule, p# on sym, row numbers in position, and no chunk bigger than a sym's rows
.qt.qetl.io.stream.test_a_streamed_date_is_in_declared_order_with_p_on_sym_and_one_chunk_at_a_time:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    id:.qetl.io.stream_open[r;`market_data;d];
    syms:`AAA`BBB`CCC;
    {[id;s] .qetl.io.stream_append[id;.qt.qetl.io.stream.chunk[s;3]]} [id] each syms;
    big:(first .qetl.io.streams id)`largest;
    n:.qetl.io.stream_commit id;
    .qunit.assertEquals[n;18;"six books of three syms"];
    .qunit.assertEquals[big;6;"no append held more than one sym's rows"];
    x:.qt.qetl.io.stream.read[];
    .qunit.assertEquals[x`sym;raze 6#'syms;"syms in ascending runs"];
    .qunit.assertEquals[(select venue, source_time from x where sym=`AAA);`venue`source_time xasc select venue, source_time from x where sym=`AAA;"a sym's rows in the rest of the declared order"];
    .qunit.assertEquals[x`rid;til 18;"row numbers are the positions"];
    sy:get hsym `$(.qetl.io.part_path[r;d;`market_data]),"/sym";
    .qunit.assertEquals[attr sy;`p;"p# on sym"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"the claim is given up"];
    .qunit.assertEquals[count .qetl.io.streams;0;"and the stream forgotten"]};

/ a failure part way leaves the committed date exactly as it was
.qt.qetl.io.stream.test_a_failed_stream_leaves_the_live_date_intact:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    id:.qetl.io.stream_open[r;`market_data;d];
    .qetl.io.stream_append[id;.qt.qetl.io.stream.chunk[`AAA;2]];
    .qetl.io.stream_commit id;
    before:.qt.qetl.io.stream.read[];
    id2:.qetl.io.stream_open[r;`market_data;d];
    .qetl.io.stream_append[id2;.qt.qetl.io.stream.chunk[`BBB;5]];
    .qunit.assertThrows[.qetl.io.stream_append[id2;];.qt.qetl.io.stream.chunk[`AAA;1];"*ascending order*";"a sym out of order is refused"];
    .qetl.io.stream_abort id2;
    .qunit.assertEquals[.qt.qetl.io.stream.read[];before;"the live date is as it was"];
    .qunit.assertEquals[()~key hsym `$.qetl.io.staged[r;`new;d;`market_data];1b;"the staging is gone"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and so is the claim"]};

/ a null sym sorts first, so a chunk of it opens a stream and p# holds
.qt.qetl.io.stream.test_a_null_sym_chunk_comes_first:{[t]
    id:.qetl.io.stream_open[.qt.qetl.io.stream.root;`market_data;.qt.qetl.io.stream.day];
    .qetl.io.stream_append[id;.qt.qetl.io.stream.chunk[`;2]];
    .qetl.io.stream_append[id;.qt.qetl.io.stream.chunk[`AAA;2]];
    .qunit.assertThrows[.qetl.io.stream_append[id;];.qt.qetl.io.stream.chunk[`;1];"*ascending order*";"the null sym again is out of order"];
    .qunit.assertEquals[.qetl.io.stream_commit id;8;"both chunks are kept"];
    .qunit.assertEquals[(.qt.qetl.io.stream.read[])`sym;(4#`),4#`AAA;"null first"]};

/ the table's claim is kept from open to commit: another holder is refused meanwhile, and admitted after
.qt.qetl.io.stream.test_the_claim_blocks_a_concurrent_writer_until_commit:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    id:.qetl.io.stream_open[r;`market_data;d];
    .qetl.io.stream_append[id;.qt.qetl.io.stream.chunk[`AAA;2]];
    .qunit.assertThrows[{[a] .qetl.io.claim_take[a 0;enlist `$"market_data/*";0D;a 1]};(r;.qt.qetl.io.stream.other[]);"*could not claim*";"another holder of the table waits for the stream and is refused"];
    .qetl.io.claim_give .qetl.io.claim_take[r;enlist `$"quote/*";0D;.qt.qetl.io.stream.other[]];
    .qetl.io.stream_commit id;
    .qetl.io.claim_give .qetl.io.claim_take[r;enlist `$"market_data/*";0D;.qt.qetl.io.stream.other[]];
    .qunit.assertTrue[1b;"after the commit the table is free"]};

/ the rows of a date held by a spared partition are found per sym, to be carried into the stream
.qt.qetl.io.stream.test_spared_rows_are_found_by_partition_and_sym:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    id:.qetl.io.stream_open[r;`market_data;d];
    .qetl.io.stream_append[id;.qt.qetl.io.stream.chunk[`AAA;2]];
    .qetl.io.stream_append[id;.qt.qetl.io.stream.chunk[`BBB;1]];
    .qetl.io.stream_commit id;
    id2:.qetl.io.stream_open[r;`market_data;d];
    .qunit.assertEquals[.qetl.io.stream_spared_syms[id2;`venue;enlist `b];`AAA`BBB;"syms with a row of venue b"];
    .qunit.assertEquals[count .qetl.io.stream_spared[id2;`venue;enlist `b;`AAA];2;"two rows of AAA's source b"];
    .qunit.assertEquals[distinct (.qetl.io.stream_spared[id2;`venue;enlist `b;`AAA])`venue;enlist `b;"only the spared partition"];
    .qetl.io.stream_abort id2};
