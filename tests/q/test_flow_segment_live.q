/ test_flow_segment_live.q - the flow_segment_live streaming job and the assignment it runs on (.qt.qpipe.job.flow_segment_live, #3045).
/ .
/ WHAT IS HELD HERE, each as a reference value or an identity rather than "it ran":
/   a partial curve is assigned on the coordinates it has, and the distance, margin and confidence are the hand-worked ones;
/   a trade's segment is published when it is first known and again each time a later horizon changes it, and a horizon that changes nothing
/     publishes nothing; the curve's completion is one more row;
/   nothing is published before a trade's first priced horizon, or before a model exists;
/   once every horizon is in, a live row is the batch row for the same model and trades, down to the distance, however the horizons were delivered;
/   a model stored while the job runs is used from the next look, and every row names its model and its configuration;
/   what the job holds is bounded: a completed trade is evicted, an unfinished one expires, the oldest go past the cap, and the volatility sample
/     and the remembered identities are capped.
/ .
/ THE HAND MODEL. Four horizons (1s, 5s, 30s, 2m), two segments, centroids at the origin of the curve and at (3, 8, 16, 24), every other
/ coordinate (size and side) at the test trade's own, so a trade's distance is its curve's alone, unstandardised (mean 0, scale 1, weight 1) and
/ with the volatility 1 (the curve feature is declared with no shrinkage, and one trade has no spread, so the market's 1 stands): the trade's curve
/ is its markouts in bps.

.qt.qpipe.job.flow_segment_live.dir:"build/test-status-flow-segment-live"

.qt.qpipe.job.flow_segment_live.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.flow_segment_live.dir];
    system"mkdir -p ",.qt.qpipe.job.flow_segment_live.dir;
    `.qt.qpipe.job.flow_segment_live.saved set `now`segmentation`expire_after`remember`max_open`max_done`vol_keep`refresh_every`book_keep`book_cap`books`drift_every`drift_cap`drift_thresholds`drift_rows`lost`closed_end!(
        .qpipe.job.flow_segment_live.now;.qpipe.job.flow_segment_live.segmentation;.qpipe.job.flow_segment_live.expire_after;
        .qpipe.job.flow_segment_live.remember;.qpipe.job.flow_segment_live.max_open;.qpipe.job.flow_segment_live.max_done;
        .qpipe.job.flow_segment_live.vol_keep;.qpipe.job.flow_segment_live.refresh_every;.qpipe.job.flow_segment_live.book_keep;
        .qpipe.job.flow_segment_live.book_cap;.qpipe.job.flow_segment_live.books;
        .qpipe.job.flow_segment_live.drift_every;.qpipe.job.flow_segment_live.drift_cap;.qpipe.job.flow_segment_live.drift_thresholds;.qpipe.job.flow_segment_live.drift_rows;
        .qpipe.job.flow_segment_live.lost;.qpipe.job.flow_segment_live.closed_end);
    }

.qt.qpipe.job.flow_segment_live.setUp_fresh:{[]
    .qt.support.reset_snapshots[];
    .qetl.segment.fitted:(`symbol$())!();
    .qt.qetl.job.stream.reset[];
    {[k] (` sv `.qpipe.job.flow_segment_live,k) set .qt.qpipe.job.flow_segment_live.saved k} each key .qt.qpipe.job.flow_segment_live.saved;
    .qetl.segment.define[`eg_live;`entity`features`window`model`label`input!(
        `trade;
        (`name`params!(`markout_curve;enlist[`vol_shrink]!enlist 0f);`size;`aggressor);
        `single;
        `name`params!(`kmeans;`k`seed!(2;7));
        `name`params!(`named;enlist[`names]!enlist `a`b);
        `crypto_trade_markout)];
    `.qpipe.job.flow_segment_live.segmentation set `eg_live;
    `.qt.qpipe.job.flow_segment_live.clock set 2026.09.17D12:00:00;
    `.qpipe.job.flow_segment_live.now set {[] .qt.qpipe.job.flow_segment_live.clock};
    }

.qt.qpipe.job.flow_segment_live.tearDown_forget:{[]
    keep:(key .qetl.segment.segmentations) except `eg_live;
    .qetl.segment.segmentations:keep#.qetl.segment.segmentations;
    {[k] (` sv `.qpipe.job.flow_segment_live,k) set .qt.qpipe.job.flow_segment_live.saved k} each key .qt.qpipe.job.flow_segment_live.saved;
    .qt.qetl.job.stream.reset[];
    }

/ --- builders -----------------------------------------------------------------------------------------------------------------------

.qt.qpipe.job.flow_segment_live.grid:0D00:00:01 0D00:00:05 0D00:00:30 0D00:02:00

/ The test trade's size coordinate: size 1 at price 100.
.qt.qpipe.job.flow_segment_live.size_log:log 100f

.qt.qpipe.job.flow_segment_live.t0:2026.09.17D11:00:00

/ A hand-built model of the eg_live segmentation: the given segments' curve centroids, size and side at the test trade's own.
/ @param cents the curve centroid of each segment: a float per horizon of the grid
/ @param labels the segments' names
/ @param fit_to the end of the window it was fitted on
.qt.qpipe.job.flow_segment_live.model:{[cents;labels;fit_to] .qt.qpipe.job.flow_segment_live.model_on[.qt.qpipe.job.flow_segment_live.grid;cents;labels;fit_to]}

/ The same on a given grid (its first horizons are the test's own).
.qt.qpipe.job.flow_segment_live.model_on:{[grid;cents;labels;fit_to]
    cols_:(.qetl.segment.curve_column each grid),`size_log`aggressor;
    d:count cols_;
    cs:cents,\:(.qt.qpipe.job.flow_segment_live.size_log;1f);
    `config_id`model_name`columns`owner`mean`scale`weights`grid`curve_idx`k`centroids`centroids_raw`labels`fit_to!(
        .qetl.segment.config_id `eg_live;`kmeans;cols_;(count[grid]#`markout_curve),`size`aggressor;d#0f;d#1f;d#1f;grid;til count grid;count cents;cs;cs;labels;fit_to)}

.qt.qpipe.job.flow_segment_live.centroids:(0 0 0 0f;3 8 16 24f)

.qt.qpipe.job.flow_segment_live.model_one:{[]
    .qt.qpipe.job.flow_segment_live.model[.qt.qpipe.job.flow_segment_live.centroids;`a`b;2026.09.16D00:00:00]}

/ The same segments the other way round, fitted on a later window: a trade the first model puts in segment 1 this one puts in segment 0.
.qt.qpipe.job.flow_segment_live.model_two:{[]
    .qt.qpipe.job.flow_segment_live.model[reverse .qt.qpipe.job.flow_segment_live.centroids;`a`b;2026.09.17D00:00:00]}

/ Store a model where a live job finds it.
/ @return its id
.qt.qpipe.job.flow_segment_live.store:{[model]
    .qetl.snapshot.record_as[.qetl.snapshot.id_of[.qetl.segment.model_kind;model];.qetl.segment.model_kind;model;`test;"a model for a test"]}

/ The long markouts of one trade at the given horizons of the grid: its bps there, in the layout crypto_trade_markout publishes (and an
/ execution row at each, which the job does not read).
/ @param id the trade's id
/ @param at the trade's source_time
/ @param hz the horizon positions in the grid
/ @param bps the markout in bps at each
.qt.qpipe.job.flow_segment_live.rows:{[id;at;hz;bps]
    n:count hz;
    total:([] source_time:n#at; venue:n#`a; fill_id:n#enlist (),id; sym:n#`$"BTC-USDT"; side:n#1; size:n#1f; price:n#100f;
        horizon:.qt.qpipe.job.flow_segment_live.grid hz; kind:n#`total; move:100f*bps%10000f);
    total,update kind:`execution from total}

/ Everything the job published, as one table.
.qt.qpipe.job.flow_segment_live.published:{[]
    b:first each exec rows from .qt.qetl.job.stream.published where job=`flow_segment_live, tbl=`flow_segment_live;
    $[count b; raze b; 0#.qetl.plant.published `flow_segment_live]}

/ Everything the job published to flow_segment_drift, as one table.
.qt.qpipe.job.flow_segment_live.drift_published:{[]
    b:first each exec rows from .qt.qetl.job.stream.published where job=`flow_segment_live, tbl=`flow_segment_drift;
    $[count b; raze b; 0#.qetl.plant.published `flow_segment_drift]}

.qt.qpipe.job.flow_segment_live.send:{[rows] .qpipe.job.flow_segment_live.on_batch[`crypto_trade_markout;rows]}

/ --- a partial curve is assigned on the coordinates it has ---------------------------------------------------------------------------

.qt.qpipe.job.flow_segment_live.test_a_partial_curve_is_assigned_on_the_coordinates_it_has:{[t]
    m:.qt.qpipe.job.flow_segment_live.model_one[];
    f:`model_id`model!(`flow_model_hand;m);
    grid:.qt.qpipe.job.flow_segment_live.grid;
    assign:{[f;grid;rows] tr:.qetl.segment.live_trades rows; .qetl.segment.live_assign[`eg_live;f;.qetl.segment.live_frame[grid;tr];1]}[f;grid];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    / one horizon in, 2 bps: to (0,..) the distance is 2, to (3,..) it is 1 - the second is nearer, and the size and side coordinates cost nothing
    r1:assign .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 0;enlist 2f];
    .qunit.assertEquals[r1`segment;enlist 1;"the nearer centroid on the one coordinate it has"];
    .qunit.assertEquals[r1`label;enlist `b;"named by the model"];
    .qt.support.assertApprox[r1`distance;enlist 1f;1e-12;"distance 1"];
    .qt.support.assertApprox[r1`margin;enlist 1f;1e-12;"2 - 1"];
    .qt.support.assertApprox[r1`confidence;enlist 0.5;1e-12;"1 - 1/2"];
    .qunit.assertEquals[(r1`horizons;r1`complete);(enlist 1;enlist 0b);"one horizon, not complete"];
    .qunit.assertEquals[(r1`curve_end;r1`curve_peak;r1`curve_retain);(enlist 2f;enlist 2f;enlist 1f);"the curve of the horizons that are in"];
    / two horizons, 2 then 1: to (0,0) sqrt(4+1), to (3,8) sqrt(1+49)
    r2:assign .qt.qpipe.job.flow_segment_live.rows["x";t0;0 1;2 1f];
    d0:sqrt 5f;
    d1:sqrt 50f;
    .qunit.assertEquals[r2`segment;enlist 0;"the second horizon moves it to the other centroid"];
    .qt.support.assertApprox[r2`distance;enlist d0;1e-12;"sqrt 5"];
    .qt.support.assertApprox[r2`margin;enlist d1-d0;1e-12;"sqrt 50 - sqrt 5"];
    .qt.support.assertApprox[r2`confidence;enlist 1f-d0%d1;1e-12;"1 - sqrt 5 / sqrt 50"];
    .qunit.assertEquals[(r2`curve_end;r2`curve_peak;r2`curve_retain);(enlist 1f;enlist 2f;enlist 0.5);"two horizons: peak 2, end 1, half retained"];
    .qunit.assertEquals[(r1`model_id;r1`config_id);(enlist `flow_model_hand;enlist .qetl.segment.config_id `eg_live);"the row names the model and the configuration"]};

.qt.qpipe.job.flow_segment_live.test_a_later_horizon_alone_is_a_coordinate_too:{[t]
    f:`model_id`model!(`flow_model_hand;.qt.qpipe.job.flow_segment_live.model_one[]);
    rows:.qt.qpipe.job.flow_segment_live.rows["x";.qt.qpipe.job.flow_segment_live.t0;enlist 1;enlist 1f];
    t:.qetl.segment.live_frame[.qt.qpipe.job.flow_segment_live.grid;.qetl.segment.live_trades rows];
    r3:.qetl.segment.live_assign[`eg_live;f;t;1];
    .qt.support.assertApprox[r3`distance;enlist 1f;1e-12;"the 5s coordinate alone: 1 from 0, 7 from 8; the first horizon has not come in and is left out"];
    .qunit.assertEquals[(r3`segment;r3`horizons);(enlist 0;enlist 1);"assigned on the one it has"]};

.qt.qpipe.job.flow_segment_live.test_without_a_curve_coordinate_a_trade_is_not_assigned:{[t]
    m:.qt.qpipe.job.flow_segment_live.model_one[];
    f:`model_id`model!(`flow_model_hand;m);
    tr:.qetl.segment.live_trades .qt.qpipe.job.flow_segment_live.rows["x";.qt.qpipe.job.flow_segment_live.t0;enlist 0;enlist 2f];
    off_grid:update hz:enlist enlist 0D00:00:07 from tr;
    .qunit.assertThrows[.qetl.segment.live_assign[`eg_live;f;;1];.qetl.segment.live_frame[.qt.qpipe.job.flow_segment_live.grid;off_grid];
        "segment: a trade with no priced horizon*";"its size and side alone are no evidence of how it behaves"]};

.qt.qpipe.job.flow_segment_live.test_a_point_with_no_coordinate_has_no_nearest_centroid:{[t]
    .qunit.assertThrows[.qetl.segment.nearest_available[(0 0f;3 3f)];(1 0n;1 0n);"nearest_available: a point has no coordinate*";"refused, not a null"];
    full:.qetl.segment.nearest_available[(0 0f;3 3f);(1 2 5f;1 2 5f)];
    .qunit.assertEquals[full;.qf.math.nearest[(0 0f;3 3f);(1 2 5f;1 2 5f)];"with every coordinate it is .qf.math.nearest, unchanged"];
    mixed:.qetl.segment.nearest_available[(0 0f;3 3f);(1 0n 5;1 5 0n)];
    .qunit.assertEquals[mixed`segment;0 1 1;"each by the coordinates it has, in the order given"]};

/ --- when a row is published ---------------------------------------------------------------------------------------------------------

.qt.qpipe.job.flow_segment_live.test_the_segment_is_published_once_per_change_as_horizons_arrive:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    bps:2 1 0.5 0.25f;
    one:{[t0;bps;i] .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist i;enlist bps i]}[t0;bps];
    one 0;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(p`segment;p`horizons;p`complete);(enlist 1;enlist 1;enlist 0b);"the first horizon: segment known, published"];
    one 1;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[p`segment;1 0;"the second horizon moves the trade to the other centroid: a second row"];
    one 2;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];2;"a third horizon that changes nothing publishes nothing"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;1;"and the trade is still in flight"];
    one 3;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[p`segment;1 0 0;"the last horizon: the whole curve, one more row"];
    .qunit.assertEquals[(p`horizons;p`complete);(1 2 4;001b);"naming how much of the curve each row used"];
    d0:sqrt (4f+1f+0.25+0.0625);
    d1:sqrt (1f+49f+240.25+564.0625);
    .qt.support.assertApprox[last p`distance;d0;1e-12;"the complete row's distance is over all four horizons"];
    .qt.support.assertApprox[last p`confidence;1f-d0%d1;1e-12;"and its confidence"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;0;"the trade is evicted once its last horizon is in"];
    .qunit.assertEquals[distinct p`label;`b`a;"labels follow the segments"]};

.qt.qpipe.job.flow_segment_live.test_a_trade_whose_markouts_arrive_together_is_published_once:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;til 4;2 1 0.5 0.25f];
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(count p;first p`horizons;first p`complete);(1;4;1b);"one row, whole curve, as crypto_trade_markout delivers a trade"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;0;"nothing left in flight"]};

.qt.qpipe.job.flow_segment_live.test_nothing_is_published_before_the_first_horizon:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    / a trade the venue gave no aggressor for: its rows are there, with no move, and none is guessed
    unsigned:update move:0n, side:0 from .qt.qpipe.job.flow_segment_live.rows["u";t0;0 1;2 1f];
    / a horizon the model does not have
    stray:update horizon:0D00:00:07 from .qt.qpipe.job.flow_segment_live.rows["s";t0;enlist 0;enlist 2f];
    .qt.qpipe.job.flow_segment_live.send unsigned,stray;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];0;"no priced horizon on the grid, no segment"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;1;"the stray one waits for a horizon the model has; the unsigned one is not held"];
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["s";t0;enlist 1;enlist 1f];
    .qunit.assertEquals[(.qt.qpipe.job.flow_segment_live.published[])`horizons;enlist 1;"its first priced horizon on the grid makes the first row"]};

.qt.qpipe.job.flow_segment_live.test_without_a_stored_model_the_markouts_wait_for_one:{[t]
    t0:.qt.qpipe.job.flow_segment_live.t0;
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 0;enlist 2f];
    .qunit.assertEquals[(count .qt.qpipe.job.flow_segment_live.published[];count .qpipe.job.flow_segment_live.open);0 1;"held, not assigned by a guess"];
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    `.qt.qpipe.job.flow_segment_live.clock set .qt.qpipe.job.flow_segment_live.clock+.qpipe.job.flow_segment_live.refresh_every;
    .qpipe.job.flow_segment_live.on_timer[];
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(p`segment;p`horizons);(enlist 1;enlist 1);"the timer finds the model and assigns what was waiting"]};

.qt.qpipe.job.flow_segment_live.test_a_trade_delivered_again_after_it_finished_is_not_assigned_twice:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    rows:.qt.qpipe.job.flow_segment_live.rows["x";.qt.qpipe.job.flow_segment_live.t0;til 4;2 1 0.5 0.25f];
    .qt.qpipe.job.flow_segment_live.send rows;
    .qt.qpipe.job.flow_segment_live.send rows;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];1;"a redelivery is the same trade"];
    `.qt.qpipe.job.flow_segment_live.clock set .qt.qpipe.job.flow_segment_live.clock+.qpipe.job.flow_segment_live.remember+0D00:01;
    .qpipe.job.flow_segment_live.on_timer[];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.done;0;"and it is forgotten once it has been remembered long enough"]};

/ --- the live row is the batch row ---------------------------------------------------------------------------------------------------

/ The batch job's rows for the demo's window with its model, the model stored, and the live rows over the same trades however delivered.
.qt.qpipe.job.flow_segment_live.against_batch:{[deliver]
    r:.qetl.segment.demo[];
    .qetl.segment.pin_models enlist r`model_id;
    `.qpipe.job.flow_segment_live.segmentation set `public_trade_curve;
    markouts:.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];
    deliver markouts;
    live:select from (.qt.qpipe.job.flow_segment_live.published[]) where complete;
    `batch`live!(`venue`fill_id xasc r`rows;`venue`fill_id xasc live)}

.qt.qpipe.job.flow_segment_live.compare:{[x]
    b:x`batch;
    lv:x`live;
    .qunit.assertEquals[count lv;count b;"a live row for every trade the batch assigns"];
    .qunit.assertEquals[lv`fill_id;b`fill_id;"the same trades"];
    .qunit.assertEquals[lv`segment;b`segment;"the same segment"];
    .qunit.assertEquals[lv`label;b`label;"and label"];
    .qunit.assertEquals[(lv`model_id;lv`config_id);(b`model_id;b`config_id);"under the same model and configuration"];
    .qt.support.assertApprox[lv`distance;b`distance;1e-12;"at the same distance"];
    .qt.support.assertApprox[lv`margin;b`margin;1e-12;"margin"];
    .qt.support.assertApprox[lv`confidence;b`confidence;1e-12;"and confidence"];
    .qt.support.assertApprox[lv`curve_end;b`curve_end;1e-12;"the curve's end"];
    .qt.support.assertApprox[lv`curve_retain;b`curve_retain;1e-12;"and what it retains"];
    .qt.support.assertApprox[lv`size_log;b`size_log;1e-12;"size"];
    .qunit.assertEquals[lv`fit_to;b`fit_to;"fitted on the same window"]}

.qt.qpipe.job.flow_segment_live.test_once_every_horizon_is_in_live_equals_the_batch_when_a_trade_arrives_whole:{[t]
    x:.qt.qpipe.job.flow_segment_live.against_batch[.qt.qpipe.job.flow_segment_live.send];
    .qt.qpipe.job.flow_segment_live.compare x;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];count x`batch;"one row a trade: a whole curve is one row"]};

.qt.qpipe.job.flow_segment_live.test_a_trade_that_never_completes_does_not_move_the_complete_trades_rows:{[t]
    / hunt 1220 execbench #5: the batch sets an incomplete curve aside; live counted it in the volatility every complete trade was divided by
    / (distance off by up to 9.06). The demo's spike trades lose their last horizon here, so they never complete.
    fit:.qf.demo.flow_markouts[60;11;2026.09.16D00:00:00];
    app:.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];
    spk:exec distinct fill_id from app where fill_id like "spk_*";
    app:select from app where not (fill_id in spk) and horizon=0D00:02:00;
    r:.qetl.segment.run[`public_trade_curve;fit;app;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qetl.segment.pin_models enlist r`model_id;
    `.qpipe.job.flow_segment_live.segmentation set `public_trade_curve;
    .qt.qpipe.job.flow_segment_live.send app;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertTrue[0<count select from p where not complete;"the spike trades are assigned live, incomplete"];
    .qt.qpipe.job.flow_segment_live.compare `batch`live!(`venue`fill_id xasc r`rows;`venue`fill_id xasc select from p where complete)};

.qt.qpipe.job.flow_segment_live.test_markouts_streamed_in_time_order_stay_close_to_the_batch:{[t]
    / hunt 1220 review: markouts arriving in the order they mature, in 40 batches, with 20 trades never completing. Live is causal, so it is
    / not the batch row for row; on the review's run its mean distance gap was 0.198 before the frame change, 0.189 after, 0.446 when the
    / volatility sample also dropped trades in flight (KDB-X; PeachQ draws the demo flow differently and gives 0.279 and 0.280) - the bound
    / sits above both engines' figures and below the regression's
    fit:.qf.demo.flow_markouts[60;11;2026.09.16D00:00:00];
    app:.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];
    inc:20#distinct app`fill_id;
    app:select from app where not (fill_id in inc) and horizon=0D00:02:00;
    r:.qetl.segment.run[`public_trade_curve;fit;app;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qetl.segment.pin_models enlist r`model_id;
    `.qpipe.job.flow_segment_live.segmentation set `public_trade_curve;
    a:`arr xasc update arr:source_time+horizon from app;
    k:(count a) div 40;
    {[a;k;i] .qt.qpipe.job.flow_segment_live.send delete arr from a (i*k)+til k&count[a]-i*k}[a;k] each til 1+(count a) div k;
    lv:`venue`fill_id xasc select from .qt.qpipe.job.flow_segment_live.published[] where complete;
    b:`venue`fill_id xasc r`rows;
    .qunit.assertEquals[lv`fill_id;b`fill_id;"a live row for every trade the batch assigns"];
    .qunit.assertTrue[0.3>avg abs (lv`distance)-b`distance;"the mean distance gap stays near the causal floor"]};

.qt.qpipe.job.flow_segment_live.test_once_every_horizon_is_in_live_equals_the_batch_when_horizons_arrive_one_at_a_time:{[t]
    by_horizon:{[rows] {[rows;h] .qt.qpipe.job.flow_segment_live.send select from rows where horizon=h}[rows] each asc distinct rows`horizon};
    x:.qt.qpipe.job.flow_segment_live.against_batch[by_horizon];
    .qt.qpipe.job.flow_segment_live.compare x;
    p:.qt.qpipe.job.flow_segment_live.published[];
    changed:select n:count i by venue, fill_id from p;
    .qunit.assertTrue[(count p)>count x`batch;"some trades changed segment on the way, and each change was a row"];
    .qunit.assertTrue[all (exec n from changed)<=4;"never more rows than horizons"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;0;"every trade finished, none held"]};

/ --- the market's state (#3051) ----------------------------------------------------------------------------------------------------------

/ The market-state segmentation run in batch on the demo flow and the invented books, its model stored, and the live job given the same books.
/ @param deliver a function that delivers the apply window's markouts to the job, taking them
/ @param change a function of the apply window's markouts giving the markouts the job and the batch are both given
/ @return the batch result and the live rows that are complete
.qt.qpipe.job.flow_segment_live.market_run:{[change;deliver]
    fit_rows:.qf.demo.flow_markouts[60;11;2026.09.16D00:00:00];
    original:.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];
    apply_rows:change original;
    reach:.qetl.segment.market.reach `public_trade_market_state;
    / the books are the original trades' own: a trade `change` moved to another venue has none there
    tape:.qf.demo.flow_market[fit_rows,original;reach;8];
    r:.qetl.segment.run_with[`public_trade_market_state;fit_rows;apply_rows;2026.09.17D00:00:00;2026.09.18D00:00:00;tape];
    .qetl.segment.pin_models enlist r`model_id;
    `.qpipe.job.flow_segment_live.segmentation set `public_trade_market_state;
    `.qpipe.job.flow_segment_live.book_keep set 30D;
    `.qpipe.job.flow_segment_live.book_cap set 100000;
    / the books arrive on the stream, as market_data rows
    .qpipe.job.flow_segment_live.on_batch[`market_data;update market:`crypto, clock:`venue, bid:first each bid_prices, ask:first each ask_prices from tape];
    deliver apply_rows;
    `batch`tape!(r;tape)}

.qt.qpipe.job.flow_segment_live.test_with_the_same_books_a_market_state_trade_is_the_batch_row:{[t]
    x:.qt.qpipe.job.flow_segment_live.market_run[::;.qt.qpipe.job.flow_segment_live.send];
    live:`venue`fill_id xasc select from (.qt.qpipe.job.flow_segment_live.published[]) where complete;
    batch:`venue`fill_id xasc (x`batch)`rows;
    .qt.qpipe.job.flow_segment_live.compare `batch`live!(batch;live);
    .qunit.assertEquals[count live;180;"every trade of the window is assigned: each had its books"];
    .qunit.assertEquals[live`config_id;180#.qetl.segment.config_id `public_trade_market_state;"under the market-state segmentation"]};

.qt.qpipe.job.flow_segment_live.test_a_trade_with_no_market_state_is_not_assigned_live_and_is_set_aside_in_the_batch:{[t]
    / three trades on a venue the books know nothing of
    nobook:{[rows] ids:3#distinct rows`fill_id; update venue:`z from rows where fill_id in ids};
    x:.qt.qpipe.job.flow_segment_live.market_run[nobook;.qt.qpipe.job.flow_segment_live.send];
    live:`venue`fill_id xasc select from (.qt.qpipe.job.flow_segment_live.published[]) where complete;
    batch:`venue`fill_id xasc (x`batch)`rows;
    .qunit.assertEquals[count batch;177;"the batch sets the three trades with no books aside as incomplete"];
    .qt.qpipe.job.flow_segment_live.compare `batch`live!(batch;live);
    .qunit.assertTrue[0=count select from live where venue=`z;"and live assigns none of them"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;3;"they wait in flight for books"];
    / books for the venue arrive, the same markouts are delivered again: now they have a state, and are assigned
    zb:.qf.demo.flow_market[select from nobook[.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00]] where venue=`z;.qetl.segment.market.reach `public_trade_market_state;8];
    .qpipe.job.flow_segment_live.on_batch[`market_data;update market:`crypto, clock:`venue, bid:first each bid_prices, ask:first each ask_prices from zb];
    .qpipe.job.flow_segment_live.on_batch[`crypto_trade_markout;select from nobook[.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00]] where venue=`z];
    after:select from (.qt.qpipe.job.flow_segment_live.published[]) where complete, venue=`z;
    .qunit.assertEquals[count after;3;"with their books, the three trades are assigned"]};

.qt.qpipe.job.flow_segment_live.test_books_that_arrive_late_assign_the_trades_that_waited_for_them_with_no_redelivery:{[t]
    nobook:{[rows] ids:3#distinct rows`fill_id; update venue:`z from rows where fill_id in ids};
    .qt.qpipe.job.flow_segment_live.market_run[nobook;.qt.qpipe.job.flow_segment_live.send];
    .qunit.assertEquals[count select from (.qt.qpipe.job.flow_segment_live.published[]) where venue=`z;0;"before their books the three are not assigned"];
    zb:.qf.demo.flow_market[select from nobook[.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00]] where venue=`z;.qetl.segment.market.reach `public_trade_market_state;8];
    / books of another venue touch no trade of z
    other:update venue:`a from 1#zb;
    .qpipe.job.flow_segment_live.on_batch[`market_data;update market:`crypto, clock:`venue, bid:first each bid_prices, ask:first each ask_prices from other];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;3;"a batch of books for other runs leaves them waiting"];
    .qpipe.job.flow_segment_live.on_batch[`market_data;update market:`crypto, clock:`venue, bid:first each bid_prices, ask:first each ask_prices from zb];
    after:select from (.qt.qpipe.job.flow_segment_live.published[]) where complete, venue=`z;
    .qunit.assertEquals[count after;3;"their books arrive and the three are assigned, whole, though their markouts were not delivered again"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;0;"and are no longer in flight"];
    .qunit.assertEquals[count select from (.qt.qpipe.job.flow_segment_live.published[]) where complete;180;"every trade of the window is assigned"]};

.qt.qpipe.job.flow_segment_live.test_the_timer_assigns_trades_whose_books_came_without_a_market_batch_touching_them:{[t]
    nobook:{[rows] ids:3#distinct rows`fill_id; update venue:`z from rows where fill_id in ids};
    .qt.qpipe.job.flow_segment_live.market_run[nobook;.qt.qpipe.job.flow_segment_live.send];
    zb:.qf.demo.flow_market[select from nobook[.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00]] where venue=`z;.qetl.segment.market.reach `public_trade_market_state;8];
    / the books are in the buffer, put there by a path that assessed nothing
    .qpipe.job.flow_segment_live.take_books[update market:`crypto, clock:`venue from zb;.qpipe.job.flow_segment_live.now[]];
    .qt.qpipe.job.flow_segment_live.tick 0D00:00:10;
    .qunit.assertEquals[count select from (.qt.qpipe.job.flow_segment_live.published[]) where complete, venue=`z;3;"the timer assesses what was never published"]};

.qt.qpipe.job.flow_segment_live.test_a_publish_that_failed_is_tried_again_by_the_timer:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    good:.qpipe.job.flow_segment_live.publish;
    `.qpipe.job.flow_segment_live.publish set {[tbl;x] '"plant down"};
    r:@[.qt.qpipe.job.flow_segment_live.send;.qt.qpipe.job.flow_segment_live.rows["x";.qt.qpipe.job.flow_segment_live.t0;til 4;2 1 0.5 0.25f];{[e] e}];
    `.qpipe.job.flow_segment_live.publish set good;
    .qunit.assertEquals[(r;count .qpipe.job.flow_segment_live.open;count .qt.qpipe.job.flow_segment_live.published[]);("plant down";1;0);"the publish threw: nothing published, the trade still in flight"];
    .qt.qpipe.job.flow_segment_live.tick 0D00:00:10;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(count p;first p`complete;first p`segment);(1;1b;0);"the plant is back: the next timer publishes the trade, complete"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;0;"and it finishes"];
    .qt.qpipe.job.flow_segment_live.tick 0D00:00:10;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];1;"and is not published again"]};

/ --- #3080: a row that failed to publish is retried, whatever row it was --------------------------------------------------------------------

.qt.qpipe.job.flow_segment_live.test_a_complete_row_whose_publish_failed_is_tried_again_for_a_trade_already_published:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 0;enlist 20f];
    .qunit.assertEquals[(count .qt.qpipe.job.flow_segment_live.published[];count .qpipe.job.flow_segment_live.open);1 1;"the first horizon is published and the trade is in flight"];
    good:.qpipe.job.flow_segment_live.publish;
    `.qpipe.job.flow_segment_live.publish set {[tbl;x] '"plant down"};
    r:@[.qt.qpipe.job.flow_segment_live.send;.qt.qpipe.job.flow_segment_live.rows["x";t0;1 2 3;20 20 20f];{[e] e}];
    `.qpipe.job.flow_segment_live.publish set good;
    .qunit.assertEquals[(r;count .qt.qpipe.job.flow_segment_live.published[]);("plant down";1);"the complete row's publish threw: only the first row is out"];
    .qt.qpipe.job.flow_segment_live.tick 0D00:00:10;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(count p;`long$sum p`complete;count .qpipe.job.flow_segment_live.open);(2;1;0);"the timer publishes the complete row, and the trade finishes"];
    .qt.qpipe.job.flow_segment_live.tick 0D00:00:10;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];2;"and it is not published again"]};

.qt.qpipe.job.flow_segment_live.test_a_changed_segment_whose_publish_failed_is_tried_again:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    / one horizon at 2 bps lands in the second segment (see test_a_partial_curve_is_assigned_on_the_coordinates_it_has); two more at 0 move it to the first
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 0;enlist 2f];
    first_row:.qt.qpipe.job.flow_segment_live.published[];
    good:.qpipe.job.flow_segment_live.publish;
    `.qpipe.job.flow_segment_live.publish set {[tbl;x] '"plant down"};
    @[.qt.qpipe.job.flow_segment_live.send;.qt.qpipe.job.flow_segment_live.rows["x";t0;1 2;0 0f];{[e] e}];
    `.qpipe.job.flow_segment_live.publish set good;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];1;"the changed row did not go out"];
    .qt.qpipe.job.flow_segment_live.tick 0D00:00:10;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(first first_row`segment;last p`segment;last p`horizons);(1;0;3);"the timer publishes it: the segment moved from 1 to 0 under three horizons"]};

.qt.qpipe.job.flow_segment_live.test_the_live_trades_keep_the_rows_the_batch_keeps:{[t]
    at:2026.09.17D10:00:00;
    rows:([] source_time:(at;at+0D00:00:01;0Np;at+0D00:00:03); venue:4#`a; fill_id:("inf_price";"inf_size";"no_time";"good"); sym:4#`X; side:4#1;
        size:1 0w 1 1f; price:0w 100 100 100f; horizon:4#0D00:00:01; kind:4#`total; move:4#0.01);
    live:.qetl.segment.live_trades rows;
    batch:.qetl.segment.trades rows;
    .qunit.assertEquals[live`fill_id;enlist "good";"a null time, an infinite size and an infinite price are no observation, as in the batch"];
    .qunit.assertEquals[live`fill_id;(batch`trades)`fill_id;"the trades are the batch's"];
    .qunit.assertEquals[live`bps;(batch`trades)`bps;"and so is the markout in bps (not the 0 of an infinite price)"]};

.qt.qpipe.job.flow_segment_live.test_a_trade_whose_window_the_buffer_no_longer_holds_is_not_assigned_and_the_rest_are_the_batch_row:{[t]
    x:.qt.qpipe.job.flow_segment_live.market_run[::;{[rows] `.qt.qpipe.job.flow_segment_live.held set rows}];
    b:.qpipe.job.flow_segment_live.books;
    / the buffer is cut to 3000 books a run, as a busy run does: what is left reaches only the later windows
    `.qpipe.job.flow_segment_live.book_cap set 3000;
    .qpipe.job.flow_segment_live.take_books[1#b;.qpipe.job.flow_segment_live.now[]];
    .qunit.assertTrue[0<count .qpipe.job.flow_segment_live.lost;"the buffer knows it dropped books"];
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.held;
    live:`venue`fill_id xasc select from (.qt.qpipe.job.flow_segment_live.published[]) where complete;
    batch:(x`batch)`rows;
    .qunit.assertTrue[(0<count live) and (count live)<count batch;"some trades are not assigned, none of the rest lost"];
    / each live row is the batch's, over the whole window: a partial one would differ in its volatility and flow coordinates
    mine:`venue`fill_id xasc batch where (batch`fill_id) in live`fill_id;
    .qt.qpipe.job.flow_segment_live.compare `batch`live!(mine;live)};

.qt.qpipe.job.flow_segment_live.test_the_job_refuses_a_market_state_segmentation_it_is_not_declared_to_receive_the_books_for:{[t]
    .qunit.assertEquals[((.qetl.job.stream.def `flow_segment_live)`subscribe_to);enlist `crypto_trade_markout;"as declared: the markouts alone, and the job graph as it was"];
    .qunit.assertEquals[.qpipe.job.flow_segment_live.reads_market[];0b;"public_trade_curve reads no market"];
    .qpipe.job.flow_segment_live.require_books[];
    `.qpipe.job.flow_segment_live.segmentation set `public_trade_market_state;
    msg:@[{.qpipe.job.flow_segment_live.require_books[]; ""};::;{[e] e}];
    .qunit.assertEquals[msg;"flow_segment_live: public_trade_market_state reads the market's state, so the job must subscribe to market_data: declare its subscribe_to as `crypto_trade_markout`market_data";"the segmentation without the subscription is refused by name"];
    `.qpipe.job.flow_segment_live.segmentation set `public_trade_curve;
    tape:.qf.demo.flow_market[.qf.demo.flow_markouts[2;1;2026.09.17D00:00:00];0D00:00:10;3];
    .qpipe.job.flow_segment_live.on_batch[`market_data;update market:`crypto, clock:`venue from tape];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.books;0;"books that arrive for a segmentation that reads none are not kept"]};

.qt.qpipe.job.flow_segment_live.test_the_job_keeps_a_bounded_buffer_of_books:{[t]
    `.qpipe.job.flow_segment_live.segmentation set `public_trade_market_state;
    `.qpipe.job.flow_segment_live.book_cap set 50;
    `.qpipe.job.flow_segment_live.book_keep set 1D;
    t0:2026.09.17D11:00:00;
    n:200;
    rows:([] sym:n#`A; venue:n#`x; source_time:t0+0D00:00:01*til n; market:n#`crypto; clock:n#`venue;
        bid_prices:n#enlist 100 99 98 97 96 95 94f; bid_sizes:n#enlist 7#1f; ask_prices:n#enlist 101 102 103 104 105 106 107f; ask_sizes:n#enlist 7#1f; bid:n#100f; ask:n#101f);
    .qpipe.job.flow_segment_live.on_batch[`market_data;rows];
    b:.qpipe.job.flow_segment_live.books;
    .qunit.assertEquals[count b;50;"never more than the cap of one (sym; venue)"];
    .qunit.assertEquals[last b`source_time;t0+0D00:00:01*n-1;"the newest is kept"];
    .qunit.assertEquals[count first b`bid_prices;5;"with its ladder cut to five levels"]};

/ --- a newer model, with no restart ---------------------------------------------------------------------------------------------------

.qt.qpipe.job.flow_segment_live.test_a_model_stored_while_the_job_runs_is_used_from_the_next_look:{[t]
    id1:.qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 0;enlist 2f];
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(p`model_id;p`segment);(enlist id1;enlist 1);"the first model"];
    id2:.qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_two[];
    .qunit.assertTrue[not id1=id2;"a newer model is another snapshot"];
    / not looked at again yet: the model in use stands
    `.qt.qpipe.job.flow_segment_live.clock set .qt.qpipe.job.flow_segment_live.clock+0D00:00:10;
    .qpipe.job.flow_segment_live.on_timer[];
    .qunit.assertEquals[(.qpipe.job.flow_segment_live.model)`model_id;id1;"the stored models are looked at every refresh_every, not every tick"];
    `.qt.qpipe.job.flow_segment_live.clock set .qt.qpipe.job.flow_segment_live.clock+.qpipe.job.flow_segment_live.refresh_every;
    .qpipe.job.flow_segment_live.on_timer[];
    .qunit.assertEquals[(.qpipe.job.flow_segment_live.model)`model_id;id2;"the newer one is in use"];
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(p`model_id;p`segment;p`label);(id1,id2;1 0;`b`a);"the trade in flight is assigned again, and the row names the new model"];
    / a trade that arrives after is assigned by it
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["y";t0;enlist 0;enlist 2f];
    q:last .qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(q`model_id;q`segment;q`fit_to);(id2;0;2026.09.17D00:00:00);"and a new trade by the new model"];
    .qunit.assertEquals[distinct (.qt.qpipe.job.flow_segment_live.published[])`config_id;enlist .qetl.segment.config_id `eg_live;"every row names the configuration"]};

.qt.qpipe.job.flow_segment_live.test_a_model_of_another_configuration_is_not_used:{[t]
    other:.qt.qpipe.job.flow_segment_live.model_one[];
    other[`config_id]:`flow_segmentation_0000000000000000;
    .qt.qpipe.job.flow_segment_live.store other;
    .qunit.assertEquals[count .qetl.segment.stored_models `eg_live;0;"a model fitted under another configuration is not this segmentation's"];
    id:.qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    .qunit.assertEquals[(.qetl.segment.latest_model `eg_live)`model_id;id;"the newest of its own"];
    .qunit.assertEquals[.qetl.segment.latest_model `eg_live;`model_id`model!(id;.qt.qpipe.job.flow_segment_live.model_one[]);"read back as it was stored"]};

.qt.qpipe.job.flow_segment_live.test_a_segmentation_a_live_job_cannot_assign_is_refused:{[t]
    .qunit.assertEquals[.qetl.segment.live_check `eg_live;`eg_live;"one trade, centroids"];
    .qetl.segment.define[`eg_live_venue;`entity`features`window`model`label`input`min_sample!(
        `venue;`markout_curve`size;`trailing;`name`params!(`kmeans;enlist[`k]!enlist 3);`name`params!(`curve_shape;(`symbol$())!());`crypto_trade_markout;1)];
    .qunit.assertThrows[.qetl.segment.live_check;`eg_live_venue;"segment: eg_live_venue segments a venue of many trades*";"a venue's behaviour is a statistic over a window"];
    .qetl.segment.define[`eg_live_tiers;`entity`features`window`model`label`input!(
        `trade;enlist `size;`single;`name`params!(`tiers;`column`edges!(`size_log;enlist log 100f));`name`params!(`named;enlist[`names]!enlist `small`large);`crypto_trade_markout)];
    .qunit.assertThrows[.qetl.segment.live_check;`eg_live_tiers;"segment: eg_live_tiers's model tiers has no centroids*";"a tier cuts a column that may not have arrived"];
    keep:(key .qetl.segment.segmentations) except `eg_live_venue`eg_live_tiers;
    .qetl.segment.segmentations:keep#.qetl.segment.segmentations}

.qt.qpipe.job.flow_segment_live.test_a_newer_model_publishes_only_the_trades_whose_segment_it_changes:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    / one trade (a second would change the volatility sample, and with it the coordinates), a first horizon in
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 0;enlist 2f];
    .qunit.assertEquals[(.qt.qpipe.job.flow_segment_live.published[])`segment;enlist 1;"x is in the second segment"];
    / a refit with the same centroids, fitted later: the same segments
    same:.qt.qpipe.job.flow_segment_live.model[.qt.qpipe.job.flow_segment_live.centroids;`a`b;2026.09.17D00:00:00];
    id2:.qt.qpipe.job.flow_segment_live.store same;
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.refresh_every;
    .qunit.assertEquals[(.qpipe.job.flow_segment_live.model)`model_id;id2;"the newer model is in use"];
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];1;"and republishes nothing: no trade's segment changed"];
    / the one after it turns the segments round: both trades change
    id3:.qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model[reverse .qt.qpipe.job.flow_segment_live.centroids;`a`b;2026.09.18D00:00:00];
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.refresh_every;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(1_p`model_id;1_p`segment);(enlist id3;enlist 0);"a trade whose segment differs is published once, naming the model that changed it"]};

/ X9: a refit on a SHORTER grid completes a trade already published as a prefix of the longer one: its complete row is published
/ before the trade leaves the job, not skipped because it carries fewer horizons than the prefix did.
.qt.qpipe.job.flow_segment_live.test_a_shorter_grid_publishes_the_complete_row_of_a_trade_in_flight:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;0 1 2;2 2 2f];
    .qunit.assertEquals[last (.qt.qpipe.job.flow_segment_live.published[])`complete;0b;"three of four horizons: a prefix"];
    short:.qt.qpipe.job.flow_segment_live.model_on[2#.qt.qpipe.job.flow_segment_live.grid;(0 0f;3 8f);`a`b;2026.09.18D00:00:00];
    .qt.qpipe.job.flow_segment_live.store short;
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.refresh_every;
    p:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[last p`complete;1b;"the complete row under the shorter grid is published"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;0;"and the trade has left the job"]};

.qt.qpipe.job.flow_segment_live.test_the_newest_model_is_the_latest_fit_not_the_last_stored:{[t]
    mk:{[fit_to] .qt.qpipe.job.flow_segment_live.model[.qt.qpipe.job.flow_segment_live.centroids;`a`b;fit_to]};
    cur:.qt.qpipe.job.flow_segment_live.store mk 2026.09.16D00:00:00;
    .qt.qpipe.job.flow_segment_live.store mk 2026.08.20D00:00:00;
    .qunit.assertEquals[(.qetl.segment.latest_model `eg_live)`model_id;cur;"stored later, fitted earlier: not the newest"];
    .qunit.assertEquals[(.qetl.segment.stored_models `eg_live)`fit_to;2026.08.20D00:00:00 2026.09.16D00:00:00;"ordered by the window each was fitted on"];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 0;enlist 2f];
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.refresh_every;
    .qunit.assertEquals[((.qpipe.job.flow_segment_live.model)`model_id;count .qt.qpipe.job.flow_segment_live.published[]);(cur;1);"a backfill's model stored while the job runs does not replace the live one"];
    / a refit of a later window is the newest, and the same fit stored twice breaks the tie by when it was stored
    later:.qt.qpipe.job.flow_segment_live.store mk 2026.09.17D00:00:00;
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.refresh_every;
    .qunit.assertEquals[(.qpipe.job.flow_segment_live.model)`model_id;later;"the greatest fit_to wins"]};

.qt.qpipe.job.flow_segment_live.test_a_segmentation_a_live_job_cannot_assign_is_refused_at_start:{[t]
    .qetl.segment.define[`eg_live_venue;`entity`features`window`model`label`input`min_sample!(
        `venue;`markout_curve`size;`trailing;`name`params!(`kmeans;enlist[`k]!enlist 3);`name`params!(`curve_shape;(`symbol$())!());`crypto_trade_markout;1)];
    `.qpipe.job.flow_segment_live.segmentation set `eg_live_venue;
    .qunit.assertThrows[(.qetl.job.stream.def `flow_segment_live)`on_start;();"segment: eg_live_venue segments a venue of many trades*";"the job refuses a segmentation of many trades by name before it assigns one"];
    `.qpipe.job.flow_segment_live.segmentation set `eg_live;
    (.qetl.job.stream.def `flow_segment_live)[`on_start][];
    keep:(key .qetl.segment.segmentations) except `eg_live_venue;
    .qetl.segment.segmentations:keep#.qetl.segment.segmentations}

.qt.qpipe.job.flow_segment_live.test_an_interval_already_published_is_not_published_again_when_the_clock_steps_back:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.fit_model .qt.qpipe.job.flow_segment_live.centroids;
    `.qpipe.job.flow_segment_live.drift_thresholds set `share_tv`distance_ratio`confidence_drop`min_trades!0.2 1000 1 2f;
    `.qt.qpipe.job.flow_segment_live.clock set 2026.09.17D12:04:58;
    .qt.qpipe.job.flow_segment_live.send_whole[("a";"b";"c");0 0 24f];
    `.qt.qpipe.job.flow_segment_live.clock set 2026.09.17D12:05:01;
    .qpipe.job.flow_segment_live.on_timer[];
    .qunit.assertEquals[(.qt.qpipe.job.flow_segment_live.drift_published[])`trades;enlist 3;"the 12:00 interval is published once it closes"];
    / an NTP step back of two seconds, into the closed interval
    `.qt.qpipe.job.flow_segment_live.clock set 2026.09.17D12:04:59;
    .qt.qpipe.job.flow_segment_live.send_whole[("d";"e");24 24f];
    `.qt.qpipe.job.flow_segment_live.clock set 2026.09.17D12:10:01;
    .qpipe.job.flow_segment_live.on_timer[];
    d:.qt.qpipe.job.flow_segment_live.drift_published[];
    .qunit.assertEquals[count select from d where interval_start=2026.09.17D12:00:00;1;"one row for the (interval; model), never a second judged on the late rows"];
    .qunit.assertEquals[(last d`interval_start;last d`trades);(2026.09.17D12:05:00;2);"the late rows count into the first interval still open"]};

/ --- bounded memory -------------------------------------------------------------------------------------------------------------------

.qt.qpipe.job.flow_segment_live.test_a_trade_is_evicted_when_its_last_horizon_is_in:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    ids:{[t0;i] .qt.qpipe.job.flow_segment_live.rows["t",string i;t0+0D00:00:01*i;0 1;2 1f]}[t0] each til 20;
    .qt.qpipe.job.flow_segment_live.send raze ids;
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;20;"twenty trades with two horizons of four in"];
    .qt.qpipe.job.flow_segment_live.send raze {[t0;i] .qt.qpipe.job.flow_segment_live.rows["t",string i;t0+0D00:00:01*i;2 3;0.5 0.25f]}[t0] each til 20;
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;0;"every one evicted at its last horizon"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.done;20;"and remembered, which is an id and a time each"]};

.qt.qpipe.job.flow_segment_live.test_what_the_job_holds_is_capped:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    `.qpipe.job.flow_segment_live.max_open set 5;
    `.qpipe.job.flow_segment_live.vol_keep set 3;
    `.qpipe.job.flow_segment_live.max_done set 8;
    first_horizon:{[t0;i] .qt.qpipe.job.flow_segment_live.rows["t",string i;t0+0D00:00:01*i;enlist 0;enlist 2f]}[t0];
    / twenty trades with their first horizon in, none finishing: the cap keeps five of them in flight
    .qt.qpipe.job.flow_segment_live.send raze first_horizon each til 20;
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;5;"no more in flight than max_open"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.vol;3;"and the volatility sample is capped at vol_keep"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.done;8;"as are the identities remembered, at max_done"];
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];20;"each of the twenty was assigned before any was given up on"];
    `.qt.qpipe.job.flow_segment_live.clock set .qt.qpipe.job.flow_segment_live.clock+.qpipe.job.flow_segment_live.expire_after+0D00:01;
    .qpipe.job.flow_segment_live.on_timer[];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;0;"and the five that remain expire"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.done;8;"the identities still at their cap"]};

.qt.qpipe.job.flow_segment_live.test_a_trade_that_never_completes_expires_and_a_late_horizon_is_not_a_new_trade:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    t0:.qt.qpipe.job.flow_segment_live.t0;
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 0;enlist 2f];
    `.qt.qpipe.job.flow_segment_live.clock set .qt.qpipe.job.flow_segment_live.clock+.qpipe.job.flow_segment_live.expire_after-0D00:01;
    .qpipe.job.flow_segment_live.on_timer[];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.open;1;"within expire_after it is still waited for"];
    `.qt.qpipe.job.flow_segment_live.clock set .qt.qpipe.job.flow_segment_live.clock+0D00:02;
    .qpipe.job.flow_segment_live.on_timer[];
    .qunit.assertEquals[(count .qpipe.job.flow_segment_live.open;count .qpipe.job.flow_segment_live.done);0 1;"past it, given up on and remembered"];
    before:count .qt.qpipe.job.flow_segment_live.published[];
    .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows["x";t0;enlist 1;enlist 1f];
    .qunit.assertEquals[(count .qt.qpipe.job.flow_segment_live.published[];count .qpipe.job.flow_segment_live.open);(before;0);"a horizon that comes after is neither assigned nor held"]};

.qt.qpipe.job.flow_segment_live.test_the_state_the_job_holds_is_the_state_it_declares_ephemeral:{[t]
    d:.qetl.job.stream.def `flow_segment_live;
    .qunit.assertEquals[d`state;.qpipe.job.flow_segment_live.kept;"every variable that grows is declared, so a reset empties it"];
    .qunit.assertTrue[0<count d`ephemeral;"and the loss at a restart is explained"];
    .qunit.assertEquals[d`subscribe_to;enlist `crypto_trade_markout;"it reads the markouts as published"];
    .qunit.assertTrue[not 1b~d`start_with_all;"and is on demand: it needs a stored model, which the stack does not have"]};

/ What test_job_output_contracts.q drives flow_segment_live with, so every table it publishes is held to its plant table by name, order and
/ type: a model in use (with its fit's shares), enough whole trades for an interval to be judged, and the interval closed.
.qt.qpipe.job.flow_segment_live.contract_driver:{[]
    grid:0D00:00:01 0D00:00:05 0D00:00:30 0D00:02:00;
    d:4+count grid;
    cols_:(.qetl.segment.curve_column each grid),`size_log`aggressor`tod_sin`tod_cos;
    cents:(d#0f;d#1f);
    m:`config_id`model_name`columns`owner`mean`scale`weights`grid`curve_idx`k`centroids`centroids_raw`labels`fit_to`share!(
        .qetl.segment.config_id `public_trade_curve;`kmeans;cols_;(count[grid]#`markout_curve),`size`aggressor`time_of_day`time_of_day;
        d#0f;d#1f;d#1f;grid;til count grid;2;cents;cents;`informed`noise;2026.09.16D00:00:00;0.5 0.5);
    `.qpipe.job.flow_segment_live.model set `model_id`model!(`flow_model_driver;m);
    `.qpipe.job.flow_segment_live.checked set .z.p;
    n:`long$.qpipe.job.flow_segment_live.drift_thresholds`min_trades;
    one:{[grid;i] ([] source_time:4#2026.09.17D11:00:00; venue:4#`a; fill_id:4#enlist "x",string i; sym:4#`$"BTC-USDT"; side:4#1; size:4#1f; price:4#100f;
        horizon:grid; kind:4#`total; move:4#0.02)}[grid];
    .qpipe.job.flow_segment_live.on_batch[`crypto_trade_markout;raze one each til n];
    .qpipe.job.flow_segment_live.flush_drift .z.p+1D}

/ --- drift (#3056) -------------------------------------------------------------------------------------------------------------------------

/ A hand model that also holds the fit's shares (0.75 0.25), and so can be compared with.
/ @param cents the curve centroid of each segment
.qt.qpipe.job.flow_segment_live.fit_model:{[cents]
    m:.qt.qpipe.job.flow_segment_live.model[cents;`a`b;2026.09.16D00:00:00];
    m,`share`fit_distance_p50`fit_distance_p90`fit_confidence!(0.75 0.25;1f;30f;0.5)}

/ Send whole trades (every horizon of the grid), each a flat curve at the given bps: 0 lands in the first segment of model_one, 24 in the second.
/ @param ids the trades' ids
/ @param bps each trade's markout at every horizon
.qt.qpipe.job.flow_segment_live.send_whole:{[ids;bps]
    t0:.qt.qpipe.job.flow_segment_live.t0;
    {[t0;id;b] .qt.qpipe.job.flow_segment_live.send .qt.qpipe.job.flow_segment_live.rows[id;t0;til 4;4#b]}[t0]'[ids;bps];}

/ Move the clock on by a span and run the timer.
.qt.qpipe.job.flow_segment_live.tick:{[span]
    `.qt.qpipe.job.flow_segment_live.clock set .qt.qpipe.job.flow_segment_live.clock+span;
    .qpipe.job.flow_segment_live.on_timer[];}

.qt.qpipe.job.flow_segment_live.test_a_closed_interval_publishes_its_drift_against_the_models_fit:{[t]
    id1:.qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.fit_model .qt.qpipe.job.flow_segment_live.centroids;
    `.qpipe.job.flow_segment_live.drift_thresholds set `share_tv`distance_ratio`confidence_drop`min_trades!0.2 1000 1 4f;
    / the three in the first segment are not all exactly 0: with more than half of the first horizon at 0 the curve's scale would be its standard deviation
    .qt.qpipe.job.flow_segment_live.send_whole[("a";"b";"c";"d");0 1 -1 24f];
    .qt.qpipe.job.flow_segment_live.tick 0D00:00:01;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.drift_published[];0;"the interval is not over, so nothing is said of it"];
    live:.qt.qpipe.job.flow_segment_live.published[];
    .qunit.assertEquals[(count live;`long$sum live`complete);4 4;"four complete rows, one a trade"];
    .qunit.assertEquals[asc live`segment;0 0 0 1;"three in the first segment, one in the second: the model's own fit shares"];
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.drift_every;
    d:.qt.qpipe.job.flow_segment_live.drift_published[];
    .qunit.assertEquals[count d;1;"one row for the model and the interval"];
    .qunit.assertEquals[(d`model_id;d`trades;d`drifted);(enlist id1;enlist 4;enlist 0b);"its model, the rows counted, and not flagged: the shares are the fit's"];
    .qt.support.assertApprox[d`share_tv;enlist 0f;1e-12;"equal notional, so 0.75 0.25 against 0.75 0.25"];
    .qt.support.assertApprox[d`distance_p90;enlist .qetl.segment.drift.quantile[0.9;live`distance];1e-12;"the distance's 90th percentile, from the rows published"];
    .qt.support.assertApprox[d`confidence;enlist avg live`confidence;1e-12;"the mean confidence, from the rows published"];
    .qunit.assertEquals[(d`fit_distance_p90;d`fit_confidence);(enlist 30f;enlist 0.5);"beside the fit's"];
    start:`timestamp$(`long$.qpipe.job.flow_segment_live.drift_every) xbar `long$2026.09.17D12:00:00;
    .qunit.assertEquals[(d`interval_start;d`interval_end);(enlist start;enlist start+.qpipe.job.flow_segment_live.drift_every);"the interval of the clock the rows were published in"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.drift_rows;0;"and what was counted is forgotten"]};

.qt.qpipe.job.flow_segment_live.test_flow_that_has_moved_off_the_fit_shares_is_flagged:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.fit_model .qt.qpipe.job.flow_segment_live.centroids;
    `.qpipe.job.flow_segment_live.drift_thresholds set `share_tv`distance_ratio`confidence_drop`min_trades!0.2 1000 1 4f;
    .qt.qpipe.job.flow_segment_live.send_whole[("a";"b";"c";"d");4#24f];
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.drift_every;
    d:.qt.qpipe.job.flow_segment_live.drift_published[];
    .qt.support.assertApprox[d`share_tv;enlist 0.75;1e-12;"all in the second segment: 0 1 against 0.75 0.25, half of 0.75 + 0.75"];
    .qunit.assertEquals[d`drifted;enlist 1b;"past the declared 0.2"]};

.qt.qpipe.job.flow_segment_live.test_an_interval_with_too_few_complete_rows_is_not_judged:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.fit_model .qt.qpipe.job.flow_segment_live.centroids;
    `.qpipe.job.flow_segment_live.drift_thresholds set `share_tv`distance_ratio`confidence_drop`min_trades!0.2 1000 1 4f;
    .qt.qpipe.job.flow_segment_live.send_whole[("a";"b");2#24f];
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.drift_every;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.drift_published[];0;"two rows are not enough to say anything of a share"];
    .qunit.assertEquals[count .qpipe.job.flow_segment_live.drift_rows;0;"and they are not carried into the next interval"]};

.qt.qpipe.job.flow_segment_live.test_a_model_replaced_in_the_interval_has_its_own_row:{[t]
    id1:.qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.fit_model .qt.qpipe.job.flow_segment_live.centroids;
    `.qpipe.job.flow_segment_live.drift_thresholds set `share_tv`distance_ratio`confidence_drop`min_trades!0.2 1000 1 2f;
    .qt.qpipe.job.flow_segment_live.send_whole[("a";"b");0 24f];
    id2:.qt.qpipe.job.flow_segment_live.store (.qt.qpipe.job.flow_segment_live.fit_model reverse .qt.qpipe.job.flow_segment_live.centroids),(enlist `fit_to)!enlist 2026.09.17D00:00:00;
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.refresh_every;
    .qt.qpipe.job.flow_segment_live.send_whole[("c";"d");0 24f];
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.drift_every;
    d:.qt.qpipe.job.flow_segment_live.drift_published[];
    .qunit.assertEquals[asc d`model_id;asc id1,id2;"one row for each model, the earlier one read back from its snapshot"];
    .qunit.assertEquals[d`trades;2 2;"each of its own trades"]};

.qt.qpipe.job.flow_segment_live.test_a_model_stored_before_the_fit_statistics_were_kept_is_flagged_by_its_shares:{[t]
    old:.qt.qpipe.job.flow_segment_live.model[.qt.qpipe.job.flow_segment_live.centroids;`a`b;2026.09.16D00:00:00],(enlist `share)!enlist 0.75 0.25;
    .qt.qpipe.job.flow_segment_live.store old;
    `.qpipe.job.flow_segment_live.drift_thresholds set `share_tv`distance_ratio`confidence_drop`min_trades!0.2 1.5 0.1 4f;
    .qt.qpipe.job.flow_segment_live.send_whole[("a";"b";"c";"d");4#24f];
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.drift_every;
    d:.qt.qpipe.job.flow_segment_live.drift_published[];
    .qunit.assertTrue[all raze null d`fit_distance_p50`fit_distance_p90`fit_confidence;"the fit's distance and confidence are null"];
    .qunit.assertEquals[d`drifted;enlist 1b;"and the shares flag it"]};

.qt.qpipe.job.flow_segment_live.test_a_model_with_no_shares_cannot_be_compared_and_does_not_stop_the_job:{[t]
    .qt.qpipe.job.flow_segment_live.store .qt.qpipe.job.flow_segment_live.model_one[];
    `.qpipe.job.flow_segment_live.drift_thresholds set `share_tv`distance_ratio`confidence_drop`min_trades!0.2 1.5 0.1 4f;
    .qt.qpipe.job.flow_segment_live.send_whole[("a";"b";"c";"d");4#24f];
    .qt.qpipe.job.flow_segment_live.tick .qpipe.job.flow_segment_live.drift_every;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.drift_published[];0;"nothing to compare, nothing published"];
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_live.published[];4;"and the segments still are"]};

/ #3239 COREC-10: the live job asks for the stored models every minute, and each ask decoded every model in the store. A model is
/ decoded once, by digest; a later ask decodes only what was stored since.
/ How many snapshot contents `f` decodes, and what it returns.
.qt.qpipe.job.flow_segment_live.decodes:{[f]
    keep:.qetl.snapshot.decode; `.qt.qpipe.job.flow_segment_live.decoded set 0;
    .qetl.snapshot.decode:{[keep;c] .qt.qpipe.job.flow_segment_live.decoded+:1; keep c}[keep];
    r:@[{(1b;x[])};f;{(0b;x)}];
    .qetl.snapshot.decode:keep;
    if[not first r; 'last r];
    (.qt.qpipe.job.flow_segment_live.decoded;last r)}

.qt.qpipe.job.flow_segment_live.test_each_stored_model_is_decoded_once_however_often_the_models_are_asked_for:{[t]
    mk:{[fit_to] .qt.qpipe.job.flow_segment_live.model[.qt.qpipe.job.flow_segment_live.centroids;`a`b;fit_to]};
    .qt.qpipe.job.flow_segment_live.store mk 2026.07.01D00:00:01;
    .qt.qpipe.job.flow_segment_live.store mk 2026.07.02D00:00:01;
    r:.qt.qpipe.job.flow_segment_live.decodes {[] .qetl.segment.stored_models each 3#`eg_live};
    .qunit.assertTrue[2>=first r;"three asks over two models decode each at most once"];
    .qt.qpipe.job.flow_segment_live.store mk 2026.07.03D00:00:01;
    s:.qt.qpipe.job.flow_segment_live.decodes {[] .qetl.segment.stored_models `eg_live};
    .qunit.assertEquals[(last s)`fit_to;2026.07.01D00:00:01 2026.07.02D00:00:01 2026.07.03D00:00:01;"a model stored since is found"];
    .qunit.assertEquals[first s;1;"decoding only it"]};
