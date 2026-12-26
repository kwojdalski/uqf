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

/ rows another process added to the date while it was rebuilt went with the old directory: the rebuild is refused instead
.qt.qetl.io.stream.test_a_date_written_to_since_the_stream_opened_is_kept:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    id:.qetl.io.stream_open[r;`market_data;d];
    .qetl.io.stream_append[id;.qt.qetl.io.stream.chunk[`AAA;2]];
    .qetl.io.stream_commit id;
    id2:.qetl.io.stream_open[r;`market_data;d];
    .qetl.io.stream_append[id2;.qt.qetl.io.stream.chunk[`BBB;5]];
    / the other process, which takes no claim
    part:hsym `$(.qetl.io.part_path[r;d;`market_data]),"/";
    .qetl.io.with_domains[r;enlist part;{[part] part upsert 1#select from get part};enlist part];
    .qunit.assertThrows[.qetl.io.stream_commit;id2;"*another process writes to it without a claim";"the commit is refused"];
    .qunit.assertEquals[(.qt.qetl.io.stream.read[])`sym;5#`AAA;"the date holds its rows and the added one"];
    .qunit.assertEquals[count .qetl.io.streams;0;"and the stream is given up"]};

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
    .qunit.assertTrue[`b in .qetl.io.stream_held[id2;`venue];"b is among the venues the date holds"];
    .qunit.assertEquals[asc .qetl.io.stream_held[id2;`sym];`s#`AAA`BBB;"a column's distinct values, plain"];
    .qunit.assertEquals[.qetl.io.stream_spared_syms[id2;`venue;enlist `b];`AAA`BBB;"syms with a row of venue b"];
    .qunit.assertEquals[count .qetl.io.stream_spared[id2;`venue;enlist `b;`AAA];2;"two rows of AAA's source b"];
    .qunit.assertEquals[distinct (.qetl.io.stream_spared[id2;`venue;enlist `b;`AAA])`venue;enlist `b;"only the spared partition"];
    .qetl.io.stream_abort id2};

/ f . x under a shorter claim wait, restored after.
.qt.qetl.io.stream.briefly:{[f;x]
    was:.qetl.io.hdb_lock_wait;
    .qetl.io.hdb_lock_wait:0D00:00:00.3;
    r:.[f;x;{[was;e] .qetl.io.hdb_lock_wait:was; 'e}[was]];
    .qetl.io.hdb_lock_wait:was;
    r}

/ #1: the claim comes before any staging is touched. Another live holder of the table is mid-swap (its new copy staged, the
/ live date retired to old): a stream refused its claim must leave both as they were.
.qt.qetl.io.stream.test_an_open_refused_its_claim_touches_no_staging:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    .qetl.io.claim_record[.qetl.io.hdb_claims r;enlist `$"market_data/*";`write;"c";.qt.qetl.io.stream.other[]];
    nw:.qetl.io.staged[r;`new;d;`market_data]; od:.qetl.io.staged[r;`old;d;`market_data];
    system"mkdir -p ",nw," ",od;
    (hsym `$nw,"/x") set til 5;
    (hsym `$od,"/x") set til 3;
    .qunit.assertThrows[.qt.qetl.io.stream.briefly[{[r;d] .qetl.io.stream_open[r;`market_data;d]};];(r;d);"*could not claim*";"the table is held"];
    .qunit.assertEquals[get hsym `$nw,"/x";til 5;"the holder's new copy is still staged"];
    .qunit.assertEquals[get hsym `$od,"/x";til 3;"and the retired date is still in old"]};

/ #12: a stream sweeps only its own date's staging, and a second stream of the table shares the first's claim, which goes with the last
.qt.qetl.io.stream.test_a_second_stream_of_the_table_leaves_the_first_ones_staging:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    a:.qetl.io.stream_open[r;`market_data;d];
    .qetl.io.stream_append[a;.qt.qetl.io.stream.chunk[`AAA;2]];
    b:.qetl.io.stream_open[r;`market_data;d+1];
    .qunit.assertTrue[not ()~key hsym `$.qetl.io.staged[r;`new;d;`market_data];"the first date's staging is still there"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;1;"one claim for the table, not one inside another"];
    .qunit.assertEquals[.qetl.io.stream_commit a;4;"the first still commits"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;1;"the claim stays while the second is open"];
    .qetl.io.stream_abort b;
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and goes with the last"]};

/ #2: the publish of an open stream (write_keyed) commits under the stream's own claim. An exclusive taker waiting for the claim
/ holds the root lock; a second claim inside the first would wait for that lock, which waits for the first.
.qt.qetl.io.stream.test_the_publish_of_an_open_stream_takes_no_second_claim:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    m:.qetl.io.hdb[r;`time];
    id:(m[`stream;`open])[`market_data;d];
    (m[`stream;`append])[id;.qt.qetl.io.stream.chunk[`AAA;2]];
    g:.qetl.io.hdb_lock r;
    .qetl.job.bounded.state.take_lock_file[g;0D;.qt.qetl.io.stream.other[]];
    n:@[.qt.qetl.io.stream.briefly[{[m;d] (m`write_keyed)[`market_data;1#.qt.qetl.io.stream.book[`AAA;`a;1];`on_conflict`row_key`range_from`range_to!(`replace;`sym`time;d+0D;d+1D)]};];(m;d);{[e] e}];
    .qetl.job.bounded.state.rm_lock g;
    .qunit.assertEquals[n;4;"committed while the root lock was another's: ",-3!n];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and the stream's claim is given up once"]};

/ flush takes the root exclusively: refused while a stream holds a claim (taking the root inside it can deadlock); finish aborts the stream first
.qt.qetl.io.stream.test_flush_and_finish_do_not_take_the_root_inside_a_stream_s_claim:{[t]
    r:.qt.qetl.io.stream.root; d:.qt.qetl.io.stream.day;
    m:.qetl.io.hdb[r;`time];
    id:(m[`stream;`open])[`market_data;d];
    .qunit.assertThrows[m`flush;0Wp;"*flush would take the root inside the claim an open stream holds*";"flush"];
    (m`finish) 0;
    .qunit.assertEquals[count .qetl.io.streams;0;"finish aborted the stream"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims r;0;"and gave its claim up before it took the root"]};
