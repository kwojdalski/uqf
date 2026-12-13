/ hdb_exec_benchmark_trades_backfill.q - judge a window of PUBLIC prints from the HDB (.qpipe.job.hdb_exec_benchmark_trades_backfill, #3067).
/ .
/ The bounded twin of exec_benchmark_trades1. For each window the hdb_exec_benchmark_trades source reads the HDB's crypto_public_trades and the books around
/ them, this worker's transform judges them with the one function the live job applies (.qpipe.transform.exec_benchmark.trade_rows), and the rows land in the
/ SAME `exec_benchmark` table the live job feeds, under one key: (feed; venue; sym; trade_id; benchmark). A window the live job also judged is replaced,
/ not counted twice. The twin of the fills is hdb_exec_benchmark_fills_backfill: the two jobs write one table, so each twin is a PARTITION of it (partition
/ `trade, partition_column `feed) and its `replace clears only the rows of its own feed.
/ .
/ WHAT IT SHARES, AND SO CANNOT DRIFT FROM: the function, the benchmark set, the library's dispatcher, the as-of rule and the age limit of a book.
/ tests/q/test_hdb_exec_benchmark_trades_backfill.q runs the live job and this worker over the same prints and books and requires the same rows.
/ .
/ WHERE IT DIFFERS FROM THE LIVE JOB, on purpose: `time` is the print's stamp plus the horizon, the earliest the live row could have been stamped; the books
/ are the latest of each venue at the instants the benchmarks read, not a buffer; and a print the live job expired because its books never arrived is judged here
/ if the HDB has them. on_conflict `replace for the reason hdb_crypto_trade_markout_backfill gives: one key can sit in two date partitions near midnight.

\d .

/ How long a window is: one day.
.qpipe.job.hdb_exec_benchmark_trades_backfill.width:1D

/ The rows are the feed's, a value is a finite number, a row is judged no higher than it is, and no row names a fit.
/ @param batch the transformed rows
/ @return no failures, or the offending rows' count
/ @eg count .qpipe.job.hdb_exec_benchmark_trades_backfill.quality_check[0#.qetl.plant.shape `exec_benchmark]  ->  0
.qpipe.job.hdb_exec_benchmark_trades_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    ranks:.qf.exec.bench_level_rank;
    wrong_feed:count select from batch where not feed=`trade;
    broken:count select from batch where (null val) or val in -0w 0w;
    above:sum (ranks batch`judged)>ranks batch`level;
    fitted:count select from batch where not null model_id;
    bad:wrong_feed+broken+above+fitted;
    $[0=bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `consistent_rows; status:enlist `fail; detail:enlist string[bad]," row(s) a print twin cannot have made")]}

/ What a run records about its window.
/ @param batch the transformed rows
/ @return the prints judged, syms and benchmarks
/ @eg .qpipe.job.hdb_exec_benchmark_trades_backfill.facts[0#.qetl.plant.shape `exec_benchmark]  ->  (enlist `span)!enlist "empty window"
.qpipe.job.hdb_exec_benchmark_trades_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `trades`syms`benchmarks!(count distinct flip batch`venue`sym`trade_id;count distinct batch`sym;count distinct batch`benchmark)}

/ The window's rows: the live job's judging, with `time` the print's stamp plus the horizon.
/ @param trades the window's prints
/ @param books the books around them
/ @return rows in exec_benchmark's columns
.qpipe.job.hdb_exec_benchmark_trades_backfill.series:{[trades;books]
    r:.qpipe.transform.exec_benchmark.trade_rows[trades;books];
    (cols .qetl.plant.shape `exec_benchmark) xcols update time:trade_time+.qpipe.transform.exec_benchmark.horizon[] from r}

\d .

/ The twin's judging: the live job's function, with the core's `time` kept (the print's stamp plus the horizon).
.qetl.transform.define[`hdb_exec_benchmark_trades;`inputs`output`fn`examples!(
    `crypto_public_trades`market_data!(.qpipe.transform.exec_benchmark.trades_in;.qpipe.transform.exec_benchmark.books_in);
    .qetl.plant.shape `exec_benchmark;
    {[crypto_public_trades;market_data] .qpipe.job.hdb_exec_benchmark_trades_backfill.series[crypto_public_trades;market_data]};
    / The live job's example, with the horizon added to `time`: the same five benchmarks of the same print.
    enlist `inputs`expected!(
        `crypto_public_trades`market_data!(.qpipe.transform.exec_benchmark.example_trades[];.qpipe.transform.exec_benchmark.example_books[]);
        (cols .qetl.plant.shape `exec_benchmark) xcols update time:trade_time+.qpipe.transform.exec_benchmark.horizon[] from
            .qpipe.transform.exec_benchmark.expected_of[`trade;.qpipe.transform.exec_benchmark.book_names;enlist "t1";
                ([] time:enlist 2026.09.17D10:00:05; sym:enlist `X; venue:enlist `V1; price:enlist 100.02; size:enlist 2f; side:enlist 1; level:enlist `market);
                enlist[`book]!enlist .qpipe.transform.exec_benchmark.example_book[]])
    )];

.qetl.job.bounded.define[`hdb_exec_benchmark_trades_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`on_conflict`output_reach`twin_of`partition`partition_column!
    (`hdb_exec_benchmark_trades;enlist `exec_benchmark;.qpipe.job.hdb_exec_benchmark_trades_backfill.width;`hdb_exec_benchmark_trades;
     .qpipe.job.hdb_exec_benchmark_trades_backfill.quality_check;.qpipe.job.hdb_exec_benchmark_trades_backfill.facts;
     `hdb_exec_benchmark_trades_backfill1;
     "bounded: judges the HDB's public prints against its market_data, into exec_benchmark, with the function exec_benchmark_trades1 applies live";
     `feed`venue`sym`trade_id`benchmark;`trade_time;`replace;{[] .qpipe.transform.exec_benchmark.horizon[]};`exec_benchmark_trades;`trade;`feed)];
