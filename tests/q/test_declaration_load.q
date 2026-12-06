/ test_declaration_load.q - .qetl.load: which declaration files a process
/ loads when it says what it runs (#902). The selected LOAD itself needs a
/ fresh process - this one has loaded the whole tree - and runs in
/ python/uqs/tests/test_peachq_pipelines.py against a schema without `quote`.


.qt.qetl.load.test_no_names_select_no_files:{[t]
    .qunit.assertEquals[count .qetl.load.files `symbol$();0;"the infrastructure-only selection"];
    }

/ hdb_order_quality_backfill calls order_outcomes' normalizer and order_quality's rolling
/ series. (superbook, the example before #3199, reads the plant's shape now, not market_data's.)
.qt.qetl.load.test_a_process_takes_in_the_peer_job_it_calls:{[t]
    f:.qetl.load.files `hdb_order_quality_backfill1;
    .qunit.assertTrue[all ("src/etl/streaming/order_outcomes.q";"src/etl/streaming/order_quality.q") in f;
        "the worker takes in the two streaming jobs it calls"];
    .qunit.assertEquals[.qetl.load.files `superbook1;enlist "src/etl/streaming/superbook.q";"and a job that calls no peer takes in none"];
    }

.qt.qetl.load.test_names_resolve_in_load_order_whatever_order_they_come_in:{[t]
    a:.qetl.load.files `superbook1`exec_bars;
    .qunit.assertEquals[a;.qetl.load.files `exec_bars`superbook1;"order-free"];
    .qunit.assertEquals[a;.qetl.load.order where .qetl.load.order in a;"init.q's order"];
    }

.qt.qetl.load.test_an_unknown_name_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.load.files;`nosuchproc1;"*no declared process or job named nosuchproc1*";
        "a typo must not load nothing and look like it worked"];
    }

.qt.qetl.load.test_a_source_selects_its_own_file_and_no_job:{[t]
    / What `uqs config sources check` loads: nothing of a job (#902's
    / problem, for the source check).
    .qunit.assertEquals[.qetl.load.source_files `duckdb_deals;enlist "src/etl/sources/duckdb_deals.q";
        "the source's file alone"];
    }

.qt.qetl.load.test_an_unknown_source_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.load.source_files;`nosuchsource;"*no declared source named nosuchsource*";
        "a typo must not load nothing and look like it worked"];
    }

.qt.qetl.load.test_a_source_selection_and_a_job_selection_load_together:{[t]
    .qetl.load.only:enlist `exec_bars;
    .qetl.load.only_sources:enlist `duckdb_deals;
    want:.qetl.load.order where .qetl.load.order in .qetl.load.files[`exec_bars],.qetl.load.source_files `duckdb_deals;
    r:@[.qetl.load.selected;();{x}];
    delete only, only_sources from `.qetl.load;
    .qunit.assertEquals[r;want;"both selections, in init.q's order"]};

.qt.qetl.load.test_a_file_with_a_space_in_its_name_is_refused_by_name:{[t]
    / #2954: a duplicate a file manager leaves beside a declaration failed the whole load as a bare nyi
    .qunit.assertThrows[.qetl.load.one;"src/etl/streaming/my_job copy.q";
        "etl load: src/etl/streaming/my_job copy.q has a space in its name*";"the name says what to do"]};

.qt.qetl.load.test_a_failed_load_names_the_file:{[t]
    .qunit.assertThrows[.qetl.load.one;"src/etl/streaming/nosuch.q";
        "etl load: src/etl/streaming/nosuch.q failed: *";"which file stopped the load"];
    }


/ A fresh directory holding `files`, empty when there are none.
.qt.qetl.load.dir_with:{[files] d:first system"mktemp -d"; {[d;f] (hsym `$d,"/",f) 0: enlist "/ x"}[d] each files; d}

.qt.qetl.load.test_a_full_load_takes_a_directory_s_q_files_alphabetically:{[t]
    d:.qt.qetl.load.dir_with[("b.q";"a.q";"notes.txt")];
    .qunit.assertEquals[.qetl.load.dir_files d;(d,"/a.q";d,"/b.q");
        "only .q files, in the order init.q has always loaded them"]};

.qt.qetl.load.test_only_reactions_may_be_empty:{[t]
    d:.qt.qetl.load.dir_with[()];
    .qunit.assertThrows[.qetl.load.dir_files;d;"etl load: no .q files under *";
        "an empty sources/ or workers/ is a broken tree, not an empty one"];
    r:d,"/reactions"; system"mkdir -p ",r;
    .qunit.assertEquals[.qetl.load.dir_files r;();"a tree need have no reactions"]};

.qt.qetl.load.test_an_empty_selection_loads_no_declaration:{[t]
    / `only` is what a process sets before src/etl/init.q; set here, then
    / removed, so no later suite sees a selection nobody made.
    .qetl.load.only:`symbol$();
    r:@[.qetl.load.declarations;("src/etl/sources";"src/etl/workers");{x}];
    delete only from `.qetl.load;
    .qunit.assertEquals[r;();"the infrastructure-only selection loads nothing"]};

/ `f` applied to `x` with .qetl.load.after set to `after` for the call, and put back however `f` ends; what it returned,
/ or the error text it threw.
.qt.qetl.load.with_after:{[after;f;x]
    keep:.qetl.load.after;
    .qetl.load.after:after;
    r:@[f;x;{"ERR|",x}];
    .qetl.load.after:keep;
    r}

.qt.qetl.load.test_a_file_loads_after_the_peers_it_declares:{[t]
    / #3155: a.q reads z.q at load, so the declared order must beat the alphabet
    d:"src/etl/transforms/";
    r:.qt.qetl.load.with_after[(enlist `$d,"a.q")!enlist enlist `$d,"z.q";.qetl.load.sort;(d,"m.q";d,"a.q";d,"z.q")];
    .qunit.assertEquals[r;(d,"m.q";d,"z.q";d,"a.q");"a.q after z.q, the rest alphabetical"]};

.qt.qetl.load.test_a_declared_cycle_is_refused_by_name:{[t]
    d:"src/etl/transforms/";
    r:.qt.qetl.load.with_after[(`$d,/:("a.q";"b.q"))!enlist each `$d,/:("b.q";"a.q");.qetl.load.sort;(d,"a.q";d,"b.q")];
    / two asserts: KDB-X refuses a `like` pattern with three wildcards as nyi
    .qunit.assertEquals[r;"ERR|etl load: .qetl.load.after orders ",d,"a.q, ",d,"b.q in a cycle - none of them can load first";
        "a cycle names its files, not a hang or a silent order"]};

.qt.qetl.load.test_a_peer_outside_the_files_does_not_hold_a_file_back:{[t]
    / a selected load may leave the peer out; the plan's closure is what brings it in
    d:"src/etl/transforms/";
    r:.qt.qetl.load.with_after[(enlist `$d,"a.q")!enlist enlist `$d,"gone.q";.qetl.load.sort;(d,"b.q";d,"a.q")];
    .qunit.assertEquals[r;(d,"a.q";d,"b.q");"alphabetical"]};

.qt.qetl.load.test_the_tree_loads_with_every_tie_broken_in_reverse:{[t]
    / #3155: seven transforms read a peer at load time, and only the alphabet held them in order - loading each
    / directory in reverse failed on markout_variants.q. A child q loads the tree with .qetl.load.reverse set, so a
    / load-time read of a peer that .qetl.load.after (src/etl/init.q) does not declare fails here.
    out:system "env ",.qt.support.q_interpreter[]," tests/q/run_declaration_load_order.q -q < /dev/null 2>&1";
    r:out where out like "RESULT|*";
    .qunit.assertEquals[r;enlist "RESULT|ok";"the reverse-order load: ",$[count r; last r; last out]]};

/ #3259: an editor's lock file (.#job.q, often a dangling link) sorted first and broke the load.
.qt.qetl.load.test_a_hidden_or_editor_lock_file_is_not_loaded:{[t]
    d:"build/test-decl-",string .z.i;
    system"rm -rf ",d; system"mkdir -p ",d;
    (hsym `$d,"/a.q") 0: enlist "/ nothing";
    (hsym `$d,"/.hidden.q") 0: enlist "/ nothing";
    system"ln -s user@host.123:1600000000 ",d,"/.#a.q";
    f:.qetl.load.dir_files d;
    system"rm -rf ",d;
    .qunit.assertEquals[f;enlist d,"/a.q";"only the file a person wrote"]};
