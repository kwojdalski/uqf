/ test_exec_benchmark_fills.q - the live execution benchmarks of our own fills (.qt.qpipe.job.exec_benchmark_fills, #3067).
/ .
/ The sibling of test_exec_benchmark_trades.q for `executions`. The live job knows no order, so it judges each fill at market on what it is; the benchmarks that need a
/ placement time or a parent have no value for what it publishes (the twin judges them, test_hdb_exec_benchmark_fills_backfill.q).

.qt.qpipe.job.exec_benchmark_fills.twin_renames:()!()

/ Where tests/q/test_twins.q finds its equivalence held: the live job and the worker over one flow, in the twin's own test file.
.qt.qpipe.job.exec_benchmark_fills.twin_test:"tests/q/test_hdb_exec_benchmark_fills_backfill.q: the live job and the worker over one flow, row for row"

.qt.qpipe.job.exec_benchmark_fills.t:2026.09.17D10:00:00.000000000
.qt.qpipe.job.exec_benchmark_fills.sent:()

.qt.qpipe.job.exec_benchmark_fills.setUp_fresh:{[]
    `.qt.qpipe.job.exec_benchmark_fills.sent set ();
    .qetl.job.stream.reset `exec_benchmark_fills;
    .qetl.job.stream.wire[`exec_benchmark_fills;{[n;tb;x] .qt.qpipe.job.exec_benchmark_fills.sent,:enlist (n;tb;x); count x}[`exec_benchmark_fills]];
    }

.qt.qpipe.job.exec_benchmark_fills.tearDown_unwire:{[]
    (` sv `.qpipe.job,`exec_benchmark_fills,`publish) set .qetl.job.stream.unwired `exec_benchmark_fills;
    }

.qt.qpipe.job.exec_benchmark_fills.books:{[]
    b:update time:source_time+0D00:00:00.1 from .qpipe.transform.exec_benchmark.example_books[];
    last_of:select by sym, source from b;
    b,update time:(.qt.qpipe.job.exec_benchmark_fills.t+0D00:02:00), source_time:.qt.qpipe.job.exec_benchmark_fills.t+0D00:01:30 from 0!last_of}

/ The example's two fills as the plant carries them, and a third on the receipt clock, which the live job does not keep.
.qt.qpipe.job.exec_benchmark_fills.filled:{[]
    f:.qpipe.transform.exec_benchmark.example_fills[];
    f,:update fill_id:enlist "f3", clock:`receipt from 1#f;
    update time:source_time+0D00:00:00.2 from f}

.qt.qpipe.job.exec_benchmark_fills.feed:{[tb;x] .qpipe.job.exec_benchmark_fills.on_batch[tb;x]}
.qt.qpipe.job.exec_benchmark_fills.tick:{[now] .qpipe.job.exec_benchmark_fills.score_ready now}
.qt.qpipe.job.exec_benchmark_fills.published:{[] raze {x 2} each .qt.qpipe.job.exec_benchmark_fills.sent}

.qt.qpipe.job.exec_benchmark_fills.contract_driver:{[]
    .qt.qpipe.job.exec_benchmark_fills.feed[`market_data;.qt.qpipe.job.exec_benchmark_fills.books[]];
    .qt.qpipe.job.exec_benchmark_fills.feed[`executions;.qt.qpipe.job.exec_benchmark_fills.filled[]];
    .qt.qpipe.job.exec_benchmark_fills.tick[.qt.qpipe.job.exec_benchmark_fills.t+0D00:02:00]}

.qt.qpipe.job.exec_benchmark_fills.test_the_job_reads_fills_and_books_and_publishes_the_shared_table:{[tc]
    d:.qetl.job.stream.horizons.def `exec_benchmark_fills;
    .qunit.assertEquals[(d`events;d`reference;d`outputs);(`executions;`market_data;enlist `exec_benchmark);"our fills and the books in, the benchmark table out"];
    .qunit.assertEquals[(d`identity;d`event_time;d`ready_on);(`venue`sym`fill_id;`source_time;`both);"a fill is (venue; sym; fill_id), on the venue's clock: a venue numbers its fills per symbol (#3312)"];
    j:.qetl.job.stream.def `exec_benchmark_fills;
    .qunit.assertEquals[(j`procname;j`start_with_all);(`exec_benchmark_fills1;0b);"on demand, its own process"];
    .qunit.assertEquals[first .qetl.uptime.twins `exec_benchmark_fills;`hdb_exec_benchmark_fills_backfill;"its own twin, not the prints'"]};

.qt.qpipe.job.exec_benchmark_fills.test_a_fill_is_judged_at_market_with_every_value_the_dispatchers:{[tc]
    .qt.qpipe.job.exec_benchmark_fills.feed[`market_data;.qt.qpipe.job.exec_benchmark_fills.books[]];
    .qt.qpipe.job.exec_benchmark_fills.feed[`executions;.qt.qpipe.job.exec_benchmark_fills.filled[]];
    .qt.qpipe.job.exec_benchmark_fills.tick[.qt.qpipe.job.exec_benchmark_fills.t+0D00:02:00];
    p:.qt.qpipe.job.exec_benchmark_fills.published[];
    .qunit.assertEquals[asc distinct p`trade_id;("f1";"f2");"the receipt-clock fill is not judged"];
    .qunit.assertEquals[(distinct p`feed;distinct p`level;distinct p`judged);(enlist `fill;enlist `fill;enlist `market);"a fill is a fill row, its market benchmarks judged at market"];
    .qunit.assertEquals[asc distinct p`benchmark;asc .qpipe.transform.exec_benchmark.book_names;"the live job knows no order: no placement or parent benchmark has a value for it"];
    r:.qpipe.transform.exec_benchmark.example_fills[];
    t:([] time:r`source_time; sym:r`sym; venue:r`venue; price:r`price; size:r`size; side:r`side; level:`fill; placed_time:2#0Np; liquidity:2#`; parent_id:2#`);
    m:enlist[`book]!enlist .qpipe.transform.exec_benchmark.example_book[];
    direct:{[t;m;n] .qf.exec.bench_measure[n;t;m;::]}[t;m] each .qpipe.transform.exec_benchmark.book_names;
    got:{[p;n;id] first exec val from p where benchmark=n, trade_id~\:id}[p]'[.qpipe.transform.exec_benchmark.book_names;5#enlist "f1"];
    .qt.support.assertApprox[got;direct@\:0;1e-12;"the buy's values are the dispatcher's"];
    got2:{[p;n;id] first exec val from p where benchmark=n, trade_id~\:id}[p]'[.qpipe.transform.exec_benchmark.book_names;5#enlist "f2"];
    .qt.support.assertApprox[got2;direct@\:1;1e-12;"and so are the sell's"]};

.qt.qpipe.job.exec_benchmark_fills.test_the_transforms_declared_examples_hold:{[tc]
    .qunit.assertTrue[all (.qetl.transform.verify `exec_benchmark_fills)`passed;"the declared examples hold, and empty in gives empty out"]};

.qt.qpipe.job.exec_benchmark_fills.test_the_examples_expected_rows_are_the_dispatchers:{[tc]
    e:.qpipe.job.exec_benchmark_fills.example_expected[];
    .qunit.assertEquals[(asc distinct e`benchmark;distinct e`level;distinct e`judged);(asc .qpipe.transform.exec_benchmark.book_names;enlist `fill;enlist `market);"a fill's market benchmarks, judged at market: the live job knows no order"]};
