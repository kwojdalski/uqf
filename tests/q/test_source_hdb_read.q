/ test_source_hdb_read.q - a source over the stack's HDB, read over IPC or from its files, the transport
/ picked by its credential (.qetl.source.hdb_read, .qetl.source.transport_of, shared_credential; #3488).
/ .
/ hdb_market_data is the source converted: one read, served by an HDB process or by the mapped reader.
/ The HDB here is written by the test, under build/, from the source's own fixture books plus one book
/ stamped just after midnight - the row date_skew exists to reach. The IPC side is the same select run
/ against an in-memory market_data through a handle that evaluates what it is sent ({value x}).

.qt.qetl.source.hdb_read.dir:{[] "build/test-hdb-read"}

/ The fixture's books, stamped by the plant a second after the source, plus a book from 23:59:59.5
/ that the plant stamped after midnight: in the next date's partition.
.qt.qetl.source.hdb_read.books:{[]
    f:.qpipe.source.hdb_market_data.fixture[];
    late:select from f where i=0;
    late:update source_time:2026.10.09D23:59:59.5 from late;
    t:f,late;
    update time:source_time+0D00:00:01 from t}

.qt.qetl.source.hdb_read.build:{[]
    d:.qt.qetl.source.hdb_read.dir[];
    system"rm -rf ",d; system"mkdir -p ",d;
    root:hsym `$d;
    b:.qt.qetl.source.hdb_read.books[];
    / enumerated against the test HDB's own sym file, this process's sym put back after (#1694)
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `symbol$();
    {[root;b;dt]
        p:`sym`venue`source_time xasc select from b where dt=`date$time;
        p:`time xcols p;
        .Q.dd[root;dt,`market_data`] set .Q.en[root;p];
        @[.Q.dd[root;dt,`market_data];`sym;`p#]}[root;b] each asc distinct `date$b`time;
    `sym set keep;
    root}

/ The same books in memory, with the date a partitioned select gives them.
.qt.qetl.source.hdb_read.in_memory:{[] update date:`date$time from .qt.qetl.source.hdb_read.books[]}

.qt.qetl.source.hdb_read.ipc:{[] {[x] `market_data set .qt.qetl.source.hdb_read.in_memory[]; value x}}

.qt.qetl.source.hdb_read.vars:`UQF_SOURCE_CRED_HDB`UQF_SOURCE_CRED_HDB_MARKET_DATA`UQF_SOURCE_CRED_HDBREAD_SRC`UQF_SOURCE_CRED_HDBREAD_SHARED

.qt.qetl.source.hdb_read.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qetl.source.hdb_read.beforeNamespace_define:{[]
    .qetl.source.define[`hdbread_src;
        `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transports`shared_credential!
        (`hdbread_src;`trades;`time;enlist `time;`time`px;"pf";{[h;a;b] ([] time:`timestamp$(); px:`float$())};
         {[] ([] time:`timestamp$(); px:`float$())};`UTC;`ipc`local;`hdbread_shared)];
    }

.qt.qetl.source.hdb_read.setUp_fresh:{[]
    {setenv[x;""]} each .qt.qetl.source.hdb_read.vars;
    .qetl.source.clear_settings[];
    .qt.qetl.source.hdb_read.root:.qt.qetl.source.hdb_read.build[];
    }

.qt.qetl.source.hdb_read.tearDown_clear:{[]
    {setenv[x;""]} each .qt.qetl.source.hdb_read.vars;
    .qetl.source.clear_settings[];
    if[`market_data in tables `.; delete market_data from `.];
    }

.qt.qetl.source.hdb_read.settings:{[rows]
    f:hsym `$(first system"mktemp -d"),"/sources.csv";
    f 0: enlist["source,transport,setting,secret_env"],rows;
    .qetl.source.load_settings[f;`symbol$()]}

/ --- the declaration -----------------------------------------------------------------------------------

.qt.qetl.source.hdb_read.test_a_source_runs_over_its_declared_transport_alone_by_default:{[t]
    .qunit.assertEquals[(.qetl.source.def `demo_deals)`transports`shared_credential;(enlist `ipc;`);"one transport, nothing shared"];
    .qunit.assertEquals[(.qetl.source.def `hdb_market_data)`transports`shared_credential;(`ipc`local;`hdb);"the converted source runs over both, from the stack's HDB"]};

.qt.qetl.source.hdb_read.test_a_declaration_whose_transports_do_not_hold_up_is_refused:{[t]
    d:.qetl.source.def `hdbread_src;
    def:{[d;extra] .qt.support.drop_rows[`.qetl.source.sources;`hdbread_bad]; .qetl.source.define[`hdbread_bad;@[d,extra;`source;:;`hdbread_bad]]}[`source _ d];
    .qunit.assertThrows[def;enlist[`transports]!enlist "ipc";"define: hdbread_bad's transports must be a symbol list*";"not symbols"];
    .qunit.assertThrows[def;enlist[`transports]!enlist `ipc`pigeon;"define: hdbread_bad's transports names pigeon, not one of*";"an unknown one"];
    .qunit.assertThrows[def;`transport`transports!(`odbc;`ipc`local);"define: hdbread_bad's transport odbc is not among its transports (ipc, local)";"the declared one outside them"];
    .qunit.assertThrows[def;enlist[`shared_credential]!enlist "hdb";"define: hdbread_bad's shared_credential must be a symbol*";"a string"]};

/ --- which transport ------------------------------------------------------------------------------------

.qt.qetl.source.hdb_read.test_without_a_credential_a_source_runs_over_its_declared_transport:{[t]
    .qunit.assertEquals[.qetl.source.transport_of `hdbread_src;`ipc;"the declared transport"];
    .qunit.assertEquals[.qetl.source.credential_origin `hdbread_src;`none;"no credential"]};

.qt.qetl.source.hdb_read.test_a_credential_variable_picks_by_its_form:{[t]
    setenv[`UQF_SOURCE_CRED_HDBREAD_SRC;.qt.qetl.source.hdb_read.dir[]];
    .qunit.assertEquals[.qetl.source.transport_of `hdbread_src;`local;"a path is the HDB's directory"];
    setenv[`UQF_SOURCE_CRED_HDBREAD_SRC;"localhost:5013"];
    .qunit.assertEquals[.qetl.source.transport_of `hdbread_src;`ipc;"host:port is a process"];
    .qunit.assertEquals[.qetl.source.transport_of `demo_deals;`ipc;"a source with one transport keeps it whatever"]};

.qt.qetl.source.hdb_read.test_a_row_picks_by_its_transport_column_and_one_it_cannot_run_over_is_refused:{[t]
    .qt.qetl.source.hdb_read.settings enlist "hdbread_src,local,",.qt.qetl.source.hdb_read.dir[],",";
    .qunit.assertEquals[(.qetl.source.credential_origin `hdbread_src;.qetl.source.transport_of `hdbread_src);(`settings;`local);"the row's transport"];
    .qt.qetl.source.hdb_read.settings enlist "hdbread_src,odbc,DRIVER=x,";
    .qunit.assertThrows[.qetl.source.transport_of;`hdbread_src;"source hdbread_src in * says transport odbc, but the source runs over ipc, local";"named"];
    .qunit.assertThrows[.qetl.source.require_credentials;`hdbread_src;"*says transport odbc, but the source runs over ipc, local";"and so is its credential"]};

.qt.qetl.source.hdb_read.test_a_source_without_its_own_credential_takes_the_shared_one:{[t]
    setenv[`UQF_SOURCE_CRED_HDBREAD_SHARED;.qt.qetl.source.hdb_read.dir[]];
    .qunit.assertEquals[(.qetl.source.credential_origin `hdbread_src;.qetl.source.credential_key `hdbread_src);(`shared_env;`hdbread_shared);"the shared variable"];
    .qunit.assertEquals[(.qetl.source.transport_of `hdbread_src;.qetl.source.require_credentials `hdbread_src);(`local;.qt.qetl.source.hdb_read.dir[]);"read from it"];
    setenv[`UQF_SOURCE_CRED_HDBREAD_SHARED;""];
    .qt.qetl.source.hdb_read.settings enlist "hdbread_shared,ipc,localhost:5013,";
    .qunit.assertEquals[(.qetl.source.credential_origin `hdbread_src;.qetl.source.transport_of `hdbread_src;.qetl.source.require_credentials `hdbread_src);
        (`shared_settings;`ipc;"localhost:5013");"a row for the shared name, as any row is read"];
    .qunit.assertTrue[.qetl.source.has_credentials `hdbread_src;"which is a credential"]};

.qt.qetl.source.hdb_read.test_a_sources_own_credential_wins_over_the_shared_one:{[t]
    .qt.qetl.source.hdb_read.settings ("hdbread_shared,ipc,localhost:5013,";"hdbread_src,local,",.qt.qetl.source.hdb_read.dir[],",");
    .qunit.assertEquals[(.qetl.source.credential_origin `hdbread_src;.qetl.source.transport_of `hdbread_src);(`settings;`local);"its own row"];
    setenv[`UQF_SOURCE_CRED_HDBREAD_SRC;"localhost:6000"];
    .qunit.assertEquals[(.qetl.source.credential_origin `hdbread_src;.qetl.source.transport_of `hdbread_src);(`env;`ipc);"its own variable before anything"]};

.qt.qetl.source.hdb_read.test_without_any_credential_the_refusal_names_the_shared_one:{[t]
    .qunit.assertThrows[.qetl.source.require_credentials;`hdbread_src;
        "require_credentials: hdbread_src has no credential - set UQF_SOURCE_CRED_HDBREAD_SRC, or UQF_SOURCE_CRED_HDBREAD_SHARED (its shared credential, hdbread_shared)*";
        "both ways named"]};

/ --- the read --------------------------------------------------------------------------------------------

.qt.qetl.source.hdb_read.window:{[h] .qpipe.source.hdb_market_data.query[h;2026.10.09D00:00;2026.10.10D00:00]}

.qt.qetl.source.hdb_read.test_the_same_query_reads_the_same_books_over_ipc_and_from_the_files:{[t]
    loc:.qt.qetl.source.hdb_read.window .qt.qetl.source.hdb_read.root;
    rem:.qt.qetl.source.hdb_read.window .qt.qetl.source.hdb_read.ipc[];
    .qunit.assertEquals[loc;rem;"row for row, in source_time order"];
    .qunit.assertEquals[cols loc;.qpipe.source.hdb_market_data.columns;"the declared columns, no partition date"];
    .qunit.assertEquals[count loc;7;"the fixture's six books and the one the plant stamped after midnight"];
    .qunit.assertEquals[last loc`source_time;2026.10.09D23:59:59.5;"reached in the next date's partition"]};

.qt.qetl.source.hdb_read.test_a_window_reads_only_its_own_books:{[t]
    r:.qpipe.source.hdb_market_data.query[.qt.qetl.source.hdb_read.root;2026.10.09D11:00;2026.10.09D12:00];
    .qunit.assertEquals[r`source_time;enlist 2026.10.09D11:00:30;"the one book in the 11:00 hour"];
    .qunit.assertEquals[r~.qpipe.source.hdb_market_data.query[.qt.qetl.source.hdb_read.ipc[];2026.10.09D11:00;2026.10.09D12:00];1b;"as over ipc"]};

/ #3499 B17: limit is in read_spec's vocabulary, so it holds whichever transport serves the read.
.qt.qetl.source.hdb_read.test_a_limit_holds_over_ipc_as_it_does_from_the_files:{[t]
    spec:`table`columns`time`limit!(`market_data;`source_time`sym;`source_time;2);
    loc:.qetl.source.hdb_read[.qt.qetl.source.hdb_read.root;spec;2026.10.09D00:00;2026.10.10D00:00];
    rem:.qetl.source.hdb_read[.qt.qetl.source.hdb_read.ipc[];spec;2026.10.09D00:00;2026.10.10D00:00];
    .qunit.assertEquals[(count loc;count rem);2 2;"two rows either way"]};

.qt.qetl.source.hdb_read.test_from_the_files_a_partition_its_writer_has_not_finished_is_refused:{[t]
    / a writer's append takes p# off sym until it finishes
    f:.Q.dd[.qt.qetl.source.hdb_read.root;2026.10.09,`market_data`sym];
    f set `#get f;
    .qunit.assertThrows[.qt.qetl.source.hdb_read.window;.qt.qetl.source.hdb_read.root;
        "local: market_data on 2026.10.09 is written but not finished*";"refused, naming the partition"]};

.qt.qetl.source.hdb_read.test_a_read_that_names_no_columns_is_refused:{[t]
    .qunit.assertThrows[.qetl.source.hdb_read[.qt.qetl.source.hdb_read.root;;2026.10.09D00:00;2026.10.10D00:00];`table`time!(`market_data;`source_time);
        "hdb_read: name the columns*";"what is read must not depend on the transport"]};

/ --- a backfill from the files ----------------------------------------------------------------------------

.qt.qetl.source.hdb_read.test_a_backfill_given_the_hdbs_directory_reads_it_with_no_process:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    w:`hdb_book_liquidity_1m_backfill;
    .qetl.job.bounded.state.release_lock w;
    .qetl.job.bounded.state.clear_checkpoint w;
    `book_liquidity_1m set 0#.qetl.plant.shape `book_liquidity_1m;
    setenv[`UQF_SOURCE_CRED_HDB;.qt.qetl.source.hdb_read.dir[]];
    .qpipe.job.hdb_book_liquidity_1m_backfill.init[`source_version`range_from`range_to!(`v1;2026.10.09D10:00;2026.10.09D12:00)];
    live:.qetl.job.bounded.read_state[w;`live];
    h:.qetl.job.bounded.read_state[w;`handle];
    r:.qpipe.job.hdb_book_liquidity_1m_backfill.run[];
    .qpipe.job.hdb_book_liquidity_1m_backfill.cleanup[];
    .qunit.assertEquals[(live;h);(1b;hsym `$.qt.qetl.source.hdb_read.dir[]);"live, its handle the HDB's directory: no process opened"];
    .qunit.assertEquals[r`state;`completed;"completed"];
    want:.qpipe.job.hdb_book_liquidity_1m_backfill.minutes .qpipe.source.hdb_market_data.fixture[];
    .qunit.assertEquals[`sym`venue`req_size`bar_start xasc value `book_liquidity_1m;`sym`venue`req_size`bar_start xasc want;
        "the minutes the live calculation gives the same books"]};

/ --- the mapped readers from the files: hdb_reference_price ---------------------------------------------------

/ Two venues' books on 2026.09.19, as test_hdb_reference_price_backfill.q prices them.
.qt.qetl.source.hdb_read.at:{[sec] 2026.09.19D10:00:00+"n"$1000000000*sec}
.qt.qetl.source.hdb_read.refmarket:{[]
    n:6;
    ([] sym:n#`BTC; venue:`x`y`x`y`x`y; source_time:.qt.qetl.source.hdb_read.at 1 2 4 6 7 9; market:n#`crypto;
        bid:100 101 102 99 100 98f; ask:102 103 104 101 102 100f; clock:n#`venue)}

/ The stand-in market_data written as the HDB's partitions: sorted by its order, p# on sym, enumerated against the HDB's own sym.
.qt.qetl.source.hdb_read.refhdb:{[md]
    d:"build/test-hdb-read-ref";
    system"rm -rf ",d; system"mkdir -p ",d;
    root:hsym `$d;
    keep:@[get;`sym;{[e] `symbol$()}];
    `sym set `symbol$();
    {[root;md;dt]
        .Q.dd[root;dt,`market_data`] set .Q.en[root;delete date from select from md where date=dt];
        @[.Q.dd[root;dt,`market_data];`sym;`p#]}[root;md] each distinct md`date;
    `sym set keep;
    root}

.qt.qetl.source.hdb_read.refdefine:{[]
    .qetl.refprice.define[`hr_ref;`sym`rules!(`BTC;([] rule_id:`grid`events; days:2#`all; from:(00:00;10:00:04); to:(10:00:04;24:00); venues:2#`all;
        method:`twap_mid`best_top; window:(0D00:00:02;0D); every:(0D00:00:02;0D); stale:2#0D00:00:10))]}

.qt.qetl.source.hdb_read.refforget:{[]
    names:key .qetl.refprice.defs;
    `.qetl.refprice.defs set (`symbol$())!();
    `.qetl.reference.policies set (key[.qetl.reference.policies] except `$"refprice.",/:string names)#.qetl.reference.policies;
    gone:key[.qetl.reference.variants] where string[key .qetl.reference.variants] like "refprice.*";
    `.qetl.reference.variants set (key[.qetl.reference.variants] except gone)#.qetl.reference.variants;}

.qt.qetl.source.hdb_read.test_reference_prices_from_the_files_are_the_ones_the_hdb_process_computes:{[t]
    .qt.qetl.source.hdb_read.refforget[];
    .qt.qetl.source.hdb_read.refdefine[];
    md:.qt.support.stand_in_market_data .qt.qetl.source.hdb_read.refmarket[];
    root:.qt.qetl.source.hdb_read.refhdb md;
    f:.qt.qetl.source.hdb_read.at 0; to:.qt.qetl.source.hdb_read.at 12;
    keep:@[get;`sym;{[e] `symbol$()}];
    loc:.qpipe.source.hdb_reference_price.query[root;f;to];
    .qunit.assertEquals[@[get;`sym;{[e] `symbol$()}];keep;"this process's sym is put back after the call"];
    .qunit.assertEquals[.qetl.mapped.store;();"and the mapped readers read the global table again"];
    `market_data set md;
    rem:.qpipe.source.hdb_reference_price.query[{value x};f;to];
    reach:.qpipe.source.hdb_reference_price.complete_through {value x};
    delete market_data from `.;
    .qt.qetl.source.hdb_read.refforget[];
    .qunit.assertTrue[0<count loc;"prices computed from the files"];
    .qunit.assertEquals[loc;rem;"the prices the HDB process computes from the same books"];
    .qunit.assertEquals[.qpipe.source.hdb_reference_price.complete_through root;reach;"and the books reach as far"]};

/ The last book on a clock is found by date, newest first: a later day whose books are on another clock is passed over.
.qt.qetl.source.hdb_read.test_the_last_book_on_a_clock_is_the_same_from_the_files_and_the_hdb_process:{[t]
    rows:.qt.qetl.source.hdb_read.refmarket[];
    later:update source_time+1D, clock:`receipt from rows;
    md:.qt.support.stand_in_market_data rows,later;
    root:.qt.qetl.source.hdb_read.refhdb md;
    ask:{[h] .qetl.refprice.hdb[h][`last_on_clock] .' (`BTC`venue;`BTC`receipt;`NONE`venue)};
    loc:ask root;
    `market_data set md;
    rem:ask {value x};
    delete market_data from `.;
    .qunit.assertEquals[loc;(exec max source_time from rows where sym=`BTC;exec max source_time from later where sym=`BTC;0Np);"from the files: each clock's last book, null for an instrument with none"];
    .qunit.assertEquals[rem;loc;"and the HDB process gives the same"]};

.qt.qetl.source.hdb_read.test_a_call_from_the_files_holds_a_read_claim_on_its_tables:{[t]
    root:.qt.qetl.source.hdb_read.root;
    held:.qetl.source.hdb_call[root;`market_data;{[r] (key .qetl.mapped.store;.qetl.io.claim_mode each .qetl.io.claim_entries .qetl.io.hdb_claims r)};enlist root];
    .qunit.assertEquals[held;(`dates`part`columns;enlist `read);"reading the files, one read claim while inside"];
    .qunit.assertEquals[count .qetl.io.claim_entries .qetl.io.hdb_claims root;0;"none after"];
    .qunit.assertThrows[.qetl.source.hdb_call[root;`market_data;{[x] '"boom"};];enlist 0;"boom";"an error comes out"];
    .qunit.assertEquals[(.qetl.mapped.store;count .qetl.io.claim_entries .qetl.io.hdb_claims root);(();0);"with the readers and the claim put back"]};

/ --- the acceptance of #3488: no read claim held while writing, and a backfill the same over either transport ---------

/ A backfill of hdb_book_liquidity_1m over two hours of 2026.10.09, its source's shared credential set to `cred`: what it
/ wrote, sorted by its key.
.qt.qetl.source.hdb_read.backfill:{[cred]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    w:`hdb_book_liquidity_1m_backfill;
    .qetl.job.bounded.state.release_lock w;
    .qetl.job.bounded.state.clear_checkpoint w;
    `book_liquidity_1m set 0#.qetl.plant.shape `book_liquidity_1m;
    setenv[`UQF_SOURCE_CRED_HDB;cred];
    .qpipe.job.hdb_book_liquidity_1m_backfill.init[`source_version`range_from`range_to!(`v1;2026.10.09D10:00;2026.10.09D12:00)];
    r:.qpipe.job.hdb_book_liquidity_1m_backfill.run[];
    .qpipe.job.hdb_book_liquidity_1m_backfill.cleanup[];
    setenv[`UQF_SOURCE_CRED_HDB;""];
    (r`state;`sym`venue`req_size`bar_start xasc value `book_liquidity_1m)}

.qt.qetl.source.hdb_read.test_a_backfill_from_the_files_holds_no_read_claim_while_it_writes:{[t]
    root:.qt.qetl.source.hdb_read.root;
    other:"J"$first system"ps -o ppid= -p ",string .z.i;
    real:.qetl.io.write_keyed;
    .qt.qetl.source.hdb_read.at_write:();
    / at every write: the claims on the HDB read, and whether end of day - another holder - takes the HDB at once
    .qetl.io.write_keyed:{[real;root;other;m;t;b;o]
        held:.qetl.io.claim_entries .qetl.io.hdb_claims root;
        eod:.[{[r;p] .qetl.io.exclusive_take[r;0D;p]; .qetl.io.exclusive_give[r;p]; 1b};(root;other);{[e] 0b}];
        .qt.qetl.source.hdb_read.at_write,:enlist (count held;eod);
        real[m;t;b;o]}[real;root;other];
    r:@[.qt.qetl.source.hdb_read.backfill;.qt.qetl.source.hdb_read.dir[];{[e] (`threw;e)}];
    .qetl.io.write_keyed:real;
    .qunit.assertEquals[first r;`completed;"the backfill read the files and completed"];
    .qunit.assertTrue[0<count .qt.qetl.source.hdb_read.at_write;"it wrote"];
    .qunit.assertEquals[distinct .qt.qetl.source.hdb_read.at_write;enlist (0;1b);
        "no read claim held at any write, and end of day took the HDB at once each time"]};

/ An HDB process over the test's HDB, on a port of its own: its pid and port. It loads the tree, as the stack's HDB loads the
/ mapped readers the sources' complete_through hooks name.
.qt.qetl.source.hdb_read.serve:{[]
    port:20000+.z.i mod 20000;
    / the tree first, then the HDB: q given a directory and a script loads only the first
    (hsym `$.qt.qetl.source.hdb_read.dir[],"-load.q") 0: enlist "system \"l src/init.q\"; system \"l src/etl/init.q\"; system \"l ",.qt.qetl.source.hdb_read.dir[],"\"";
    pid:"J"$first system "(",(first .z.X)," ",.qt.qetl.source.hdb_read.dir[],"-load.q -p ",string[port]," -q </dev/null >/dev/null 2>&1 & echo $!)";
    / up when it answers: a few seconds at most
    n:0; h:0Ni;
    while[(null h) and n<100; h:@[hopen;(`$"::",string port;1000);{[e] 0Ni}]; if[null h; system"sleep 0.1"]; n+:1];
    if[null h; system"kill ",string pid; '"the test HDB process did not answer on ",string port];
    hclose h;
    (pid;port)}

.qt.qetl.source.hdb_read.test_a_backfill_writes_the_same_rows_over_ipc_as_from_the_files:{[t]
    s:.qt.qetl.source.hdb_read.serve[];
    remote:@[.qt.qetl.source.hdb_read.backfill;"localhost:",string s 1;{[e] (`threw;e)}];
    system"kill ",string first s;
    local:.qt.qetl.source.hdb_read.backfill .qt.qetl.source.hdb_read.dir[];
    .qunit.assertEquals[(first remote;first local);`completed`completed;"both runs completed"];
    .qunit.assertTrue[0<count last local;"and wrote minutes"];
    .qunit.assertEquals[last local;last remote;"the same rows, row for row, whichever transport read the HDB"]};

/ A stack rolling at 17:00 UTC files 18:00 under the next date: the read takes its dates from the stack's calendar, not UTC midnight
/ (the local reader and the select sent over IPC alike).
.qt.qetl.source.hdb_read.test_a_read_maps_its_window_through_the_stack_calendar:{[t]
    saved:(.qetl.io.calendar;.qetl.io.native_day_fn);
    `.qetl.io.calendar set "off=25200000000000,adj=0";
    `.qetl.io.native_day_fn set {[times] `date$times+0D07:00};
    root:hsym `$"build/test-hdb-read-roll"; system"rm -rf build/test-hdb-read-roll";
    (` sv root,`2026.01.03,`trades,`) set .Q.en[root;([] time:enlist 2026.01.02D18:00:00; sym:enlist `EURUSD; px:enlist 1.1)];
    (` sv root,`2026.01.02,`trades,`) set .Q.en[root;([] time:enlist 2026.01.02D10:00:00; sym:enlist `EURUSD; px:enlist 1.0)];
    spec:`table`columns`time!(`trades;`time`px;`time);
    loc:.qetl.source.local_read[root;spec;2026.01.02D18:00;2026.01.02D20:00];
    far:{[x] `trades set ([] date:2026.01.03 2026.01.02; time:2026.01.02D18:00 2026.01.02D10:00; px:1.1 1.0); value x};
    rem:.qetl.source.hdb_read[far;spec;2026.01.02D18:00;2026.01.02D20:00];
    `.qetl.io.calendar set saved 0; `.qetl.io.native_day_fn set saved 1;
    system"rm -rf build/test-hdb-read-roll";
    .qunit.assertEquals[loc`px;enlist 1.1;"the 18:00 row filed under the next date is read"];
    .qunit.assertEquals[rem`px;enlist 1.1;"and so is the IPC select's date window"]};
