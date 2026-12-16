// test_normalized_rebuild.q - a date of `market_data` (and the generic rebuild, shown on `executions`) rebuilt from the normalizer's source tables
// (.qetl.job.stream.normalizer.rebuild_date, src/etl/core/normalizer_rebuild.q; the workers in workers/hdb_*_rebuild_backfill.q, #3566).
// .
// No HDB: the read the rebuild makes is replaced by one over in-memory source tables, which also records each read, so what is proven is
// everything on this side of it: which tables and syms are read, how a chunk is mapped, and what comes back.
// The day is 2026.10.09. Every expected row is worked from the normalizer's mappings (src/etl/streaming/executions.q).

.qt.qetl.normalizer_rebuild.t:2026.10.09D10:00:00.000000000

/ The source tables of the day. Two syms in trades, one in crypto_trades (the second row has no source stamp), a filled order and a cancelled
/ one - the cancelled is dropped by the mapping - and a filled order of another sym.
.qt.qetl.normalizer_rebuild.tables:{[]
    t:.qt.qetl.normalizer_rebuild.t;
    `trades`crypto_trades`orders!(
        ([] time:t+0D00:00:00.5 0D00:05:00.5; sym:`EURUSD`GBPUSD; side:1 -1j; trade_price:1.085 1.3; size:1e6 2e6; pip_factor:2#10000j; fill_id:("f1";"f2"));
        ([] time:t+0D00:01:00.5 0D00:02:00.5; source_time:(t+0D00:01:00;0Np); sym:`BTCUSD`BTCUSD; venue:2#`binance; side:1 -1j; trade_price:61999 62001f;
            size:0.5 2f; fee:1.5 0.1; fee_currency:2#`USD; exchange_fill_id:("x1";"x2"));
        ([] time:t+0D00:03:00.5 0D00:03:30.5 0D00:04:00.5; order_id:7 8 9j; sym:`EURUSD`EURUSD`GBPUSD; book:`b1`b1`b2; product:3#`spot; side:1 1 -1j;
            size:3e6 1e6 4e6; price:1.09 1.1 1.31; order_status:`filled`cancelled`filled))}

.qt.qetl.normalizer_rebuild.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status-normalized-rebuild"];
    system"mkdir -p build/test-status-normalized-rebuild";
    }

.qt.qetl.normalizer_rebuild.reads:()
.qt.qetl.normalizer_rebuild.hidden:`symbol$()
.qt.qetl.normalizer_rebuild.saved:()
.qt.qetl.normalizer_rebuild.saved_dates:()
.qt.qetl.normalizer_rebuild.dates:enlist 2026.10.09

/ A read over the tables above: the window on time, the syms asked for, the columns named. Each call is recorded.
.qt.qetl.normalizer_rebuild.read:{[h;spec;a;b]
    syms:$[`syms in key spec; spec`syms; `symbol$()];
    `.qt.qetl.normalizer_rebuild.reads set .qt.qetl.normalizer_rebuild.reads,enlist (spec`table;spec`columns;syms);
    r:$[spec[`table] in .qt.qetl.normalizer_rebuild.hidden; 0#(.qt.qetl.normalizer_rebuild.tables[]) spec`table; (.qt.qetl.normalizer_rebuild.tables[]) spec`table];
    r:select from r where time>=a, time<b;
    if[count syms; r:select from r where sym in syms];
    (spec`columns)#r}

.qt.qetl.normalizer_rebuild.setUp_stub:{[]
    `.qt.qetl.normalizer_rebuild.reads set ();
    `.qt.qetl.normalizer_rebuild.hidden set `symbol$();
    `.qt.qetl.normalizer_rebuild.saved set .qetl.job.stream.normalizer.read;
    `.qetl.job.stream.normalizer.read set .qt.qetl.normalizer_rebuild.read;
    `.qt.qetl.normalizer_rebuild.saved_dates set .qetl.job.stream.normalizer.partition_dates;
    `.qt.qetl.normalizer_rebuild.dates set enlist 2026.10.09;
    `.qetl.job.stream.normalizer.partition_dates set {[h] .qt.qetl.normalizer_rebuild.dates};
    }

.qt.qetl.normalizer_rebuild.tearDown_stub:{[]
    `.qetl.job.stream.normalizer.read set .qt.qetl.normalizer_rebuild.saved;
    `.qetl.job.stream.normalizer.partition_dates set .qt.qetl.normalizer_rebuild.saved_dates;
    }

.qt.qetl.normalizer_rebuild.rebuilt:{[] .qetl.job.stream.normalizer.rebuild_date[`executions;0i;2026.10.09D00:00:00.000000000;2026.10.10D00:00:00.000000000]}

/ The date's fills as the normalizer gives them, each with the plant `time` of its source row.
.qt.qetl.normalizer_rebuild.expected:{[]
    t:.qt.qetl.normalizer_rebuild.t;
    ([] time:t+0D00:00:00.5 0D00:01:00.5 0D00:02:00.5 0D00:03:00.5 0D00:04:00.5 0D00:05:00.5;
        source_time:t+0D00:00:00.5 0D00:01:00 0D00:02:00.5 0D00:03:00.5 0D00:04:00.5 0D00:05:00.5;
        sym:`EURUSD`BTCUSD`BTCUSD`EURUSD`GBPUSD`GBPUSD; venue:`fx`binance`binance`fx`fx`fx; side:1 1 -1 1 -1 -1j;
        size:1000000 0.5 2 3000000 4000000 2000000f; price:1.085 61999 62001 1.09 1.31 1.3; fee:0 1.5 0.1 0 0 0f; fee_ccy:(`;`USD;`USD;`;`;`);
        fill_id:("f1";"x1";"x2";.qetl.coerce.id_text 7j;.qetl.coerce.id_text 9j;"f2"); book:(`;`;`;`b1;`b2;`); product:(`;`;`;`spot;`spot;`);
        clock:`receipt`venue`receipt`receipt`receipt`receipt)}

/ a date rebuilt from the source tables is what the normalizer's mappings give, in time order, each row with its source row's `time`
.qt.qetl.normalizer_rebuild.test_a_date_is_the_union_of_its_sources_mapped_with_their_own_time:{[t]
    r:.qt.qetl.normalizer_rebuild.rebuilt[];
    .qunit.assertEquals[cols r;cols .qetl.plant.shape `executions;"in the plant's columns, time first"];
    .qunit.assertEquals[r;.qt.qetl.normalizer_rebuild.expected[];"the six fills; the cancelled order is dropped by the mapping, not by the rebuild"]};

/ the same mapping the live normalizer applies: normalize, batch by batch, gives the same rows apart from `time`
.qt.qetl.normalizer_rebuild.test_a_rebuilt_row_is_the_row_normalize_gives:{[t]
    tb:.qt.qetl.normalizer_rebuild.tables[];
    live:raze {[tb;s] .qetl.job.stream.normalizer.normalize[`executions;s;tb s]}[tb] each `trades`crypto_trades`orders;
    r:.qt.qetl.normalizer_rebuild.rebuilt[];
    .qunit.assertEquals[`source_time xasc delete time from r;`source_time xasc live;"normalize's rows, whatever order they came in"]};

/ a source stays one sym-day in the heap: the sym listing is one narrow read, then one read per sym
.qt.qetl.normalizer_rebuild.test_each_source_is_read_one_sym_at_a_time:{[t]
    .qt.qetl.normalizer_rebuild.rebuilt[];
    rd:.qt.qetl.normalizer_rebuild.reads;
    srcs:`trades`crypto_trades`orders;
    .qunit.assertEquals[`long$ {[rd;s] sum s=rd[;0]}[rd] each srcs;3 2 3;"the sym listing and a read per sym, per source: the presence of the date is not a read of the table"];
    chunks:raze {[rd;s] rd[;2] where (s=rd[;0]) and 0<count each rd[;2]}[rd] each srcs;
    .qunit.assertEquals[asc chunks;asc (enlist each `EURUSD`GBPUSD`BTCUSD`EURUSD`GBPUSD);"each chunk names one sym"];
    .qunit.assertEquals[distinct count each chunks;enlist 1;"never two together"]};

/ over IPC the HDB's own date list decides: a source with no rows that day passes, a date the HDB does not hold refuses
.qt.qetl.normalizer_rebuild.test_over_ipc_an_empty_source_day_passes_and_a_missing_date_is_refused:{[t]
    `.qt.qetl.normalizer_rebuild.hidden set enlist `orders;
    r:.qt.qetl.normalizer_rebuild.rebuilt[];
    .qunit.assertEquals[count r;4;"orders holds no rows that day: a legitimately empty source, its fills are simply absent"];
    `.qt.qetl.normalizer_rebuild.dates set enlist 2026.10.08;
    f:{.qetl.job.stream.normalizer.rebuild_date[`executions;0i;2026.10.09D00:00:00.000000000;2026.10.10D00:00:00.000000000]};
    .qunit.assertThrows[f;::;"*has no partition for 2026.10.09 in the HDB*";"a date the HDB lists no partition for is refused, naming the table and the date"]};

.qt.qetl.normalizer_rebuild.test_a_window_that_is_not_one_date_is_refused:{[t]
    f:{.qetl.job.stream.normalizer.rebuild_date[`executions;0i;2026.10.09D00:00:00.000000000;2026.10.09D12:00:00.000000000]};
    .qunit.assertThrows[f;::;"*window is one date*";"half a date is not replaced"]};

/ a normalizer declaring a replay key is refused, naming it
.qt.qetl.normalizer_rebuild.test_a_normalizer_that_declares_carry_is_refused_by_name:{[t]
    d:.qetl.job.stream.normalizer.def `executions;
    `.qetl.job.stream.normalizer.registry set .qetl.job.stream.normalizer.registry,enlist[`executions]!enlist enlist d,enlist[`carry]!enlist 1b;
    r:@[.qetl.job.stream.normalizer.require_rebuildable;`executions;{x}];
    `.qetl.job.stream.normalizer.registry set .qetl.job.stream.normalizer.registry,enlist[`executions]!enlist enlist d;
    .qunit.assertTrue[r like "rebuild: normalizer executions declares carry*";"names the normalizer and the key"]};

/ a mapping that returns more rows than it is given cannot be rebuilt
.qt.qetl.normalizer_rebuild.test_a_filtering_mapping_keeps_the_time_of_the_rows_it_keeps:{[t]
    tb:.qt.qetl.normalizer_rebuild.tables[]`orders;
    r:.qetl.job.stream.normalizer.rows_with_time[`executions;`orders;tb];
    .qunit.assertEquals[r`time;tb[`time] 0 2;"the cancelled order, in the middle, is dropped and each survivor keeps its own time"]};

/ the worker: a date is replaced, and a rebuild under a new version replaces it again without growing it
.qt.qetl.normalizer_rebuild.run_worker:{[w;v]
    .qt.support.reset_coverage_ledger[];
    w1:`$string[w],"1";
    setenv[`UQF_SOURCE_CRED_HDB;""];
    (get ` sv `.qpipe.job,w,`init)[`source_version`range_from`range_to!(v;2026.10.09D00:00:00.000000000;2026.10.10D00:00:00.000000000)];
    r:(get ` sv `.qpipe.job,w,`run)[];
    (get ` sv `.qpipe.job,w,`cleanup)[];
    r}

.qt.qetl.normalizer_rebuild.test_the_worker_replaces_the_date_and_a_second_rebuild_is_idempotent:{[t]
    .qetl.job.bounded.state.release_lock `hdb_market_data_rebuild_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_market_data_rebuild_backfill;
    fx:.qpipe.source.hdb_market_data_sources.fixture[];
    `market_data set 0#.qetl.plant.shape `market_data;
    / a live row of the date the sources no longer hold
    `market_data set (get `market_data),update time:2026.10.09D08:00:00, sym:`GONE from 1#fx;
    r1:.qt.qetl.normalizer_rebuild.run_worker[`hdb_market_data_rebuild_backfill;`v1];
    n1:count get `market_data;
    r2:.qt.qetl.normalizer_rebuild.run_worker[`hdb_market_data_rebuild_backfill;`v2];
    .qunit.assertEquals[(r1`state;r2`state);`completed`completed;"both runs complete"];
    .qunit.assertEquals[(get `market_data)`sym;fx`sym;"the date holds what the sources give: the row they no longer hold is replaced"];
    .qunit.assertEquals[n1;count get `market_data;"and a second rebuild, under a new version, leaves it as it was"]};
