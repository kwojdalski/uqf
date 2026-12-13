/ hdb_exec_benchmark_fills_backfill.q - judge a window of OUR FILLS from the HDB (.qpipe.job.hdb_exec_benchmark_fills_backfill, #3067).
/ .
/ The bounded twin of exec_benchmark_fills1, and the sibling of hdb_exec_benchmark_trades_backfill (src/etl/workers/hdb_exec_benchmark_trades_backfill.q,
/ whose header holds the reasoning and the differences from the live job; they are the same here). For each window the hdb_exec_benchmark_fills source reads
/ the HDB's executions, the books around them and, where the HDB holds them, the orders the fills came from and their parents; this worker's transform judges
/ them with the one function the live job applies (.qpipe.transform.exec_benchmark.fill_rows) into the SAME `exec_benchmark` table. It is the partition `fill of
/ it (partition_column `feed), so its `replace never clears a row of the prints.
/ .
/ WHERE IT DIFFERS FROM THE LIVE JOB beyond the trades twin's: it knows what the live job cannot, an order's placement time and liquidity and a parent order,
/ so a fill that has them is judged at the level they give it, and the fill-level benchmarks (queue_drift, and pretrade_cost under a fit) and the parent-level
/ ones of a known parent have a value. A window of a flow that has none of them is the live job's window row for row (the test holds it).

\d .

/ How long a window is: one day.
.qpipe.job.hdb_exec_benchmark_fills_backfill.width:1D

/ The rows are the feed's, a value is a finite number, a row is judged no higher than it is, a parent row names its parent and a plain row does not.
/ @param batch the transformed rows
/ @return no failures, or the offending rows' count
/ @eg count .qpipe.job.hdb_exec_benchmark_fills_backfill.quality_check[0#.qetl.plant.shape `exec_benchmark]  ->  0
.qpipe.job.hdb_exec_benchmark_fills_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    ranks:.qf.exec.bench_level_rank;
    wrong_feed:count select from batch where not feed=`fill;
    broken:count select from batch where (null val) or val in -0w 0w;
    above:sum (ranks batch`judged)>ranks batch`level;
    named:(0<count each batch`parent_id)<>(batch`level)=`parent;
    fitted:count select from batch where (not null model_id) and not benchmark=`pretrade_cost;
    bad:wrong_feed+broken+above+(sum named)+fitted;
    $[0=bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `consistent_rows; status:enlist `fail; detail:enlist string[bad]," row(s) a fill twin cannot have made")]}

/ What a run records about its window.
/ @param batch the transformed rows
/ @return the fills judged, syms, benchmarks and parents
/ @eg .qpipe.job.hdb_exec_benchmark_fills_backfill.facts[0#.qetl.plant.shape `exec_benchmark]  ->  (enlist `span)!enlist "empty window"
.qpipe.job.hdb_exec_benchmark_fills_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `fills`syms`benchmarks`parents!(count distinct flip batch`venue`sym`trade_id;count distinct batch`sym;count distinct batch`benchmark;count distinct (batch`parent_id) where 0<count each batch`parent_id)}

/ The window's rows: the live job's judging with the optional inputs, `time` the fill's stamp plus the horizon.
/ @param executions the window's fills
/ @param market_data the books around them
/ @param fill_orders the orders of those fills, where the HDB has them
/ @param parent_orders their parents, where the HDB has them
/ @return rows in exec_benchmark's columns
.qpipe.job.hdb_exec_benchmark_fills_backfill.series:{[executions;market_data;fill_orders;parent_orders]
    r:.qpipe.transform.exec_benchmark.fill_rows[executions;market_data;fill_orders;parent_orders];
    (cols .qetl.plant.shape `exec_benchmark) xcols update time:trade_time+.qpipe.transform.exec_benchmark.horizon[] from r}

/ The example's expected rows: the fixture's fills f1, f2 (children of P1) and f3 (a resting order), each benchmark of the fill set called through the dispatcher on
/ the fills written in the library's vocabulary - the placement, the liquidity and the parent put in by hand - and the book the fixture holds. f4, on the receipt
/ clock, is not judged, and pretrade_cost has no fit, so it has no rows.
/ @return rows in exec_benchmark's columns
/ @private
.qpipe.job.hdb_exec_benchmark_fills_backfill.example_expected:{[]
    f:.qpipe.source.hdb_exec_benchmark_fills.fixture[];
    b:f`market_data;
    book:select time:source_time, sym, venue:source, mid:0.5*(bid+ask), bid, ask, bid_size:0n, ask_size:0n from b;
    p:f`parent_orders;
    parents:select parent_id:`$parent_id, side, decision_time, start_time, end_time, total_qty, limit_price from p;
    e:3#f`executions;
    t:([] time:e`source_time; sym:e`sym; venue:e`venue; price:e`price; size:e`size; side:e`side; level:`parent`parent`fill;
        placed_time:2026.09.17D10:00:10 2026.09.17D10:00:10 2026.09.17D10:00:30; liquidity:`aggressive`aggressive`passive; parent_id:`P1`P1`);
    names:.qpipe.transform.exec_benchmark.names`fill;
    r:.qpipe.transform.exec_benchmark.expected_of[`fill;names except `pretrade_cost;e`fill_id;t;`book`parents!(book;parents)];
    (cols .qetl.plant.shape `exec_benchmark) xcols update time:trade_time+.qpipe.transform.exec_benchmark.horizon[] from r}

\d .

/ The twin's judging: the live job's function with the optional inputs, with the core's `time` kept (the fill's stamp plus the horizon).
.qetl.transform.define[`hdb_exec_benchmark_fills;`inputs`output`fn`examples!(
    `executions`market_data`fill_orders`parent_orders!(.qpipe.transform.exec_benchmark.fills_in;.qpipe.transform.exec_benchmark.books_in;.qpipe.transform.exec_benchmark.fill_orders_in;.qpipe.transform.exec_benchmark.parent_orders_in);
    .qetl.plant.shape `exec_benchmark;
    {[executions;market_data;fill_orders;parent_orders] .qpipe.job.hdb_exec_benchmark_fills_backfill.series[executions;market_data;fill_orders;parent_orders]};
    / The source's fixture: f1 and f2 are children of the parent P1 (judged at parent level, with the parent's reference prices and delay cost), f3 is a
    / passive fill with an order and no parent (queue_drift), f4 is on the receipt clock and is not judged. Every value through the dispatcher.
    enlist `inputs`expected!(
        .qpipe.source.hdb_exec_benchmark_fills.fixture[];
        .qpipe.job.hdb_exec_benchmark_fills_backfill.example_expected[]))];

.qetl.job.bounded.define[`hdb_exec_benchmark_fills_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`on_conflict`output_reach`twin_of`partition`partition_column!
    (`hdb_exec_benchmark_fills;enlist `exec_benchmark;.qpipe.job.hdb_exec_benchmark_fills_backfill.width;`hdb_exec_benchmark_fills;
     .qpipe.job.hdb_exec_benchmark_fills_backfill.quality_check;.qpipe.job.hdb_exec_benchmark_fills_backfill.facts;
     `hdb_exec_benchmark_fills_backfill1;
     "bounded: judges the HDB's own fills against its market_data, with their orders and parents where the HDB has them, into exec_benchmark, with the function exec_benchmark_fills1 applies live";
     `feed`venue`sym`trade_id`benchmark;`trade_time;`replace;{[] .qpipe.transform.exec_benchmark.horizon[]};`exec_benchmark_fills;`fill;`feed)];
