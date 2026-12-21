/ test_stream_job_inputs.q - what the streaming jobs do with an input that is not usable (.qt.qetl.job.stream.inputs, #3263).
/ .
/ A streaming batch is not delivered again, so a job that throws on one bad row loses the whole batch, and a job
/ that applies a row it should not have carries the damage in its state for good. These cases hold posbook,
/ fx_positions, vectorize, market_data and cross to dropping what they cannot use and keeping the rest.

/ Every (job; table; rows) a job published since the last ready.
.qt.qetl.job.stream.inputs.sent:()

/ Reset the jobs and wire each to a recorder.
.qt.qetl.job.stream.inputs.ready:{[]
    `.qt.qetl.job.stream.inputs.sent set ();
    .qetl.job.stream.reset each `posbook`fx_positions`vectorize`cross;
    {[j] .qetl.job.stream.wire[j;{[j;t;x] .qt.qetl.job.stream.inputs.sent,:enlist (j;t;x); count x}[j]]} each `posbook`fx_positions`vectorize;
    }

/ The rows published onto table t.
.qt.qetl.job.stream.inputs.rows:{[t]
    s:.qt.qetl.job.stream.inputs.sent;
    s:s where t=s[;1];
    $[count s; raze s[;2]; ()]}

.qt.qetl.job.stream.inputs.afterNamespace_restore:{[] .qetl.job.stream.reset each `posbook`fx_positions`vectorize`cross;}

.qt.qetl.job.stream.inputs.t0:2026.09.17D10:00:00

/ Executions rows as the plant delivers them, one per price.
.qt.qetl.job.stream.inputs.fills:{[prices;sizes]
    n:count prices;
    ([] time:.qt.qetl.job.stream.inputs.t0+0D00:00:01*til n; source_time:.qt.qetl.job.stream.inputs.t0+0D00:00:01*til n;
        sym:n#`EURUSD; venue:n#`fx; side:n#1; size:sizes; price:prices; fee:n#0f; fee_ccy:n#`;
        fill_id:string til n; book:n#`london; product:n#`spot; clock:n#`venue)}

/ Run f with the transform channel's warnings recorded, and return them.
.qt.qetl.job.stream.inputs.warned:{[f]
    saved:.qetl.log.ch.warn;
    `.qt.qetl.job.stream.inputs.lines set ();
    `.qetl.log.ch.warn set {[c;m;fields] .qt.qetl.job.stream.inputs.lines,:enlist (c;m;fields);};
    r:@[f;::;{x}];
    `.qetl.log.ch.warn set saved;
    if[10h=type r; 'r];
    .qt.qetl.job.stream.inputs.lines}

/ --- posbook -----------------------------------------------------------------

/ ETLINST-1: an infinite, zero or negative price, or a zero size, was applied - one
/ infinite price made the carried book's P&L -0w for good.
.qt.qetl.job.stream.inputs.test_posbook_drops_a_fill_whose_price_or_size_is_not_positive_and_finite:{[t]
    .qt.qetl.job.stream.inputs.ready[];
    b:.qt.qetl.job.stream.inputs.fills[1.1 0w -1.1 0 1.1;1e6 1e6 1e6 1e6 0];
    w:.qt.qetl.job.stream.inputs.warned {[b;u] .qpipe.job.posbook.on_batch[`executions;b]}[b];
    .qunit.assertEquals[exec qty from 0!.qpipe.job.posbook.book;enlist 1e6;"only the good fill is in the book"];
    .qunit.assertEquals[count .qt.qetl.job.stream.inputs.rows `position;1;"and only its row is published"];
    .qunit.assertEquals[(last w)[2]`fills;4j;"the four that are not fills are counted out loud"];
    .qunit.assertFalse[exec any 0w=abs (avg_price,realized_pnl) from 0!.qpipe.job.posbook.book;"nothing infinite is carried"]};

/ ETLINST-13: a batch whose every fill is dropped published an empty position batch.
.qt.qetl.job.stream.inputs.test_posbook_publishes_nothing_when_every_fill_is_dropped:{[t]
    .qt.qetl.job.stream.inputs.ready[];
    .qt.qetl.job.stream.inputs.warned {.qpipe.job.posbook.on_batch[`executions;.qt.qetl.job.stream.inputs.fills[enlist 0w;enlist 1e6]]};
    .qunit.assertEquals[count .qt.qetl.job.stream.inputs.sent;0;"no publication at all, not an empty one"]};

/ --- fx_positions ------------------------------------------------------------

/ ETLINST-1: the desk book netted an infinite price into quote_qty for good.
.qt.qetl.job.stream.inputs.test_fx_positions_drops_a_fill_whose_price_or_size_is_not_positive_and_finite:{[t]
    .qt.qetl.job.stream.inputs.ready[];
    b:.qt.qetl.job.stream.inputs.fills[1.1 0w -1.1 0 1.1;1e6 1e6 1e6 1e6 0];
    .qt.qetl.job.stream.inputs.warned {[b;u] .qpipe.job.fx_positions.on_batch[`executions;b]}[b];
    p:0!.qpipe.job.fx_positions.positions;
    .qunit.assertEquals[(p`base_qty;p`quote_qty;p`fill_count);(enlist 1e6;enlist -1.1e6;enlist 1);"only the good fill is netted"]};

/ ETLINST-5: a limit on a metric the book does not measure policed nothing.
.qt.qetl.job.stream.inputs.test_load_limits_refuses_a_metric_the_book_does_not_measure:{[t]
    lim:([] sym:`EURUSD`GBPUSD; metric:`base_qty`base_qtty; cap:2#1e6; severity:2#`hard);
    .qunit.assertThrows[.qpipe.job.fx_positions.load_limits;lim;
        "load_limits: base_qtty is not a metric this book measures - the metrics are base_qty, quote_qty";"a typo is refused by name"];
    .qunit.assertEquals[count .qpipe.job.fx_positions.limits;0;"and nothing of the file is loaded"]};

.qt.qetl.job.stream.inputs.test_load_limits_refuses_a_null_severity:{[t]
    lim:([] sym:`EURUSD`GBPUSD; metric:2#`base_qty; cap:2#1e6; severity:`hard`);
    .qunit.assertThrows[.qpipe.job.fx_positions.load_limits;lim;
        "load_limits: severity is null on some limit - name one, or leave the column out to mean hard";"a null severity is refused"];
    .qunit.assertEquals[.qpipe.job.fx_positions.load_limits delete severity from lim;2;"leaving the column out is how to mean hard"];
    .qpipe.job.fx_positions.limits:0#.qpipe.job.fx_positions.limits};

/ --- vectorize ---------------------------------------------------------------

/ ETLINST-13: an empty wide_orderbook batch was published as an empty mkt_orderbook batch.
.qt.qetl.job.stream.inputs.test_vectorize_publishes_nothing_for_an_empty_batch:{[t]
    .qt.qetl.job.stream.inputs.ready[];
    .qpipe.job.vectorize.on_batch[`wide_orderbook;0#.qetl.plant.shape `wide_orderbook];
    .qunit.assertEquals[count .qt.qetl.job.stream.inputs.sent;0;"nothing is published"]};

/ A live schema change widens wide_orderbook at the plant before this job restarts: the batch it is handed carries a column its
/ transform does not declare, and the transform's input check refuses extra columns. The job selects the columns it declared.
.qt.qetl.job.stream.inputs.test_vectorize_ignores_a_column_the_plant_added_after_the_job_loaded:{[t]
    .qt.qetl.job.stream.inputs.ready[];
    wide:update venue:`x from 1#.qetl.plant.shape `wide_orderbook;
    .qunit.assertEquals[count cols wide;1+count cols .qetl.plant.shape `wide_orderbook;"the batch is one column wider than the declaration"];
    .qunit.assertTrue[@[{.qpipe.job.vectorize.on_batch[`wide_orderbook;x]; 1b};wide;{0b}];"and the job takes it"]};

/ --- market_data -------------------------------------------------------------

/ ETLINST-7: a book of a market with no pricing rule was published, and posbook and
/ last_value then threw on the whole batch, its good books included.
.qt.qetl.job.stream.inputs.test_market_data_withholds_a_market_with_no_pricing_rule:{[t]
    t0:.qt.qetl.job.stream.inputs.t0;
    md:.qetl.plant.with_flat ([] sym:`EURUSD`US10Y; venue:`LP_A`BROKER; market:`fx`rates; source_time:2#t0;
        bid_prices:(enlist 1.1;enlist 98.5); bid_sizes:2#enlist enlist 1e6; ask_prices:(enlist 1.1002;enlist 98.6); ask_sizes:2#enlist enlist 1e6; clock:2#`receipt);
    f:.qpipe.job.market_data.check md;
    .qunit.assertEquals[exec check from f;enlist `unpriced_market;"one failure"];
    .qunit.assertEquals[exec row from f;enlist 1;"the rates book, not the fx one"];
    .qunit.assertEquals[first exec detail from f;"market rates has no pricing rule in .qf.mkt.price_rules";"naming the market"]};

/ --- cross -------------------------------------------------------------------

/ A one-level fx_orderbook row.
.qt.qetl.job.stream.inputs.quote:{[ts;s;bid;ask]
    ([] time:enlist ts; sym:enlist s; bid_prices:enlist enlist bid; bid_sizes:enlist enlist 5e6; ask_prices:enlist enlist ask; ask_sizes:enlist enlist 5e6)}

/ GROWTH-1: every reprice read the whole growing mirror. It reads the newest quote of
/ each sym, which take keeps whatever order the quotes arrive in.
.qt.qetl.job.stream.inputs.test_cross_reprices_from_the_newest_quote_of_each_sym:{[t]
    .qt.qetl.job.stream.inputs.ready[];
    q:.qt.qetl.job.stream.inputs.quote;
    t0:.qt.qetl.job.stream.inputs.t0;
    .qpipe.job.cross.take (q[t0+0D00:00:01;`GBPUSD;1.4;1.4002]),(q[t0;`USDJPY;150f;150.02]),q[t0;`GBPUSD;1.3;1.3002];
    .qpipe.job.cross.take q[t0+0D00:00:02;`USDJPY;151f;151.02];
    held:.qpipe.job.cross.latest;
    .qunit.assertEquals[exec sym!time from held;`GBPUSD`USDJPY!(t0+0D00:00:01;t0+0D00:00:02);"the newest quote of each sym, a late one not taken over it"];
    .qunit.assertEquals[cols held;cols .qpipe.job.cross.fx_orderbook_in;"in fx_orderbook's shape"];
    out:.qpipe.job.cross.reprice t0+0D00:00:05;
    .qunit.assertEquals[out`bid;enlist 1.4*151f;"priced from those quotes"]};
