// test_normalized_rebuild_real.q - the real reads of a rebuild (src/etl/core/normalizer_rebuild.q, #3566): the HDB read over a local HDB's files, the
// partition list of an HDB process over a real handle, and the workers' naming of the normalizer they rebuild.
// test_normalized_rebuild.q stubs the first two to count them and to run the rest in memory; here nothing is stubbed.

.qt.qetl.normalizer_rebuild_real.dir:"build/test-normalized-rebuild-real"
.qt.qetl.normalizer_rebuild_real.root:hsym `$"build/test-normalized-rebuild-real/hdb"
.qt.qetl.normalizer_rebuild_real.day:2026.10.09

.qt.qetl.normalizer_rebuild_real.beforeNamespace_scratch:{[]
    setenv[`UQF_STATUS_DIR;"build/test-normalized-rebuild-real/status"];
    system"rm -rf ",.qt.qetl.normalizer_rebuild_real.dir;
    system"mkdir -p ",.qt.qetl.normalizer_rebuild_real.dir,"/hdb ",.qt.qetl.normalizer_rebuild_real.dir,"/status";
    .qetl.io.holding:`symbol$();
    }

/ market_data rows of one sym on the day, n of them.
.qt.qetl.normalizer_rebuild_real.book:{[sym;n]
    t:.qt.qetl.normalizer_rebuild_real.day+0D10:00:00;
    ([] time:t+`timespan$1000000000*til n; sym:n#sym; venue:n#`a; market:n#`fx; source_time:t+`timespan$1000000000*til n;
        bid_prices:n#enlist 1.1 1.0f; bid_sizes:n#enlist 1e6 2e6; ask_prices:n#enlist 1.2 1.3f; ask_sizes:n#enlist 1e6 2e6;
        clock:n#`venue; bid:n#1.1; ask:n#1.2; rid:n#0N; two_sided_rid:n#0N)}

/ the real read, over a local HDB's files: a window, a sym, the columns named - nothing else
.qt.qetl.normalizer_rebuild_real.test_read_serves_a_window_from_a_local_hdbs_files:{[t]
    r:.qt.qetl.normalizer_rebuild_real.root; d:.qt.qetl.normalizer_rebuild_real.day;
    id:.qetl.io.stream_open[r;`market_data;d];
    {[id;s;n] .qetl.io.stream_append[id;.qt.qetl.normalizer_rebuild_real.book[s;n]]}[id]'[`AAA`BBB;3 2];
    .qetl.io.stream_commit id;
    from_ts:`timestamp$d; to_ts:`timestamp$d+1;
    all_rows:.qetl.job.stream.normalizer.read[r;`table`columns`time!(`market_data;`time`sym;`time);from_ts;to_ts];
    .qunit.assertEquals[(cols all_rows;count all_rows);(`time`sym;5);"the columns named, every row of the window"];
    one:.qetl.job.stream.normalizer.read[r;`table`columns`time`syms!(`market_data;`time`sym;`time;enlist `BBB);from_ts;to_ts];
    .qunit.assertEquals[(count one;distinct one`sym);(2;enlist `BBB);"one sym's rows"];
    none:.qetl.job.stream.normalizer.read[r;`table`columns`time!(`market_data;`time`sym;`time);from_ts+1D;to_ts+1D];
    .qunit.assertEquals[count none;0;"a window of no partition is empty"]};

/ a source with no sym (book_levels) is read whole for the window, every sym at once, through the same read
.qt.qetl.normalizer_rebuild_real.test_read_whole_serves_every_sym_of_the_window:{[t]
    r:.qt.qetl.normalizer_rebuild_real.root; d:.qt.qetl.normalizer_rebuild_real.day;
    id:.qetl.io.stream_open[r;`market_data;d];
    {[id;s;n] .qetl.io.stream_append[id;.qt.qetl.normalizer_rebuild_real.book[s;n]]}[id]'[`AAA`BBB;3 2];
    .qetl.io.stream_commit id;
    w:.qetl.job.stream.normalizer.read_whole[r;`timestamp$d;`timestamp$d+1;(`market_data;`time`sym)];
    .qunit.assertEquals[(cols w;count w;asc distinct w`sym);(`time`sym;5;`AAA`BBB);"every row and sym of the window, the columns named"]};

/ the HDB's own date list, from a real process over a real handle
.qt.qetl.normalizer_rebuild_real.test_partition_dates_asks_a_real_hdb_process_for_its_date_list:{[t]
    f:.qt.qetl.normalizer_rebuild_real.dir,"/hdb_process.q";
    / the child ends itself after a minute: a run killed mid-test never reaches stop_pid
    (hsym `$f) 0: ("date:2026.10.09 2026.10.10";"stop_at:.z.p+0D00:01";".z.ts:{if[.z.p>stop_at;exit 0]}";"\\t 1000");
    port:.qt.support.free_port[];
    pid:.qt.support.spawn_q[f;port;"";.qt.qetl.normalizer_rebuild_real.dir,"/hdb_process.out"];
    ok:.qt.support.wait_listening[port;100];
    .qunit.assertTrue[ok;"the child q is listening"];
    got:@[{h:hopen `$":localhost:",string x; r:.qetl.job.stream.normalizer.partition_dates h; hclose h; r};port;{x}];
    .qt.support.stop_pid pid;
    .qunit.assertEquals[got;2026.10.09 2026.10.10;"the process's own date list"];
    .qunit.assertTrue[2026.10.09 in got;"so holds is true for a date it lists"]};

/ a rebuild worker names the normalizer it rebuilds, which is its dataset
.qt.qetl.normalizer_rebuild_real.test_each_rebuild_worker_names_the_normalizer_it_rebuilds:{[t]
    .qunit.assertTrue[.qpipe.job.hdb_executions_rebuild_backfill.normalizer[];"executions is a normalizer a rebuild can honour"];
    .qunit.assertTrue[.qpipe.job.hdb_market_data_rebuild_backfill.normalizer[];"so is market_data"];
    .qunit.assertEquals[(.qetl.job.bounded.def `hdb_executions_rebuild_backfill)`dataset;`executions;"the dataset the first names"];
    .qunit.assertEquals[(.qetl.job.bounded.def `hdb_market_data_rebuild_backfill)`dataset;`market_data;"and the second"]};

/ A rebuild worker in a process that loads only it, as `uqs job backfill` runs one: the lines it says, by name (lone_rebuild_worker.q).
.qt.qetl.normalizer_rebuild_real.lone:{[worker]
    d:first system"mktemp -d";
    out:system "env UQF_STATUS_DIR=",d,"/status UQF_SOURCE_CRED_HDB=",d,"/hdb ",.qt.support.q_interpreter[]," tests/q/lone_rebuild_worker.q ",string[worker]," ",d,"/hdb -q </dev/null 2>&1";
    system "rm -rf ",d;
    w:" " vs/: (4_) each out where out like "out *";
    ((`$first each w)!{" " sv 1_x} each w),enlist[`log]!enlist "\n" sv out}

/ What another producer wrote survives though this process knows no such producer; what the sources no longer hold of their own venue goes.
.qt.qetl.normalizer_rebuild_real.test_a_lone_executions_rebuild_keeps_the_venues_it_cannot_make:{[t]
    r:.qt.qetl.normalizer_rebuild_real.lone `hdb_executions_rebuild_backfill;
    .qunit.assertEquals[r`first.state;"completed";"the rebuild runs"];
    .qunit.assertEquals[r`first.venues;"XNAS XNAS XNAS fx fx";"the three XNAS fills stay, the stale fx one goes"]};

/ The date is refused by name while a book_levels feed is undeclared, and the same command makes it once the feed is declared.
.qt.qetl.normalizer_rebuild_real.test_a_lone_market_data_rebuild_refuses_an_undeclared_feed_and_keeps_the_equity_books:{[t]
    r:.qt.qetl.normalizer_rebuild_real.lone `hdb_market_data_rebuild_backfill;
    .qunit.assertEquals[r`first.state;"partial";"the date is not covered"];
    .qunit.assertTrue[0<count r[`log] ss "book_levels holds books of LP_NEW, with no ladder kind declared";"refused, naming the feed"];
    .qunit.assertEquals[r`first.venues;"UQFDEPTH UQFDEPTH UQFDEPTH UQFDEPTH XNAS XNAS XNAS";"and the date is as it was"];
    .qunit.assertEquals[r`declared.state;"completed";"declared, the same command runs: the date was not covered"];
    .qunit.assertEquals[r`declared.venues;"LPA LP_NEW UQFDEPTH UQFDEPTH UQFDEPTH XNAS XNAS XNAS";"LP_NEW's book is made, the stale UQFDEPTH one goes, the equity books stay"]};
