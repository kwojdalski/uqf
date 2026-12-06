/ exec_benchmark_fills.q - the live execution benchmarks of our own fills (.qpipe.job.exec_benchmark_fills, #3067).
/ .
/ The fill half of the execution benchmarks: exec_benchmark_fills1 subscribes to `executions` and `market_data` and judges every fill of ours
/ against the books around it, publishing `exec_benchmark` with feed `fill. Everything but the table it reads is shared with the print job
/ (exec_benchmark_trades.q) through the transform namespace (src/etl/transforms/exec_benchmark.q): the books, the set, the horizon, the
/ lateness, the grid. See exec_benchmark_trades.q's header for why these are horizon jobs and why there are two.
/ .
/ WHAT THE FILL JOB CANNOT KNOW. `executions` carry no order, so a fill's placement time, liquidity and parent order are unknown to the live job,
/ and the fill-level and parent-level benchmarks have no value for what it publishes: the twin reads them from the optional HDB tables
/ `fill_orders` and `parent_orders` when the flow has them.
/ .
/ On demand, never with the stack: its inputs come from cryptorust's recorder or from cryptomock1, neither of which starts by default.
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ The fills' expected rows: the same benchmarks at the market level, and none of the fill or parent ones - the live job knows no order.
/ @return the rows of exec_benchmark, less time
/ @private
.qpipe.job.exec_benchmark_fills.example_expected:{[]
    r:.qpipe.transform.exec_benchmark.example_fills[];
    t:([] time:r`source_time; sym:r`sym; venue:r`venue; price:r`price; size:r`size; side:r`side; level:`fill; placed_time:2#0Np; liquidity:2#`; parent_id:2#`);
    .qpipe.transform.exec_benchmark.expected_of[`fill;.qpipe.transform.exec_benchmark.book_names;r`fill_id;t;enlist[`book]!enlist .qpipe.transform.exec_benchmark.example_book[]]}

.qetl.transform.define[`exec_benchmark_fills;`inputs`output`fn`examples!(
    `executions`market_data!(.qpipe.transform.exec_benchmark.fills_in;.qpipe.transform.exec_benchmark.books_in);
    .qetl.plant.published `exec_benchmark;
    .qpipe.transform.exec_benchmark.fill_rows_live;
    / A buy and a sell of 2 on V1 at 10:00:05, venue clock, the same books: the market benchmarks at level fill, and none that needs an
    / order - the live job has no feed of placements or parents.
    enlist `inputs`expected!(
        `executions`market_data!(.qpipe.transform.exec_benchmark.example_fills[];.qpipe.transform.exec_benchmark.example_books[]);
        .qpipe.job.exec_benchmark_fills.example_expected[]))];

.qetl.job.stream.at_horizons[`exec_benchmark_fills;`procname`events`reference`transform`outputs`horizon`period`event_time`reference_time`ready_on`lookback`max_age`by`retain_by`identity`remember`lateness`expire_after`keep`start_with_all`note`ephemeral!(
    `exec_benchmark_fills1;
    `executions;
    `market_data;
    `exec_benchmark_fills;
    enlist `exec_benchmark;
    .qpipe.transform.exec_benchmark.horizon[];
    .qpipe.transform.exec_benchmark.period;
    `source_time;
    `source_time;
    `both;
    0D;
    .qpipe.transform.exec_benchmark.reach_before[];
    `sym;
    `sym`source;
    `venue`sym`fill_id;
    .qpipe.transform.exec_benchmark.remember;
    .qpipe.transform.exec_benchmark.lateness;
    .qpipe.transform.exec_benchmark.horizon[]+.qpipe.transform.exec_benchmark.grace;
    .qpipe.transform.exec_benchmark.keep;
    0b;
    "execution benchmarks of our own fills, against the books around them: the market benchmarks of exec_benchmark_trades1 at fill level, from executions and market_data; the fill and parent benchmarks need an order, which the live job knows none of, and are the twin's. On demand";
    "fills waiting for their horizon at a restart are not judged, and the book history is rebuilt from the next books; the job publishes judgements, it holds no book of record - hdb_exec_benchmark_fills_backfill re-derives any window from the HDB")];
