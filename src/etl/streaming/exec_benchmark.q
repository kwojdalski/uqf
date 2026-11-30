/ exec_benchmark.q - the live execution benchmarks (.qpipe.job.exec_benchmark_trades and .qpipe.job.exec_benchmark_fills, #3067).
/ .
/ Two horizon jobs, one table. exec_benchmark_trades1 subscribes to `crypto_public_trades` and `market_data` and judges every public print against
/ the books around it; exec_benchmark_fills1 subscribes to `executions` and `market_data` and judges every fill of ours the same way. Both publish
/ `exec_benchmark`: a long table, one row per (feed; venue; sym; trade_id; benchmark), so a benchmark added to the registry (.qf.exec.bench_measures)
/ is a row and not a column.
/ .
/ WHY HORIZON JOBS, AND WHY NOT AN "IMMEDIATE" JOB BESIDE THEM. A benchmark that reads the market AFTER a trade (the reversion, up to a
/ minute on) can be judged only once that minute has passed, and one that reads the book AT the trade can be judged the moment the trade arrives
/ - but a book stamped at the trade can arrive after the trade does, so "the moment it arrives" is a value that depends on which of the two the
/ network delivered first, and a twin re-reading the HDB would not reproduce it. The horizon kind (src/etl/core/horizon.q) waits until the
/ reference has caught up with the trade's horizon and then judges the trade against what the books say, so a trade has the SAME values whenever
/ it is judged, live or from the HDB. One kind, one horizon (the longest benchmark's: .qpipe.transform.exec_benchmark.horizon[]), every benchmark
/ of the set published together. The benchmarks that wait longer than that - next_open, the fixing, the session VWAP, a parent's end - are not
/ in the set (src/etl/transforms/exec_benchmark.q says which and why); on demand they are one call to the dispatcher.
/ .
/ WHY TWO JOBS. A horizon job has one events table and one reference table, so the prints and our fills are two jobs. They share every other
/ decision (the books, the set, the lateness, the grid) through one transform namespace (src/etl/transforms/exec_benchmark.q) and never
/ publish the same row: the `feed` column says which table a row came from, and each twin clears only its own feed's rows.
/ .
/ NO ARITHMETIC HERE, OR THERE. Every value is .qf.exec.bench[name;t;m;p], the registry's one dispatcher, on trades and books put into the
/ library's vocabulary. The kind owns the horizon, the lateness, eviction, the restart and the redelivery.
/ .
/ THE CLOCK: the trade's and the book's `source_time` - the venue's own stamp - on the venue's clock; a row on another clock is not kept.
/ A print whose aggressor the venue did not report is not judged (a cost has no sign without one).
/ .
/ WHAT THE FILL JOB CANNOT KNOW. `executions` carry no order, so a fill's placement time, liquidity and parent order are unknown to the live job,
/ and the fill-level and parent-level benchmarks have no value for what it publishes: the twin reads them from the optional HDB tables
/ `fill_orders` and `parent_orders` when the flow has them.
/ .
/ On demand, never with the stack: its inputs come from cryptorust's recorder or from cryptomock1, neither of which starts by default.
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ The print's expected rows: the book-reading market benchmarks, through the dispatcher.
/ @return the rows of exec_benchmark, less time
/ @private
.qpipe.job.exec_benchmark_trades.example_expected:{[]
    r:.qpipe.transform.exec_benchmark.example_trades[];
    t:([] time:r`source_time; sym:r`sym; venue:r`venue; price:r`price; size:r`size; side:r`side; level:`market);
    .qpipe.transform.exec_benchmark.expected_of[`trade;.qpipe.transform.exec_benchmark.book_names;r`trade_id;t;enlist[`book]!enlist .qpipe.transform.exec_benchmark.example_book[]]}

/ The fills' expected rows: the same benchmarks at the market level, and none of the fill or parent ones - the live job knows no order.
/ @return the rows of exec_benchmark, less time
/ @private
.qpipe.job.exec_benchmark_fills.example_expected:{[]
    r:.qpipe.transform.exec_benchmark.example_fills[];
    t:([] time:r`source_time; sym:r`sym; venue:r`venue; price:r`price; size:r`size; side:r`side; level:`fill; placed_time:2#0Np; liquidity:2#`; parent_id:2#`);
    .qpipe.transform.exec_benchmark.expected_of[`fill;.qpipe.transform.exec_benchmark.book_names;r`fill_id;t;enlist[`book]!enlist .qpipe.transform.exec_benchmark.example_book[]]}

\d .

.qetl.transform.define[`exec_benchmark_trades;`inputs`output`fn`examples!(
    `crypto_public_trades`market_data!(.qpipe.transform.exec_benchmark.trades_in;.qpipe.transform.exec_benchmark.books_in);
    .qetl.plant.published `exec_benchmark;
    .qpipe.transform.exec_benchmark.trade_rows;
    / A buy of 2 on V1 at 100.02 at 10:00:05, the books of two venues at 10:00:00 and one at each of the reversion's horizons: the five
    / book-reading market benchmarks, each worked through the dispatcher.
    enlist `inputs`expected!(
        `crypto_public_trades`market_data!(.qpipe.transform.exec_benchmark.example_trades[];.qpipe.transform.exec_benchmark.example_books[]);
        .qpipe.job.exec_benchmark_trades.example_expected[]))];

.qetl.transform.define[`exec_benchmark_fills;`inputs`output`fn`examples!(
    `executions`market_data!(.qpipe.transform.exec_benchmark.fills_in;.qpipe.transform.exec_benchmark.books_in);
    .qetl.plant.published `exec_benchmark;
    .qpipe.transform.exec_benchmark.fill_rows_live;
    / A buy and a sell of 2 on V1 at 10:00:05, venue clock, the same books: the market benchmarks at level fill, and none that needs an
    / order - the live job has no feed of placements or parents.
    enlist `inputs`expected!(
        `executions`market_data!(.qpipe.transform.exec_benchmark.example_fills[];.qpipe.transform.exec_benchmark.example_books[]);
        .qpipe.job.exec_benchmark_fills.example_expected[]))];

/ Every second, once a trade's horizon has passed and the books have reached it.
.qetl.job.stream.at_horizons[`exec_benchmark_trades;`procname`events`reference`transform`outputs`horizon`period`event_time`reference_time`ready_on`lookback`max_age`by`retain_by`identity`remember`lateness`expire_after`keep`start_with_all`note`ephemeral!(
    `exec_benchmark_trades1;
    `crypto_public_trades;
    `market_data;
    `exec_benchmark_trades;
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
    `venue`trade_id;
    .qpipe.transform.exec_benchmark.remember;
    .qpipe.transform.exec_benchmark.lateness;
    .qpipe.transform.exec_benchmark.horizon[]+.qpipe.transform.exec_benchmark.grace;
    .qpipe.transform.exec_benchmark.keep;
    0b;
    "execution benchmarks of the public prints, against the books around them: mid at the trade, spread capture, best venue, consolidated mid and the reversion, from crypto_public_trades and market_data. On demand: its inputs come from cryptorust's recorder or from cryptomock1, neither of which starts by default";
    "prints waiting for their horizon at a restart are not judged, and the book history is rebuilt from the next books; the job publishes judgements, it holds no book of record - hdb_exec_benchmark_trades_backfill re-derives any window from the HDB")];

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
    `venue`fill_id;
    .qpipe.transform.exec_benchmark.remember;
    .qpipe.transform.exec_benchmark.lateness;
    .qpipe.transform.exec_benchmark.horizon[]+.qpipe.transform.exec_benchmark.grace;
    .qpipe.transform.exec_benchmark.keep;
    0b;
    "execution benchmarks of our own fills, against the books around them: the market benchmarks of exec_benchmark_trades1 at fill level, from executions and market_data; the fill and parent benchmarks need an order, which the live job knows none of, and are the twin's. On demand";
    "fills waiting for their horizon at a restart are not judged, and the book history is rebuilt from the next books; the job publishes judgements, it holds no book of record - hdb_exec_benchmark_fills_backfill re-derives any window from the HDB")];
