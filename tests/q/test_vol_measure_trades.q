/ test_vol_measure_trades.q - the live volatility measures of the trade feed (.qt.qpipe.job.vol_measure_trades, #3064).
/ .
/ The sibling of test_vol_measure.q, for the measures that read public trades. The job adds no arithmetic: each value is
/ .qf.mkt.vol_measure on the trades' window.

/ A twin's input is named after the table it reads: the live job's `trades` is the twin's `crypto_public_trades`.
.qt.qpipe.job.vol_measure_trades.twin_renames:enlist[`trades]!enlist `crypto_public_trades

/ Why tests/q/test_replay_equivalence.q does not script it: see test_vol_measure.q - the same kind, the same absence of a time rule of its own.
/ Where tests/q/test_twins.q finds its equivalence held: the live job and the worker over one hour, in the twin's own test file.
.qt.qpipe.job.vol_measure_trades.twin_test:"tests/q/test_hdb_vol_measure_trades_backfill.q: the live job and the worker over one hour, row for row"

.qt.qpipe.job.vol_measure_trades.replay_excluded:"a rolling job: its replay rules are the rolling kind's, scripted there through order_quality; it adds no time rule of its own"

/ n trades of one sym on one venue, a second apart from 10:00:00, the price walking the library tests' steps.
.qt.qpipe.job.vol_measure_trades.trades:{[sym;venue;n]
    ([] source_time:2026.09.17D10:00:00.000000000+1000000000*til n; venue:n#venue; sym:n#sym; side:n#1 -1;
        price:100f+0.25f*n#0 1 2 1 0 -1 0 1 3 2; size:n#1f; trade_id:string til n)}

/ What the job published at as_of for these trades, its clock moved and put back, its publication captured.
.qt.qpipe.job.vol_measure_trades.published:{[rows;as_of]
    `.qt.qpipe.job.vol_measure_trades.got set ();
    `.qt.qpipe.job.vol_measure_trades.saved set .qpipe.job.vol_measure_trades.now;
    .qetl.job.stream.reset `vol_measure_trades;
    `.qpipe.job.vol_measure_trades.now set {[] .qt.qpipe.job.vol_measure_trades.clock};
    `.qt.qpipe.job.vol_measure_trades.clock set as_of;
    .qetl.job.stream.wire[`vol_measure_trades;{[t;x] .qt.qpipe.job.vol_measure_trades.got,:enlist x; count x}];
    if[count rows; .qpipe.job.vol_measure_trades.on_batch[`crypto_public_trades;update time:source_time from rows]];
    .qpipe.job.vol_measure_trades.evaluate as_of;
    out:$[count .qt.qpipe.job.vol_measure_trades.got; raze .qt.qpipe.job.vol_measure_trades.got; 0#.qetl.plant.published `vol_measure];
    `.qpipe.job.vol_measure_trades.now set .qt.qpipe.job.vol_measure_trades.saved;
    .qetl.job.stream.reset `vol_measure_trades;
    out}

/ What tests/q/test_job_output_contracts.q drives: trades in, a grid point evaluated, and what the job publishes is held to the plant's vol_measure.
.qt.qpipe.job.vol_measure_trades.contract_driver:{[]
    saved:.qpipe.job.vol_measure_trades.now;
    .qetl.job.stream.reset `vol_measure_trades;
    `.qpipe.job.vol_measure_trades.now set {[] 2026.09.17D10:01:00};
    rows:.qt.qpipe.job.vol_measure_trades.trades[`X;`V1;40];
    .qpipe.job.vol_measure_trades.on_batch[`crypto_public_trades;update time:source_time from rows];
    .qpipe.job.vol_measure_trades.evaluate 2026.09.17D10:01:00;
    `.qpipe.job.vol_measure_trades.now set saved;
    .qetl.job.stream.reset `vol_measure_trades}

.qt.qpipe.job.vol_measure_trades.afterNamespace_restore:{[]
    `.qpipe.transform.vol_measure.buckets set (`symbol$())!`float$();
    }

.qt.qpipe.job.vol_measure_trades.test_the_job_is_a_rolling_job_over_the_public_trades_that_is_on_demand:{[t]
    d:.qetl.job.stream.rolling.def `vol_measure_trades;
    .qunit.assertEquals[(d`events;d`outputs;d`transform);(`crypto_public_trades;enlist `vol_measure;`vol_measure_trades);"trades in, vol_measure out"];
    .qunit.assertEquals[(d`windows;d`period);(0D00:00:30 0D00:05:00 0D01:00:00;0D00:00:30);"the book feed's windows and grid"];
    j:.qetl.job.stream.def `vol_measure_trades;
    .qunit.assertEquals[(j`procname;j`start_with_all);(`vol_measure_trades1;0b);"on demand"];
    .qunit.assertEquals[first .qetl.uptime.twins `vol_measure_trades;`hdb_vol_measure_trades_backfill;"its own twin, not the books'"]};

.qt.qpipe.job.vol_measure_trades.test_every_value_is_the_librarys_through_the_dispatcher_on_the_trades_window:{[t]
    rows:.qt.qpipe.job.vol_measure_trades.trades[`X;`V1;40];
    out:.qt.qpipe.job.vol_measure_trades.published[rows;2026.09.17D10:01:00];
    five:select from out where window=0D00:05;
    .qunit.assertEquals[asc five`measure;asc `trade_rate`kyle_lambda;"the trade measures with a value: no roll_spread (the walk has no negative autocovariance), no volume_rv (no declared bucket), no amihud (39 seconds are one 1-minute bar, and a close-to-close return needs two, #3200)"];
    .qunit.assertEquals[(distinct five`feed;distinct five`venue;distinct five`model_id);(enlist `trade;enlist `V1;enlist `);"from the trade feed, per venue, no model"];
    w:([] time:rows`source_time; price:rows`price; size:rows`size; side:rows`side);
    direct:{[w;n] .qf.mkt.vol_measure[n;w;::]}[w] each five`measure;
    .qunit.assertEquals[five`val;direct;"each is the dispatcher's"];
    / worked by hand: 40 trades over 39 seconds, 39 gaps (#3154)
    .qt.support.assertApprox[exec val from five where measure=`trade_rate;enlist 39f%39f;1e-12;"trades per second of the span"]};

.qt.qpipe.job.vol_measure_trades.test_volume_rv_is_published_for_the_syms_with_a_declared_bucket:{[t]
    rows:.qt.qpipe.job.vol_measure_trades.trades[`X;`V1;40];
    `.qpipe.transform.vol_measure.buckets set enlist[`X]!enlist 2f;
    out:.qt.qpipe.job.vol_measure_trades.published[rows;2026.09.17D10:01:00];
    w:([] time:rows`source_time; price:rows`price; size:rows`size; side:rows`side);
    .qt.support.assertApprox[exec val from out where window=0D00:05, measure=`volume_rv;enlist .qf.mkt.vol_measure[`volume_rv;w;enlist[`bucket]!enlist 2f];1e-12;"in the library's own volume clock"]};

.qt.qpipe.job.vol_measure_trades.test_a_venue_is_a_key_and_the_transforms_example_holds:{[t]
    a:.qt.qpipe.job.vol_measure_trades.trades[`X;`V1;40];
    b:.qt.qpipe.job.vol_measure_trades.trades[`X;`V2;40];
    out:.qt.qpipe.job.vol_measure_trades.published[a,b;2026.09.17D10:01:00];
    .qunit.assertEquals[asc distinct out`venue;`V1`V2;"each venue on its own"];
    .qunit.assertTrue[all (.qetl.transform.verify `vol_measure_trades)`passed;"the declared examples hold, and empty in gives empty out"]};

/ The declared example's two halves, called rather than read from the declaration: the trade transform on the example's trades is its rows.
.qt.qpipe.job.vol_measure_trades.test_the_trade_transform_on_the_example_trades_is_the_example:{[t]
    want:.qpipe.job.vol_measure_trades.example_expected[];
    .qunit.assertTrue[0<count want;"the example has rows"];
    .qunit.assertEquals[.qpipe.transform.vol_measure.trade_stats .qpipe.job.vol_measure_trades.example_rows[];want;"the transform gives them"]};

/ A venue numbers its prints per symbol (#3312): a second symbol on the same venue
/ whose ids start from the same number is its own trades, not a redelivery.
.qt.qpipe.job.vol_measure_trades.test_a_same_id_print_of_another_sym_is_kept:{[t]
    r:.qpipe.job.vol_measure_trades.example_rows[];
    y:update sym:`$"ZZZ-USDT", price:price*2 from r;
    .qunit.assertEquals[asc exec distinct sym from .qpipe.transform.vol_measure.trade_stats r,y;asc distinct (r`sym),y`sym;"both symbols are measured"];
    .qunit.assertEquals[count .qpipe.transform.vol_measure.trade_stats r,y;2*count .qpipe.transform.vol_measure.trade_stats r;"each in full"]};

/ A print delivered twice - one (venue; sym; trade_id) - counts once (#3199): before, the
/ trade rate doubled and the impact measures halved.
.qt.qpipe.job.vol_measure_trades.test_a_redelivered_print_counts_once:{[t]
    r:.qpipe.job.vol_measure_trades.example_rows[];
    once:.qpipe.transform.vol_measure.trade_stats r;
    .qunit.assertEquals[.qpipe.transform.vol_measure.trade_stats r,r;once;"the window's measures are those of the trades delivered once"];
    anon:update trade_id:(count r)#enlist "" from r;
    .qunit.assertFalse[(.qpipe.transform.vol_measure.trade_stats anon,anon)~once;"prints without an id are never repeats"]};
