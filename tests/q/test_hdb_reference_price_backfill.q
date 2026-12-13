/ test_hdb_reference_price_backfill.q - the hdb_reference_price source and its bounded worker
/ (.qpipe.source.hdb_reference_price, .qpipe.job.hdb_reference_price_backfill, #3009).
/ .
/ The calculation is the core's (tests/q/test_refprice.q holds it against brute force, and the live job's steps against the HDB reader's
/ rows). Held here: that the source computes every defined reference price for the window it is asked for, from partitions stood in
/ for by a table with a `date` column; that the worker writes them under the live job's key, replacing, with `time` the instant; and its
/ quality check and facts.

.qt.qpipe.job.hdb_reference_price_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

.qt.qpipe.job.hdb_reference_price_backfill.at:{[sec] 2026.09.19D10:00:00+"n"$1000000000*sec}

/ Two venues' books on 2026.09.19 (a Saturday).
.qt.qpipe.job.hdb_reference_price_backfill.market:{[]
    n:6;
    ([] sym:n#`BTC; source:`x`y`x`y`x`y; source_time:.qt.qpipe.job.hdb_reference_price_backfill.at 1 2 4 6 7 9; market:n#`crypto;
        bid:100 101 102 99 100 98f; ask:102 103 104 101 102 100f; clock:n#`venue)}

/ Run f . args with `market_data` standing in for the mapped table, and put the root back.
.qt.qpipe.job.hdb_reference_price_backfill.with_market:{[md;f;args]
    had:$[`market_data in key `.; (1b;get `market_data); (0b;::)];
    `market_data set md;
    r:.[f;args;{[e] (`threw;e)}];
    $[first had; `market_data set last had; ![`.;();0b;enlist `market_data]];
    if[`threw~first r; 'last r];
    r}

.qt.qpipe.job.hdb_reference_price_backfill.forget:{[]
    names:key .qetl.refprice.defs;
    `.qetl.refprice.defs set (`symbol$())!();
    `.qetl.reference.policies set (key[.qetl.reference.policies] except `$"refprice.",/:string names)#.qetl.reference.policies;
    gone:key[.qetl.reference.variants] where string[key .qetl.reference.variants] like "refprice.*";
    `.qetl.reference.variants set (key[.qetl.reference.variants] except gone)#.qetl.reference.variants;}

/ The lock and checkpoint files go under the status directory (#1325).
.qt.qpipe.job.hdb_reference_price_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qpipe.job.hdb_reference_price_backfill.setUp_fresh:{[]
    .qt.qpipe.job.hdb_reference_price_backfill.forget[];
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_REFERENCE_PRICE;""];
    .qetl.job.bounded.state.release_lock `hdb_reference_price_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_reference_price_backfill;
    `reference_price set 0#.qetl.plant.shape `reference_price;
    }

.qt.qpipe.job.hdb_reference_price_backfill.tearDown_release:{[]
    .qt.qpipe.job.hdb_reference_price_backfill.forget[];
    .qpipe.job.hdb_reference_price_backfill.cleanup[];
    }

/ One definition: a grid of two seconds on BTC from 10:00:00 over a venue's twap, then every book change, by time of day.
.qt.qpipe.job.hdb_reference_price_backfill.define:{[]
    .qetl.refprice.define[`bf_ref;`sym`rules!(`BTC;([] rule_id:`grid`events; days:2#`all; from:(00:00;10:00:04); to:(10:00:04;24:00); venues:2#`all;
        method:`twap_mid`best_top; window:(0D00:00:02;0D); every:(0D00:00:02;0D); stale:2#0D00:00:10))]}

.qt.qpipe.job.hdb_reference_price_backfill.test_the_source_computes_every_defined_price_for_the_window_from_the_mapped_books:{[t]
    .qt.qpipe.job.hdb_reference_price_backfill.define[];
    md:.qt.support.stand_in_market_data .qt.qpipe.job.hdb_reference_price_backfill.market[];
    f:.qt.qpipe.job.hdb_reference_price_backfill.at 0;
    to:.qt.qpipe.job.hdb_reference_price_backfill.at 12;
    got:.qt.qpipe.job.hdb_reference_price_backfill.with_market[md;{[f;to] .qpipe.source.hdb_reference_price.query[{value x};f;to]};(f;to)];
    buffer:.qetl.mapped.arrange[`sym`source`source_time;.qt.qpipe.job.hdb_reference_price_backfill.market[]];
    want:.qetl.refprice.rows[`bf_ref;.qetl.refprice.memory buffer;f;to];
    .qunit.assertEquals[cols got;`time`source_time`sym`definition`bid`ask`mid`rule`config_id;"the source's columns"];
    .qunit.assertEquals[got`time;got`source_time;"time is the instant the price is for"];
    .qunit.assertEquals[delete time from got;want;"the rows the core produces over the same books"];
    .qunit.assertEquals[distinct got`rule;`grid`events;"both rules produced rows"];
    .qunit.assertEquals[(select from got where rule=`grid)`source_time;.qt.qpipe.job.hdb_reference_price_backfill.at 0 2;"the grid's ticks before 10:00:04, 10:00:00 and :02"];
    / the two seconds to :02: x's book of :01 (mid 101) for one second, from when it began; y's book of :02 (mid 102) has no length yet, so it stands as it is; the median of the two
    .qunit.assertEquals[(select from got where rule=`grid, source_time=.qt.qpipe.job.hdb_reference_price_backfill.at 2)`mid;enlist 101.5;"worked by hand"];
    sub:.qt.qpipe.job.hdb_reference_price_backfill.with_market[md;{[f;to] .qpipe.source.hdb_reference_price.query[{value x};f;to]};(.qt.qpipe.job.hdb_reference_price_backfill.at 5;.qt.qpipe.job.hdb_reference_price_backfill.at 8)];
    .qunit.assertEquals[sub;select from got where source_time>=.qt.qpipe.job.hdb_reference_price_backfill.at 5, source_time<.qt.qpipe.job.hdb_reference_price_backfill.at 8;"a window is half-open [from, to): its rows are the same rows"]};

.qt.qpipe.job.hdb_reference_price_backfill.test_with_nothing_defined_the_window_is_empty_and_typed:{[t]
    md:.qt.support.stand_in_market_data .qt.qpipe.job.hdb_reference_price_backfill.market[];
    got:.qt.qpipe.job.hdb_reference_price_backfill.with_market[md;{[f;to] .qpipe.source.hdb_reference_price.query[{value x};f;to]};(.qt.qpipe.job.hdb_reference_price_backfill.at 0;.qt.qpipe.job.hdb_reference_price_backfill.at 12)];
    .qunit.assertEquals[count got;0;"no definition, no rows"];
    .qunit.assertEquals[exec t from meta got;"ppssfffss";"in the declared types"]};

.qt.qpipe.job.hdb_reference_price_backfill.test_the_books_reach_is_the_newest_book:{[t]
    md:.qt.support.stand_in_market_data .qt.qpipe.job.hdb_reference_price_backfill.market[];
    r:.qt.qpipe.job.hdb_reference_price_backfill.with_market[md;{[a] .qpipe.source.hdb_reference_price.complete_through {value x}};enlist 0];
    / the newest book, capped by its partition's date (#3342): a book stamped earlier can still be in the next date's partition
    .qunit.assertEquals[r;.qetl.mapped.held_cap 2026.09.19;"a window ending at or before what the newest partition vouches for has every book its prices read"]};

.qt.qpipe.job.hdb_reference_price_backfill.test_the_worker_writes_under_the_live_jobs_key_and_replaces:{[t]
    d:.qetl.job.bounded.def `hdb_reference_price_backfill;
    .qunit.assertEquals[d`target_key;`definition`sym`source_time;"the key of an instant"];
    .qunit.assertEquals[(d`window_column;d`on_conflict);(`source_time;`replace);"windows cleared on the instant, replacing the live job's rows"];
    .qpipe.job.hdb_reference_price_backfill.init[.qt.qpipe.job.hdb_reference_price_backfill.spec_for[`v1;2026.09.18D00:00;2026.09.20D00:00]];
    r:.qpipe.job.hdb_reference_price_backfill.run[];
    .qunit.assertEquals[r`state;`completed;"the run completed on the fixture"];
    n:count get `reference_price;
    .qunit.assertTrue[n>0;"and published the fixture's rows"];
    / the live job already wrote an instant of the fixture, with another price, at another `time`
    `reference_price insert (`time`source_time`sym`definition`bid`ask`mid`rule`config_id)!(2026.09.19D00:00:01;2026.09.19D00:00:00;`$"BTC-USDT";`btc_ref;1f;2f;1.5;`r1;`live);
    .qpipe.job.hdb_reference_price_backfill.init[.qt.qpipe.job.hdb_reference_price_backfill.spec_for[`v2;2026.09.18D00:00;2026.09.20D00:00]];
    .qpipe.job.hdb_reference_price_backfill.run[];
    b:select from get `reference_price where source_time=2026.09.19D00:00:00;
    .qunit.assertEquals[(count b;first b`mid);(1;102f);"the instant is one row, the backfill's"]};

.qt.qpipe.job.hdb_reference_price_backfill.test_the_quality_check_refuses_an_infinite_price_and_a_repeated_instant:{[t]
    ok:.qpipe.source.hdb_reference_price.fixture[];
    .qunit.assertEquals[count .qpipe.job.hdb_reference_price_backfill.quality_check delete time from ok;0;"the fixture passes"];
    inf:update mid:0w from ok where i=0;
    .qunit.assertEquals[first (.qpipe.job.hdb_reference_price_backfill.quality_check inf)`check;`infinite_price;"an infinite price"];
    dup:ok,select from ok where i=0;
    .qunit.assertEquals[first (.qpipe.job.hdb_reference_price_backfill.quality_check dup)`check;`repeated_instant;"an instant twice"];
    / more rows than the key has columns, every one its own instant: a window of four distinct prices passes (#3264 ETLSRC-1)
    four:ok,update source_time:source_time+0D00:00:01, time:time+0D00:00:01 from select from ok where i=2;
    .qunit.assertEquals[count .qpipe.job.hdb_reference_price_backfill.quality_check four;0;"four distinct instants are no repeat"];
    .qunit.assertEquals[(.qpipe.job.hdb_reference_price_backfill.quality_check ok,ok)`detail;enlist "3 row(s) repeating an instant of a definition";"each repeated row counted once"]};

.qt.qpipe.job.hdb_reference_price_backfill.test_the_facts_say_what_the_window_produced:{[t]
    f:.qpipe.job.hdb_reference_price_backfill.facts update mid:0n from .qpipe.source.hdb_reference_price.fixture[] where i=1;
    .qunit.assertEquals[f`rows`definitions`rules`null_prices;3 1 2 1;"rows, definitions, rules and prices that are null"];
    .qunit.assertEquals[.qpipe.job.hdb_reference_price_backfill.facts 0#.qetl.plant.shape `reference_price;(enlist `window)!enlist "empty window";"an empty window says so"]};

/ The definitions are the process's: one that loaded none prices nothing, and must not replace the live job's prices of the window with
/ nothing - a live window is not ready, so nothing is published or claimed; the fixture, which stands in for the query, is (#3264 ETLSRC-5).
.qt.qpipe.job.hdb_reference_price_backfill.test_a_live_run_with_no_definition_is_not_ready:{[t]
    w:0#.qpipe.source.hdb_reference_price.fixture[];
    ready:{[w] .qpipe.source.hdb_reference_price.ready[w;2026.09.18D00:00;2026.09.20D00:00]};
    .qpipe.job.hdb_reference_price_backfill.live:0b;
    .qunit.assertEquals[ready w;();"a fixture run is never refused: its empty hours are an answer"];
    .qpipe.job.hdb_reference_price_backfill.live:1b;
    u:ready w;
    .qunit.assertTrue[(first u) like "no reference price is defined in this process*";"a live run with nothing defined is not ready, and says why"];
    .qunit.assertTrue[0<count ready .qpipe.source.hdb_reference_price.fixture[];"rows or not: with nothing defined they cannot be the definitions' prices"];
    .qt.qpipe.job.hdb_reference_price_backfill.define[];
    .qunit.assertEquals[ready w;();"with a definition, an empty window is a real answer"];
    .qpipe.job.hdb_reference_price_backfill.live:0b};

/ #3519: loading some definitions is not loading all of them - the replace would delete the others' prices of the window.
.qt.qpipe.job.hdb_reference_price_backfill.test_a_window_holding_a_definition_not_loaded_here_is_refused:{[t]
    .qt.qpipe.job.hdb_reference_price_backfill.define[];
    md:.qt.support.stand_in_market_data .qt.qpipe.job.hdb_reference_price_backfill.market[];
    f:.qt.qpipe.job.hdb_reference_price_backfill.at 0;
    to:.qt.qpipe.job.hdb_reference_price_backfill.at 12;
    had:$[`reference_price in key `.; (1b;get `reference_price); (0b;::)];
    row:(`time`source_time`sym`definition`bid`ask`mid`rule`config_id)!(f+0D00:00:01;f+0D00:00:01;`$"ETH-USDT";`eth_ref;10f;12f;11f;`r1;`live_eth);
    run:{[f;to] .qpipe.source.hdb_reference_price.query[{value x};f;to]};
    `reference_price set (0#.qetl.plant.shape `reference_price) upsert row;
    .qunit.assertThrows[{[a] .qt.qpipe.job.hdb_reference_price_backfill.with_market[a 0;a 1;a 2]};(md;run;(f;to));
        "*the target holds prices of eth_ref in the window*";"the refusal names the definition not loaded"];
    `reference_price set (0#.qetl.plant.shape `reference_price) upsert @[row;`definition;:;`bf_ref];
    ok:.qt.qpipe.job.hdb_reference_price_backfill.with_market[md;run;(f;to)];
    $[first had; `reference_price set last had; ![`.;();0b;enlist `reference_price]];
    .qunit.assertTrue[0<count ok;"a window holding only loaded definitions is computed"]};
