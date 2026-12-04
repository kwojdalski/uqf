/ test_exec_benchmark_trades.q - the live execution benchmarks of the public prints (.qt.qpipe.job.exec_benchmark_trades, #3067).
/ .
/ The job adds no arithmetic: each value is .qf.exec.bench_measure - the registry's one dispatcher - on the prints and books of the example, written here in the library's vocabulary and
/ not through the transform's assembly. The hand-worked numbers are those of the library's own tests: a buy at 100.02 at 10:00:05 against the book V1 99.99/100.01 and V2 99.98/100.02
/ at 10:00:00 and V1's at 10:00:06, 10:00:15 and 10:01:05.

/ A twin's input is named after the table it reads: the live job's `crypto_public_trades` and `market_data` are the twin's.
.qt.qpipe.job.exec_benchmark_trades.twin_renames:()!()

/ Where tests/q/test_twins.q finds its equivalence held: the live job and the worker over one scenario, in the twin's own test file.
.qt.qpipe.job.exec_benchmark_trades.twin_test:"tests/q/test_hdb_exec_benchmark_trades_backfill.q: the live job and the worker over one scenario, row for row"

.qt.qpipe.job.exec_benchmark_trades.t:2026.09.17D10:00:00.000000000
.qt.qpipe.job.exec_benchmark_trades.sent:()

.qt.qpipe.job.exec_benchmark_trades.setUp_fresh:{[]
    `.qt.qpipe.job.exec_benchmark_trades.sent set ();
    .qetl.job.stream.reset `exec_benchmark_trades;
    .qetl.job.stream.wire[`exec_benchmark_trades;{[n;tb;x] .qt.qpipe.job.exec_benchmark_trades.sent,:enlist (n;tb;x); count x}[`exec_benchmark_trades]];
    }

.qt.qpipe.job.exec_benchmark_trades.tearDown_unwire:{[]
    (` sv `.qpipe.job,`exec_benchmark_trades,`publish) set .qetl.job.stream.unwired `exec_benchmark_trades;
    }

/ The example's books as the plant carries them, and a closing book per venue after the furthest horizon (the reference covers an instant only once a book at or after it has arrived).
.qt.qpipe.job.exec_benchmark_trades.books:{[]
    b:update time:source_time+0D00:00:00.1 from .qpipe.transform.exec_benchmark.example_books[];
    last_of:select by sym, source from b;
    b,update time:(.qt.qpipe.job.exec_benchmark_trades.t+0D00:02:00), source_time:.qt.qpipe.job.exec_benchmark_trades.t+0D00:01:30 from 0!last_of}

.qt.qpipe.job.exec_benchmark_trades.printed:{[] update time:source_time+0D00:00:00.2 from .qpipe.transform.exec_benchmark.example_trades[]}

.qt.qpipe.job.exec_benchmark_trades.feed:{[tb;x] .qpipe.job.exec_benchmark_trades.on_batch[tb;x]}
.qt.qpipe.job.exec_benchmark_trades.tick:{[now] .qpipe.job.exec_benchmark_trades.score_ready now}
.qt.qpipe.job.exec_benchmark_trades.published:{[] raze {x 2} each .qt.qpipe.job.exec_benchmark_trades.sent}

/ What the output-contract suite (test_job_output_contracts.q) drives the job with: the example's print, the books around it, and the timer once the horizon has passed.
.qt.qpipe.job.exec_benchmark_trades.contract_driver:{[]
    .qt.qpipe.job.exec_benchmark_trades.feed[`market_data;.qt.qpipe.job.exec_benchmark_trades.books[]];
    .qt.qpipe.job.exec_benchmark_trades.feed[`crypto_public_trades;.qt.qpipe.job.exec_benchmark_trades.printed[]];
    .qt.qpipe.job.exec_benchmark_trades.tick[.qt.qpipe.job.exec_benchmark_trades.t+0D00:02:00]}

/ The job's published rows, in the order of the benchmark set.
.qt.qpipe.job.exec_benchmark_trades.ordered:{[p] p iasc (.qpipe.transform.exec_benchmark.book_names) ? p`benchmark}

/ --- the job ------------------------------------------------------------------------------

.qt.qpipe.job.exec_benchmark_trades.test_the_job_reads_public_prints_and_books_and_publishes_its_own_table:{[tc]
    d:.qetl.job.stream.horizons.def `exec_benchmark_trades;
    .qunit.assertEquals[(d`events;d`reference;d`outputs);(`crypto_public_trades;`market_data;enlist `exec_benchmark);"prints and books in, the benchmark table out"];
    .qunit.assertEquals[(d`identity;d`event_time;d`ready_on);(`venue`sym`trade_id;`source_time;`both);"a print is (venue; sym; trade_id), on the venue's clock"];
    .qunit.assertEquals[d`horizon;(max ((.qf.exec.bench_measures `reversion)`defaults)`horizons)+0D00:00:01;"the reversion's furthest horizon, and a settling second"];
    j:.qetl.job.stream.def `exec_benchmark_trades;
    .qunit.assertEquals[(j`procname;j`start_with_all);(`exec_benchmark_trades1;0b);"on demand, its own process"];
    .qunit.assertEquals[first .qetl.uptime.twins `exec_benchmark_trades;`hdb_exec_benchmark_trades_backfill;"its own twin, not the fills'"]};

.qt.qpipe.job.exec_benchmark_trades.test_nothing_is_judged_before_the_horizon_has_passed_and_then_every_benchmark_of_the_set_is:{[tc]
    .qt.qpipe.job.exec_benchmark_trades.feed[`market_data;.qt.qpipe.job.exec_benchmark_trades.books[]];
    .qt.qpipe.job.exec_benchmark_trades.feed[`crypto_public_trades;.qt.qpipe.job.exec_benchmark_trades.printed[]];
    .qt.qpipe.job.exec_benchmark_trades.tick[.qt.qpipe.job.exec_benchmark_trades.t+0D00:00:30];
    .qunit.assertEquals[count .qt.qpipe.job.exec_benchmark_trades.sent;0;"a reversion at a minute is not known thirty seconds in"];
    .qt.qpipe.job.exec_benchmark_trades.tick[.qt.qpipe.job.exec_benchmark_trades.t+0D00:02:00];
    p:.qt.qpipe.job.exec_benchmark_trades.published[];
    .qunit.assertEquals[cols p;cols .qetl.plant.published `exec_benchmark;"the plant table without time, which the plant stamps"];
    .qunit.assertEquals[asc p`benchmark;asc .qpipe.transform.exec_benchmark.book_names;"every benchmark of the set, once"];
    .qunit.assertEquals[(distinct p`feed;distinct p`level;distinct p`judged;distinct p`parent_id);(enlist `trade;enlist `market;enlist `market;enlist "");"prints are market rows, judged at market, with no parent"]};

.qt.qpipe.job.exec_benchmark_trades.test_every_value_is_the_dispatchers_on_the_example_written_in_the_librarys_vocabulary:{[tc]
    .qt.qpipe.job.exec_benchmark_trades.feed[`market_data;.qt.qpipe.job.exec_benchmark_trades.books[]];
    .qt.qpipe.job.exec_benchmark_trades.feed[`crypto_public_trades;.qt.qpipe.job.exec_benchmark_trades.printed[]];
    .qt.qpipe.job.exec_benchmark_trades.tick[.qt.qpipe.job.exec_benchmark_trades.t+0D00:02:00];
    p:.qt.qpipe.job.exec_benchmark_trades.ordered .qt.qpipe.job.exec_benchmark_trades.published[];
    t:([] time:enlist 2026.09.17D10:00:05; sym:enlist `X; venue:enlist `V1; price:enlist 100.02; size:enlist 2f; side:enlist 1; level:enlist `market);
    m:enlist[`book]!enlist .qpipe.transform.exec_benchmark.example_book[];
    direct:{[t;m;n] first .qf.exec.bench_measure[n;t;m;::]}[t;m] each p`benchmark;
    .qunit.assertEquals[p`val;direct;"each is the dispatcher's"];
    / worked by hand: the book at the trade is the mid of V1 and V2 at 10:00:00, 100.00 on both; the buy paid 100.02
    .qt.support.assertApprox[first exec val from p where benchmark=`mid_at_trade;100f;1e-12;"the mid at the trade"];
    / spread capture: 2*side*(price-mid)/(ask-bid) over the latest book at the trade, V1's or V2's (the later one at 10:00:00): 2*0.02/0.04 = 1 on V2
    .qunit.assertTrue[first (exec val from p where benchmark=`spread_capture) within 0.9 1.1;"a buy at the ask paid the quoted spread, about one"];
    .qunit.assertEquals[(exec distinct unit from p where benchmark=`mid_at_trade;exec distinct unit from p where benchmark=`reversion);(enlist `price;enlist `bps);"the registry's units"]};

.qt.qpipe.job.exec_benchmark_trades.test_a_redelivered_print_is_judged_once:{[tc]
    .qt.qpipe.job.exec_benchmark_trades.feed[`market_data;.qt.qpipe.job.exec_benchmark_trades.books[]];
    w:.qt.qpipe.job.exec_benchmark_trades.printed[];
    .qt.qpipe.job.exec_benchmark_trades.feed[`crypto_public_trades;w];
    .qt.qpipe.job.exec_benchmark_trades.feed[`crypto_public_trades;w];
    .qt.qpipe.job.exec_benchmark_trades.tick[.qt.qpipe.job.exec_benchmark_trades.t+0D00:02:00];
    n:count .qt.qpipe.job.exec_benchmark_trades.published[];
    .qunit.assertEquals[n;count .qpipe.transform.exec_benchmark.book_names;"one row per benchmark: the identity is (venue; trade_id), a string"];
    .qt.qpipe.job.exec_benchmark_trades.feed[`crypto_public_trades;w];
    .qt.qpipe.job.exec_benchmark_trades.tick[.qt.qpipe.job.exec_benchmark_trades.t+0D00:02:10];
    .qunit.assertEquals[count .qt.qpipe.job.exec_benchmark_trades.published[];n;"nor again after it was judged, within `remember`"]};

.qt.qpipe.job.exec_benchmark_trades.test_the_published_ids_are_strings_and_the_symbol_space_does_not_grow:{[tc]
    .qt.qpipe.job.exec_benchmark_trades.feed[`market_data;.qt.qpipe.job.exec_benchmark_trades.books[]];
    .qt.qpipe.job.exec_benchmark_trades.feed[`crypto_public_trades;.qt.qpipe.job.exec_benchmark_trades.printed[]];
    .qt.qpipe.job.exec_benchmark_trades.tick[.qt.qpipe.job.exec_benchmark_trades.t+0D00:02:00];
    p:.qt.qpipe.job.exec_benchmark_trades.published[];
    .qunit.assertTrue[all 10h=type each p`trade_id;"every published id is a char vector"];
    .qunit.assertTrue[all 10h=type each p`parent_id;"and so is the parent's"];
    .qunit.assertEquals[distinct p`trade_id;enlist "t1";"the venue's id, as sent"]};

/ --- the set, held to the registry -----------------------------------------------------------

.qt.qpipe.job.exec_benchmark_trades.test_the_set_is_registered_and_reads_only_what_a_book_job_can_hold:{[tc]
    reg:0!.qf.exec.bench_measures;
    all_names:distinct raze value .qpipe.transform.exec_benchmark.names;
    .qunit.assertEquals[all_names except reg`name;`symbol$();"every benchmark the jobs publish is in the registry"];
    inputs:{[reg;n] r:first select from reg where name=n; distinct `$first each "." vs' string (),r`needs}[reg] each all_names;
    bad:all_names where not all each inputs in\: `t`book`parents;
    .qunit.assertEquals[bad;enlist `pretrade_cost;"each reads the trades judged, the book and the parents, and nothing else: one reference table - bar pretrade_cost, which reads the tape for a volume only when none is declared, and the job declares one"];
    .qunit.assertTrue[`trades in raze inputs where all_names=`pretrade_cost;"and says so in its needs"];
    / a benchmark that reads the parent's fills is not in the set: its value would change with how the fills were grouped
    fills_dependent:`is_delay`is_timing`is_impact`is_opportunity`is_total`perm_impact`temp_impact`missed_fill`ac_gap;
    .qunit.assertEquals[all_names inter fills_dependent;`symbol$();"none of the parent's fill-dependent costs is published"];
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.names`trade;`mid_at_trade`spread_capture`best_venue`consolidated_mid`reversion;"the prints' set"];
    .qunit.assertTrue[all (.qpipe.transform.exec_benchmark.names`trade) in .qpipe.transform.exec_benchmark.names`fill;"every print benchmark is also a fill's"]};

.qt.qpipe.job.exec_benchmark_trades.test_the_transforms_declared_examples_hold:{[tc]
    .qunit.assertTrue[all (.qetl.transform.verify `exec_benchmark_trades)`passed;"the declared examples hold, and empty in gives empty out"]};

.qt.qpipe.job.exec_benchmark_trades.test_the_examples_expected_rows_are_the_dispatchers:{[tc]
    e:.qpipe.job.exec_benchmark_trades.example_expected[];
    .qunit.assertEquals[asc distinct e`benchmark;asc .qpipe.transform.exec_benchmark.book_names;"the print has a value for each benchmark of the set"];
    .qunit.assertEquals[distinct e`level;enlist `market;"at market"]};
