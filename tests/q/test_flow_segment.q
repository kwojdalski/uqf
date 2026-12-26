/ test_flow_segment.q - flow segmentation: declared parts, a fit on the past and an assignment forward
/ (src/etl/core/segment_*.q, .qetl.segment, #3014).
/ .
/ WHAT IS HELD HERE, each as a reference value or an identity rather than "it ran":
/   the three behaviours of invented flow (informed drift, spike and revert, noise) come out as three segments, each behaviour in exactly one
/     and under the label its curve earns, with the centroid curves the invented data was built from;
/   tiers cut a feature at known thresholds and report the distance to the nearest as the margin;
/   a small entity is set aside, a smaller sample is shrunk toward the population by exactly n/(n+k), and a notional weight is the weight;
/   no look-ahead: the fit window cannot touch the window it assigns, a trade whose curve runs into the window is not fitted on, and the model
/     is the same whatever the assigned window holds;
/   a segmentation's config_id changes with any part, and not with the order a declaration was written in;
/   every refusal names the part it refuses;
/   k-means is lib/ml's, refused by name where lib/ml is absent, and the rule-based model runs without it;
/   a stored model assigns exactly as the fitted one does, which is what a live job will rely on.

.qt.qetl.segment.dir:"build/test-status-flow-segment"

.qt.qetl.segment.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.segment.dir];
    system"mkdir -p ",.qt.qetl.segment.dir;
    }

.qt.qetl.segment.setUp_fresh:{[]
    .qt.support.reset_snapshots[];
    .qetl.segment.fitted:(`symbol$())!();
    }

.qt.qetl.segment.tearDown_forget:{[]
    keep:(key .qetl.segment.segmentations) where not (key .qetl.segment.segmentations) like "eg_*";
    .qetl.segment.segmentations:keep#.qetl.segment.segmentations;
    / the root is put back even where a test refused a missing toolkit
    .qetl.segment.ml.root:"lib/ml";
    }

/ --- builders -----------------------------------------------------------------------------------------------------------------------

/ The horizons of the tiny hand-built flows: one, 1 second.
.qt.qetl.segment.one_horizon:enlist 0D00:00:01

/ Long markouts for trades given as a table of venue, fill_id, sym, source_time, side, size, price and bps (a markout in bps per horizon).
/ @param trades the trades
/ @param horizons the horizons the bps are at
.qt.qetl.segment.long_rows:{[trades;horizons]
    legs:{[trades;horizons;j]
        select source_time, venue, fill_id, sym, side, size, price, horizon:horizons j, kind:`total, move:price*(bps[;j])%10000f from trades}[trades;horizons] each til count horizons;
    raze legs}

/ n trades, one second markout of nothing, on venue v, at source_time t0 + the given minutes, of the given notionals (price 100).
.qt.qetl.segment.notional_trades:{[v;t0;minutes;notionals;prefix]
    n:count notionals;
    ([] source_time:t0+0D00:01*minutes; venue:n#v; fill_id:prefix,/:string til n; sym:n#`X; side:n#1;
        size:notionals%100f; price:n#100f; bps:n#enlist enlist 0f)}

/ A segmentation over a declaration: the shared parts, then the ones the test changes.
.qt.qetl.segment.declare:{[name;changes]
    base:`entity`features`window`model`label`input`min_fit!(`trade;enlist `size;`single;`name`params!(`tiers;`column`edges!(`size_log;enlist log 100f));`name`params!(`named;enlist[`names]!enlist `small`large);`crypto_trade_markout;1);
    .qetl.segment.define[name;base,changes];
    name}

/ The invented flow's truth for a fill_id: its behaviour.
.qt.qetl.segment.truth:{[fill_id] `$3#'fill_id}

/ The label each behaviour of invented flow was given: behaviour -> label (the first of each).
.qt.qetl.segment.label_of:{[rows]
    t:0!select label:first label by truth:.qt.qetl.segment.truth fill_id from rows;
    exec truth!label from t}

/ --- the three behaviours are recovered --------------------------------------------------------------------------------------------

.qt.qetl.segment.test_three_behaviours_come_out_as_three_segments_under_the_labels_their_curves_earn:{[t]
    r:.qetl.segment.demo[];
    rows:r`rows;
    m:r`model;
    .qunit.assertEquals[count rows;180;"every trade of the window is assigned"];
    .qunit.assertEquals[m`k;3;"the silhouette chose three of the candidates 2 to 5"];
    .qunit.assertEquals[m`ks;2 3 4 5;"and the candidates it chose between are recorded"];
    .qunit.assertEquals[max m`silhouettes;m`silhouette;"with the silhouette it was chosen at"];
    .qunit.assertEquals[first where m[`silhouettes]=max m`silhouettes;1;"three is the best of 2 3 4 5"];
    groups:select n:count i by truth:.qt.qetl.segment.truth fill_id, segment, label from rows;
    .qunit.assertEquals[count groups;3;"each behaviour is in exactly one segment, and no segment holds two behaviours"];
    .qunit.assertEquals[exec n from groups;3#60;"all sixty trades of each"];
    got:.qt.qetl.segment.label_of rows;
    .qunit.assertEquals[got`ins`spk`noi;`informed`fast_reverting`noise;"informed drift, spike and revert, noise - each named for its curve"];
    .qunit.assertEquals[asc m`labels;asc `informed`fast_reverting`noise;"the model names its three segments so"];
    / the invariant, not a count: the fit's entities depend on the generated flow, which a seeded \S draws differently on another q
    .qunit.assertEquals[sum m`sizes;m`n_fit;"the fit's segment sizes add to its entities"];
    .qt.support.assertApprox[sum m`share;1f;1e-9;"and its notional shares to one"]};

.qt.qetl.segment.test_the_centroid_curves_are_the_curves_the_flow_was_built_from:{[t]
    r:.qetl.segment.demo[];
    mr:.qetl.segment.model_rows r`model;
    curve:select segment, label, column, centroid from mr where feature=`markout_curve;
    by_label:{[c;l] exec centroid from c where label=l}[curve];
    inf:by_label `informed;
    spk:by_label `fast_reverting;
    noi:by_label `noise;
    .qunit.assertEquals[count each (inf;spk;noi);4 4 4;"a centroid value at each of the four horizons"];
    .qunit.assertTrue[all (1_ inf)>-1_ inf;"informed drift keeps growing with the horizon"];
    .qunit.assertTrue[(last inf)>3f;"and is several volatilities up by two minutes"];
    .qunit.assertTrue[(max spk)>1f;"a spike is a real move"];
    .qunit.assertTrue[(spk 0)>last spk;"and is given back by the end"];
    .qunit.assertTrue[(last spk)<0.3*max spk;"most of it"];
    .qunit.assertTrue[all 0.5>abs noi;"noise never moves half a volatility"]};

.qt.qetl.segment.test_the_recovery_holds_for_other_draws_of_the_same_flow:{[t]
    / a method that happened to separate one draw would not be a recovery
    ok:{[seed]
        r:.qetl.segment.run[`public_trade_curve;.qf.demo.flow_markouts[60;seed;2026.09.16D00:00:00];.qf.demo.flow_markouts[60;seed+100;2026.09.17D00:00:00];2026.09.17D00:00:00;2026.09.18D00:00:00];
        rows:r`rows;
        got:.qt.qetl.segment.label_of rows;
        pure:(count select by truth:.qt.qetl.segment.truth fill_id, segment from rows)=3;
        pure and (3=(r`model)`k) and (got`ins`spk`noi)~`informed`fast_reverting`noise} each seeds:31 47 59 3 20 42 4 11 21 38 7 15;
    .qunit.assertEquals[ok;(count seeds)#1b;"every draw, a recovery of three segments (draws that gave two on PeachQ v0.94 or KDB-X with one k-means start, #3531)"]};

.qt.qetl.segment.test_a_row_is_distance_margin_and_confidence_from_its_centroid:{[t]
    rows:(.qetl.segment.demo[])`rows;
    .qunit.assertTrue[all rows[`distance]>=0f;"a distance is not negative"];
    .qunit.assertTrue[all rows[`margin]>=0f;"the nearest is no further than the second"];
    .qunit.assertTrue[all (rows[`confidence]>=0f) and rows[`confidence]<=1f;"a confidence is a share"];
    / confidence = 1 - nearest / second, and second = nearest + margin
    .qt.support.assertApprox[rows`confidence;1f-(rows`distance)%(rows`distance)+rows`margin;1e-9;"the confidence is worked from the distances"];
    .qunit.assertTrue[0.5<avg rows`confidence;"well separated flow is assigned with confidence"]};

/ --- tiers, on known thresholds ---------------------------------------------------------------------------------------------------

.qt.qetl.segment.test_tiers_cut_a_feature_at_declared_thresholds:{[t]
    .qt.qetl.segment.declare[`eg_tiers;`model`label!(`name`params!(`tiers;`column`edges!(`size_log;log 100 1000f));`name`params!(`named;enlist[`names]!enlist `small`medium`large))];
    notionals:50 100 500 1000 5000f;
    tr:.qt.qetl.segment.notional_trades[`a;2026.09.16D00:00:00;til 5;notionals;"t"];
    long:.qt.qetl.segment.long_rows[tr;.qt.qetl.segment.one_horizon];
    prep:.qetl.segment.prepare[`eg_tiers;long;2026.09.17D00:00:00;0Wp];
    f:.qetl.segment.fit[`eg_tiers;prep;2026.09.10D00:00:00;2026.09.17D00:00:00];
    a:.qetl.segment.assign[f`model;prep];
    .qunit.assertEquals[a`segment;0 1 1 2 2;"below the first edge, at it, between, at the second, above (edges are half-open: [a;b))"];
    .qunit.assertEquals[a`label;`small`medium`medium`large`large;"named in order"];
    / the margin is the distance to the nearest edge, in the log units the feature is in
    expected:{min abs x-log 100 1000f} each log notionals;
    .qt.support.assertApprox[a`margin;expected;1e-12;"the distance to the nearest edge"];
    .qt.support.assertApprox[a`confidence;expected%expected+1f;1e-12;"margin / (margin + softness), softness 1"];
    .qunit.assertTrue[all null a`distance;"a tier has no centroid to be a distance from"];
    .qunit.assertEquals[(f`model)`sizes;1 2 2;"sizes of the three tiers"];
    .qunit.assertEquals[(f`model)`k;3;"three tiers from two edges"]};

.qt.qetl.segment.test_tiers_need_no_toolkit:{[t]
    .qt.qetl.segment.declare[`eg_tiers_alone;()!()];
    tr:.qt.qetl.segment.notional_trades[`a;2026.09.16D00:00:00;til 4;50 100 500 5000f;"t"];
    prep:.qetl.segment.prepare[`eg_tiers_alone;.qt.qetl.segment.long_rows[tr;.qt.qetl.segment.one_horizon];2026.09.17D00:00:00;0Wp];
    .qetl.segment.ml.root:"lib/no_such_toolkit";
    f:.qetl.segment.fit[`eg_tiers_alone;prep;2026.09.10D00:00:00;2026.09.17D00:00:00];
    .qunit.assertEquals[(f`model)`k;2;"a rule-based model runs where lib/ml is absent"]};

/ --- the toolkit is lib/ml's, and refused by name where it is absent -------------------------------------------------------------

.qt.qetl.segment.test_kmeans_without_the_toolkit_is_refused_by_name:{[t]
    p:.qetl.segment.prepare[`public_trade_curve;.qf.demo.flow_markouts[40;5;2026.09.16D00:00:00];2026.09.17D00:00:00;2026.09.17D00:00:00];
    .qetl.segment.ml.root:"lib/no_such_toolkit";
    .qunit.assertThrows[.qetl.segment.ml.require;`kmeans;"segment: model kmeans needs lib/ml*";"the model and the toolkit, by name"];
    msg:last .[{.qetl.segment.ml.require x;(1b;"")};enlist `kmeans;{(0b;x)}];
    .qunit.assertTrue[msg like "*lib/no_such_toolkit/ml/ml.q*";"naming the file that is not there"];
    .qunit.assertEquals[.qetl.segment.ml.missing[];.qetl.segment.ml.root,/:"/",/:.qetl.segment.ml.files;"every file it would need is missing"];
    / a fit asks for it too, by the same refusal
    .qunit.assertThrows[.qetl.segment.fit[`public_trade_curve;p;2026.09.10D00:00:00];2026.09.17D00:00:00;"segment: model kmeans needs lib/ml*";"fit asks for lib/ml"]};

.qt.qetl.segment.test_the_toolkit_is_looked_for_under_uqf_root:{[t]
    saved:getenv`UQF_ROOT;
    setenv[`UQF_ROOT;"/some/home"];
    .qetl.segment.ml.root:"lib/ml";
    m:.qetl.segment.ml.missing[];
    setenv[`UQF_ROOT;saved];
    .qunit.assertTrue[all m like "/some/home/lib/ml/*";"a relative root is read under UQF_ROOT, not the working directory (#3563)"]};

.qt.qetl.segment.test_the_toolkit_is_found_once_it_is_where_the_root_says:{[t]
    .qetl.segment.ml.root:"lib/ml";
    .qunit.assertEquals[.qetl.segment.ml.missing[];();"nothing missing from a checkout"];
    .qunit.assertTrue[.qetl.segment.ml.require `kmeans;"loaded"];
    .qunit.assertTrue[`fit in key `.ml.clust.kmeans;"k-means is the toolkit's"];
    .qunit.assertTrue[`silhouette in key `.ml.clust;"and so is the silhouette"];
    .qunit.assertFalse[`e in key `.p;"the placeholder bridge ml.q needed is taken out again"]};

/ --- the entities, the window and the statistics -----------------------------------------------------------------------------------

/ Venue a: trades of notional 100 and 10000; venue b: one of 1000; venue c: three of 1000, 1000 and 100000. Prices 100.
.qt.qetl.segment.venue_flow:{[]
    t0:2026.09.17D09:00:00;
    a:.qt.qetl.segment.notional_trades[`a;t0;0 10;100 10000f;"a"];
    b:.qt.qetl.segment.notional_trades[`b;t0;5;enlist 1000f;"b"];
    c:.qt.qetl.segment.notional_trades[`c;t0;20 30 40;1000 1000 100000f;"c"];
    .qt.qetl.segment.long_rows[a,b,c;.qt.qetl.segment.one_horizon]}

.qt.qetl.segment.test_a_venue_with_too_few_trades_is_set_aside_and_counted:{[t]
    .qt.qetl.segment.declare[`eg_venue;`entity`window`min_sample`model`label!(`venue;`name`params!(`trailing;enlist[`span]!enlist 1D);2;`name`params!(`tiers;`column`edges!(`size_log;enlist log 1000f));`name`params!(`named;enlist[`names]!enlist `small`large))];
    p:.qetl.segment.prepare[`eg_venue;.qt.qetl.segment.venue_flow[];2026.09.17D12:00:00;0Wp];
    .qunit.assertEquals[(p`entities)`venue;`a`c;"b has one trade, the least is two"];
    .qunit.assertEquals[p`insufficient;1;"and it is counted, not dropped quietly"];
    .qunit.assertEquals[(p`entities)`n_trades;2 3;"trades that count, per venue"];
    .qunit.assertEquals[p`seen;6;"six trades seen"];
    .qunit.assertEquals[(p`entities)`source_time;2026.09.17D09:10:00 2026.09.17D09:40:00;"an entity is as recent as its last trade"]};

.qt.qetl.segment.test_a_trades_notional_is_its_weight_in_an_entitys_feature:{[t]
    .qt.qetl.segment.declare[`eg_venue_w;`entity`window`min_sample`model`label!(`venue;`name`params!(`trailing;enlist[`span]!enlist 1D);1;`name`params!(`tiers;`column`edges!(`size_log;enlist log 1000f));`name`params!(`named;enlist[`names]!enlist `small`large))];
    .qt.qetl.segment.declare[`eg_venue_e;`entity`window`min_sample`weighting`model`label!(`venue;`name`params!(`trailing;enlist[`span]!enlist 1D);1;`equal;`name`params!(`tiers;`column`edges!(`size_log;enlist log 1000f));`name`params!(`named;enlist[`names]!enlist `small`large))];
    long:.qt.qetl.segment.venue_flow[];
    weighted:(.qetl.segment.prepare[`eg_venue_w;long;2026.09.17D12:00:00;0Wp])`entities;
    equal:(.qetl.segment.prepare[`eg_venue_e;long;2026.09.17D12:00:00;0Wp])`entities;
    / venue a: 100 and 10000. By notional: (100 ln 100 + 10000 ln 10000) / 10100. Equally: (ln 100 + ln 10000) / 2 = ln 1000
    wa:((100*log 100f)+10000*log 10000f)%10100f;
    .qt.support.assertApprox[(select from weighted where venue=`a)`size_log;enlist wa;1e-12;"weighted by notional, the large trade is almost all of it"];
    .qt.support.assertApprox[(select from equal where venue=`a)`size_log;enlist log 1000f;1e-12;"equally, the mean of the logs"];
    .qunit.assertTrue[wa>log 1000f;"the weights moved it toward the large trade"];
    .qt.support.assertApprox[(select from weighted where venue=`a)`notional;enlist 10100f;1e-9;"an entity's notional is the sum of its trades'"]};

.qt.qetl.segment.test_a_small_sample_is_shrunk_toward_the_population_by_n_over_n_plus_k:{[t]
    .qt.qetl.segment.declare[`eg_venue_s;`entity`window`min_sample`shrink`weighting`model`label!(`venue;`name`params!(`trailing;enlist[`span]!enlist 1D);1;3f;`equal;`name`params!(`tiers;`column`edges!(`size_log;enlist log 1000f));`name`params!(`named;enlist[`names]!enlist `small`large))];
    p:(.qetl.segment.prepare[`eg_venue_s;.qt.qetl.segment.venue_flow[];2026.09.17D12:00:00;0Wp])`entities;
    / equal weights: the population mean is the mean of all six trades' logs; venue b has one trade
    notionals:100 10000 1000 1000 1000 100000f;
    pop:avg log notionals;
    b:(select from p where venue=`b)`size_log;
    .qt.support.assertApprox[b;enlist ((1*log 1000f)+3*pop)%4f;1e-12;"one trade against a prior worth three: 1/4 of its own, 3/4 of the population"];
    a:(select from p where venue=`a)`size_log;
    .qt.support.assertApprox[a;enlist ((2*log 1000f)+3*pop)%5f;1e-12;"two trades: 2/5 of its own"];
    c:(select from p where venue=`c)`size_log;
    own_c:avg log 1000 1000 100000f;
    .qt.support.assertApprox[c;enlist ((3*own_c)+3*pop)%6f;1e-12;"three trades: half and half"]};

.qt.qetl.segment.test_the_window_weights_trades_by_their_age:{[t]
    trailing:(first .qetl.segment.windows `trailing)`fn;
    decay:(first .qetl.segment.windows `exp_decay)`fn;
    single:(first .qetl.segment.windows `single)`fn;
    ages:0D00:59 0D01:00 0D01:01 -0D00:01;
    .qunit.assertEquals[trailing[ages;enlist[`span]!enlist 1D01];1 1 1 0f;"inside the span, at its edge, and (a trade from the future is no part of the window) not"];
    .qunit.assertEquals[trailing[ages;enlist[`span]!enlist 0D01];1 1 0 0f;"a span of one hour"];
    d:decay[0D00:00 0D01:00 0D02:00 0D03:00;enlist[`halflife]!enlist 0D01];
    .qt.support.assertApprox[d;1 0.5 0.25 0.125;1e-12;"each half-life halves it"];
    .qunit.assertEquals[single[3#0D00:05;()!()];1 1 1f;"one trade is itself"]};

.qt.qetl.segment.test_burstiness_of_a_metronome_is_minus_one_and_of_bursts_is_positive:{[t]
    .qt.qetl.segment.declare[`eg_burst;`entity`features`window`model`label!(`venue;`burstiness`size;`name`params!(`trailing;enlist[`span]!enlist 1D);`name`params!(`tiers;`column`edges!(`burstiness;enlist 0f));`name`params!(`named;enlist[`names]!enlist `regular`bursty))];
    t0:2026.09.17D09:00:00;
    a:.qt.qetl.segment.notional_trades[`a;t0;0 1 2 3 4 5;6#1000f;"a"];
    b:.qt.qetl.segment.notional_trades[`b;t0;0 1 2 3 4 5 6 7 8 9 100;11#1000f;"b"];
    p:(.qetl.segment.prepare[`eg_burst;.qt.qetl.segment.long_rows[a,b;.qt.qetl.segment.one_horizon];2026.09.17D12:00:00;0Wp])`entities;
    ba:first (select from p where venue=`a)`burstiness;
    bb:first (select from p where venue=`b)`burstiness;
    .qunit.assertEquals[ba;-1f;"a trade a minute is a metronome"];
    gaps:60f*1 1 1 1 1 1 1 1 1 91f;
    s:sqrt avg (gaps-avg gaps)*gaps-avg gaps;
    .qt.support.assertApprox[bb;(s-avg gaps)%s+avg gaps;1e-12;"nine minutes of trades and then an hour and a half of none"];
    .qunit.assertTrue[bb>0f;"which is bursty"]};

/ --- no look-ahead --------------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.test_a_fit_window_that_reaches_the_window_assigned_is_refused:{[t]
    fit_rows:.qf.demo.flow_markouts[40;5;2026.09.16D00:00:00];
    late:.qf.demo.flow_markouts[10;6;2026.09.17D00:00:00];
    .qunit.assertThrows[.qetl.segment.run[`public_trade_curve;fit_rows,late;late;2026.09.17D00:00:00];2026.09.18D00:00:00;"segment: look-ahead - the fit window holds a trade at 2026.09.17D*";"a trade in the window itself"];
    / a trade exactly at the start is the window's
    edge:update source_time:2026.09.17D00:00:00 from 1#fit_rows;
    .qunit.assertThrows[.qetl.segment.run[`public_trade_curve;fit_rows,edge;late;2026.09.17D00:00:00];2026.09.18D00:00:00;"segment: look-ahead*";"exactly at the start is the window's"]};

/ The model records the window it was fitted on as the fit_span before the window assigned: a fit row older than that is refused, not
/ fitted on under a window the model then misreports (#3197).
.qt.qetl.segment.test_a_fit_row_before_the_fit_span_is_refused:{[t]
    old:.qf.demo.flow_markouts[60;11;2026.08.01D00:00:00];
    today:.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];
    .qunit.assertThrows[.qetl.segment.run[`public_trade_curve;old;today;2026.09.17D00:00:00];2026.09.18D00:00:00;
        "segment: the fit window starts at 2026.09.10D00:00:00.000000000 (7D00:00:00.000000000 before the window assigned) and holds a trade at 2026.08.01D*";
        "a fit a month before the window is not a fit of the week before it"];
    m:(.qetl.segment.demo[])`model;
    .qunit.assertEquals[m`fit_from`fit_to;2026.09.10D00:00:00 2026.09.17D00:00:00;"rows within the fit_span fit as before"]};

.qt.qetl.segment.test_a_trade_whose_curve_runs_into_the_window_is_not_fitted_on:{[t]
    / the last horizon is two minutes: a trade at 23:58:30 is marked out at 00:00:30, inside the window, and has to stay out of the fit
    base:.qetl.segment.eg_markouts[2026.09.16D00:00:00;36];
    ids:exec distinct fill_id from base;
    pushed:update source_time:2026.09.16D23:58:30 from base where fill_id in enlist first ids;
    exact:update source_time:2026.09.16D23:58:00 from base where fill_id in enlist ids 1;
    start:2026.09.17D00:00:00;
    .qunit.assertEquals[.qetl.segment.fit_size[`public_trade_curve;base;start];36;"every trade of the flow was complete by midnight"];
    .qunit.assertEquals[.qetl.segment.fit_size[`public_trade_curve;pushed;start];35;"the one that is not, is out"];
    .qunit.assertEquals[.qetl.segment.fit_size[`public_trade_curve;exact;start];35;"a trade whose last horizon lands exactly on the start reads a price at the window's first instant, so it is out: complete strictly before it"]};

.qt.qetl.segment.test_the_model_is_the_same_whatever_the_assigned_window_holds:{[t]
    fit_rows:.qf.demo.flow_markouts[60;11;2026.09.16D00:00:00];
    one:.qetl.segment.run[`public_trade_curve;fit_rows;.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];2026.09.17D00:00:00;2026.09.18D00:00:00];
    two:.qetl.segment.run[`public_trade_curve;fit_rows;.qf.demo.flow_markouts[90;77;2026.09.17D00:00:00];2026.09.17D00:00:00;2026.09.18D00:00:00];
    wild:update move:move*1000f from .qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];
    three:.qetl.segment.run[`public_trade_curve;fit_rows;wild;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[two`model_id;one`model_id;"a different window assigned, the same model"];
    .qunit.assertEquals[three`model_id;one`model_id;"and a window of absurd moves"];
    .qunit.assertEquals[two`model;one`model;"down to every centroid"]};

.qt.qetl.segment.test_every_row_was_assigned_by_a_model_fitted_before_its_window:{[t]
    r:.qetl.segment.demo[];
    rows:r`rows;
    .qunit.assertTrue[all rows[`fit_to]<=rows`bar_start;"fit_to is never after the bar_start"];
    .qunit.assertTrue[all rows[`source_time]>=rows`bar_start;"and no trade is before the window it is assigned in"];
    .qunit.assertEquals[(r`model)`fit_to;first rows`fit_to;"the row names the window its model was fitted on"];
    .qunit.assertTrue[all rows[`time]>rows`source_time;"a row is known when its furthest horizon has passed, not before"];
    .qunit.assertEquals[(rows`time)-rows`source_time;(count rows)#last .qf.demo.flow_horizons;"exactly the furthest horizon after the trade"]};

/ --- a stored model assigns as the fitted one does ---------------------------------------------------------------------------------

.qt.qetl.segment.test_a_stored_model_assigns_exactly_as_the_fitted_one_does:{[t]
    r:.qetl.segment.demo[];
    ids:.qetl.segment.pin_models enlist r`model_id;
    .qunit.assertEquals[ids;enlist r`model_id;"recorded"];
    loaded:.qetl.segment.load_model r`model_id;
    .qunit.assertEquals[loaded;r`model;"read back, the model is the one that was fitted"];
    a:.qetl.segment.assign[loaded;r`prep];
    fitted_a:.qetl.segment.assign[r`model;r`prep];
    .qunit.assertEquals[a;fitted_a;"and assigns the same, row for row"];
    .qunit.assertEquals[a`segment;(r`rows)`segment;"as the rows that were published say"];
    .qunit.assertEquals[.qetl.segment.pin_models enlist r`model_id;enlist r`model_id;"recording it again is no change"]};

.qt.qetl.segment.test_a_model_is_a_long_table_of_centroids_per_segment_and_column:{[t]
    m:(.qetl.segment.demo[])`model;
    mr:.qetl.segment.model_rows m;
    d:count m`columns;
    .qunit.assertEquals[count mr;3*d;"a row per segment and column"];
    .qunit.assertEquals[distinct mr`column;m`columns;"every column the model reads"];
    / the centroids are in the columns' own units: each segment's rows are its raw centroid, and standardising it gives the model's own coordinates back
    .qunit.assertEquals[raze m`centroids_raw;mr`centroid;"the table is the model's centroids, segment by segment"];
    z:{[m;c] (m`weights)*.qf.math.zscore_apply[`mean`scale!(m`mean;m`scale);c]}[m] each m`centroids_raw;
    .qt.support.assertApprox[raze z;raze m`centroids;1e-9;"standardised, a published centroid is the model's own"]};

.qt.qetl.segment.test_a_window_with_other_horizons_than_the_model_is_refused:{[t]
    r:.qetl.segment.demo[];
    other:select from .qf.demo.flow_markouts[40;5;2026.09.17D00:00:00] where horizon<>0D00:00:05;
    p:.qetl.segment.prepare[`public_trade_curve;other;2026.09.18D00:00:00;0Wp];
    .qunit.assertThrows[.qetl.segment.assign[r`model];p;"segment: the model was fitted on horizons*";"a curve of other horizons is not comparable"]};

/ --- the publish guard --------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.test_the_guard_records_models_before_rows_naming_them_and_refuses_a_row_without_a_label:{[t]
    r:.qetl.segment.demo[];
    .qetl.segment.pin[`public_trade_curve;"test"];
    .qunit.assertEquals[count .qetl.segment.check_rows r`rows;0;"clean rows, and the guard recorded the model they name"];
    .qunit.assertEquals[.qetl.segment.load_model r`model_id;r`model;"which is now durable"];
    rows0:r`rows;
    bad:update label:` from rows0 where i<3;
    f:.qetl.segment.check_rows bad;
    .qunit.assertEquals[f`check;enlist `unlabelled;"a row without a label"];
    .qunit.assertTrue[(first f`detail) like "3 row(s) without a label";"counted"];
    foreign:update model_id:`flow_model_0000000000000000 from rows0;
    gone:.qetl.segment.check_rows foreign;
    .qunit.assertEquals[gone`check;enlist `snapshot_unpinned;"a model this process never fitted cannot be recorded for its rows"]};

/ --- config_id: a changed part is a new id ---------------------------------------------------------------------------------------------

.qt.qetl.segment.base_declaration:{[]
    `entity`features`window`model`label`input!(`trade;`markout_curve`size;`single;`name`params!(`kmeans;enlist[`k]!enlist 3);`name`params!(`curve_shape;(`symbol$())!());`crypto_markout)}

.qt.qetl.segment.id_of:{[changes]
    .qetl.segment.define[`eg_id;.qt.qetl.segment.base_declaration[],changes];
    .qetl.segment.config_id `eg_id}

.qt.qetl.segment.test_config_id_changes_with_any_part:{[t]
    base:.qt.qetl.segment.id_of ()!();
    .qunit.assertTrue[base like "flow_segmentation_*";"named for what it is"];
    variants:(
        enlist[`features]!enlist `markout_curve`size`aggressor;
        enlist[`features]!enlist enlist `markout_curve;
        enlist[`features]!enlist `size`markout_curve;
        enlist[`features]!enlist (`name`params!(`markout_curve;enlist[`vol_shrink]!enlist 5f);`size);
        enlist[`model]!enlist `name`params!(`kmeans;enlist[`k]!enlist 4);
        enlist[`model]!enlist `name`params!(`kmeans;enlist[`k]!enlist 2 3 4);
        enlist[`model]!enlist `name`params!(`kmeans;`k`seed!(3;8));
        enlist[`label]!enlist `name`params!(`curve_shape;enlist[`noise_below]!enlist 0.4);
        enlist[`label]!enlist `name`params!(`curve_shape;enlist[`retain_min]!enlist 0.9);
        enlist[`input]!enlist `crypto_trade_markout;
        enlist[`weights]!enlist enlist[`markout_curve]!enlist 2f;
        enlist[`fit_span]!enlist 14D;
        enlist[`min_fit]!enlist 40);
    ids:.qt.qetl.segment.id_of each variants;
    .qunit.assertEquals[count distinct base,ids;1+count ids;"every change is a new id, and no two changes share one"];
    / the parts that depend on the entity: a venue and its window
    venue:.qt.qetl.segment.id_of `entity`window`features`model`label!(`venue;`name`params!(`trailing;enlist[`span]!enlist 1D);enlist `size;`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`name`params!(`named;enlist[`names]!enlist `a`b));
    window:.qt.qetl.segment.id_of `entity`window`features`model`label!(`venue;`name`params!(`trailing;enlist[`span]!enlist 2D);enlist `size;`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`name`params!(`named;enlist[`names]!enlist `a`b));
    decay:.qt.qetl.segment.id_of `entity`window`features`model`label!(`venue;`name`params!(`exp_decay;enlist[`halflife]!enlist 1D);enlist `size;`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`name`params!(`named;enlist[`names]!enlist `a`b));
    shrink:.qt.qetl.segment.id_of `entity`window`features`model`label`shrink`min_sample!(`venue;`name`params!(`trailing;enlist[`span]!enlist 1D);enlist `size;`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`name`params!(`named;enlist[`names]!enlist `a`b);2f;5);
    equal:.qt.qetl.segment.id_of `entity`window`features`model`label`weighting!(`venue;`name`params!(`trailing;enlist[`span]!enlist 1D);enlist `size;`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`name`params!(`named;enlist[`names]!enlist `a`b);`equal);
    .qunit.assertEquals[count distinct base,venue,window,decay,shrink,equal;6;"another entity, window, window parameter, kind of window, shrink or weighting is another configuration"]};

.qt.qetl.segment.test_config_id_is_the_declarations_and_not_the_order_or_the_wording:{[t]
    base:.qt.qetl.segment.id_of ()!();
    .qunit.assertEquals[.qt.qetl.segment.id_of `input`label`model`window`features`entity!(`crypto_markout;`name`params!(`curve_shape;(`symbol$())!());`name`params!(`kmeans;enlist[`k]!enlist 3);`single;`markout_curve`size;`trade);base;"the order a declaration was written in"];
    .qunit.assertEquals[.qt.qetl.segment.id_of `label`model`window!(`curve_shape;`name`params!(`kmeans;enlist[`k]!enlist 3);`name`params!(`single;()!()));base;"a part as its bare name, or with empty params"];
    .qunit.assertEquals[.qt.qetl.segment.id_of enlist[`model]!enlist `name`params!(`kmeans;`k`seed`max_silhouette!(3;7;2000));base;"a default stated or left out"];
    .qunit.assertEquals[.qt.qetl.segment.id_of enlist[`min_fit]!enlist 30;base;"an optional key at its default"];
    shipped:.qetl.segment.def `public_trade_curve;
    .qunit.assertEquals[shipped`config_id;.qetl.snapshot.id_of[`flow_segmentation;shipped`spec];"the shipped one's id is the digest of what it declares"]};

.qt.qetl.segment.test_a_part_revised_is_a_new_configuration:{[t]
    base:.qt.qetl.segment.id_of ()!();
    saved:.qetl.segment.features;
    f:first saved`size;
    .qetl.segment.features[`size]:enlist @[f;`revision;:;2];
    revised:.qt.qetl.segment.id_of ()!();
    .qetl.segment.features:saved;
    .qunit.assertTrue[not revised~base;"the code behind a name changed: the rows made by it are not the old rows"];
    .qunit.assertEquals[.qt.qetl.segment.id_of ()!();base;"and put back, the old id is the old id"]};

/ --- refusals, by name -------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.refuses:{[changes;pattern;msg]
    .qunit.assertThrows[.qetl.segment.define[`eg_refused];.qt.qetl.segment.base_declaration[],changes;pattern;msg]}

.qt.qetl.segment.test_a_segmentation_naming_something_unregistered_is_refused_by_that_name:{[t]
    .qt.qetl.segment.refuses[enlist[`entity]!enlist `client;"segment: entity client is not registered - registered: *";"an entity"];
    .qt.qetl.segment.refuses[enlist[`features]!enlist `markout_curve`mystery;"segment: feature mystery is not registered*";"a feature"];
    .qt.qetl.segment.refuses[enlist[`window]!enlist `fortnightly;"segment: window fortnightly is not registered*";"a window"];
    .qt.qetl.segment.refuses[enlist[`model]!enlist `forest;"segment: model forest is not registered*";"a model"];
    .qt.qetl.segment.refuses[enlist[`label]!enlist `vibes;"segment: label vibes is not registered*";"a label"];
    .qunit.assertThrows[.qetl.segment.config_id;`eg_never;"segment: eg_never is not a registered segmentation - registered: *";"a segmentation that was never declared"]};

.qt.qetl.segment.test_a_missing_or_unknown_key_is_refused_naming_every_one:{[t]
    d:`entity`features!(`trade;`size);
    .qunit.assertThrows[.qetl.segment.define[`eg_refused];d;"segment: eg_refused is missing window, model, label, input";"all that is missing, together"];
    .qunit.assertThrows[.qetl.segment.define[`eg_refused];.qt.qetl.segment.base_declaration[],`colour`mood!`red`low;"segment: eg_refused declares colour, mood, which a segmentation does not take - the keys are entity*";"every key it does not know"]};

.qt.qetl.segment.test_a_part_with_a_parameter_it_does_not_have_or_of_the_wrong_type_is_refused:{[t]
    .qt.qetl.segment.refuses[enlist[`model]!enlist `name`params!(`kmeans;enlist[`trees]!enlist 3);"segment: model kmeans has no parameter trees";"a parameter that is not there"];
    .qt.qetl.segment.refuses[enlist[`model]!enlist `name`params!(`kmeans;enlist[`k]!enlist 3.5);"segment: model kmeans's parameter k must have the type of its default";"a float for a count"];
    .qt.qetl.segment.refuses[enlist[`model]!enlist `name`params!(`kmeans;enlist[`k]!enlist 1);"segment: model kmeans: k must be 2 or more";"the model's own check"];
    .qt.qetl.segment.refuses[enlist[`label]!enlist `name`params!(`curve_shape;`retain_min`revert_max!(0.4;0.6));"segment: label curve_shape: revert_max must not exceed retain_min";"the label's own check"];
    .qt.qetl.segment.refuses[enlist[`label]!enlist `name`params!(`curve_shape;enlist[`revert_max]!enlist 0n);"segment: label curve_shape: retain_min and revert_max must not be null";"a null revert_max never fires"];
    .qt.qetl.segment.refuses[enlist[`label]!enlist `name`params!(`curve_shape;enlist[`noise_below]!enlist -1f);"segment: label curve_shape: noise_below must be zero or more";"a floor below zero"];
    .qt.qetl.segment.refuses[enlist[`features]!enlist enlist `name`params!(`markout_curve;enlist[`vol_shrink]!enlist -1f);"segment: feature markout_curve: vol_shrink must be zero or more";"the feature's own check"];
    .qt.qetl.segment.refuses[enlist[`label]!enlist `name`colour!(`curve_shape;`red);"segment: a label has no key colour - only `name and `params";"a part's own keys"]};

.qt.qetl.segment.test_parts_that_do_not_fit_each_other_are_refused_by_the_pair:{[t]
    many:`entity`window`model`label!(`venue;`name`params!(`trailing;enlist[`span]!enlist 1D);`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`name`params!(`named;enlist[`names]!enlist `a`b));
    .qt.qetl.segment.refuses[enlist[`features]!enlist `markout_curve`burstiness;"segment: eg_refused feature burstiness needs an entity of many trades, and trade is one trade";"a feature of many trades on one trade"];
    .qt.qetl.segment.refuses[enlist[`window]!enlist `name`params!(`trailing;enlist[`span]!enlist 1D);"segment: eg_refused window trailing is for an entity of many trades, and trade is one trade";"a window of many on one trade"];
    .qt.qetl.segment.refuses[many,enlist[`window]!enlist `single;"segment: eg_refused window single is for one trade, and venue is many trades";"the one-trade window on many"];
    .qt.qetl.segment.refuses[enlist[`features]!enlist enlist `venue;"segment: eg_refused needs a feature that is measured*";"features that only describe"];
    .qt.qetl.segment.refuses[enlist[`features]!enlist `size`size;"segment: eg_refused names a feature twice";"a feature twice"];
    .qt.qetl.segment.refuses[`features`label!(enlist `size;`name`params!(`curve_shape;(`symbol$())!()));"segment: eg_refused label curve_shape reads the markout curve, and no feature is markout_curve";"a label that reads a curve nobody measured"];
    .qt.qetl.segment.refuses[`model`label!(`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`curve_shape);"segment: eg_refused label curve_shape reads centroids, and model tiers has none";"a label of centroids over a rule"];
    .qt.qetl.segment.refuses[`model`label!(`name`params!(`tiers;`column`edges!(`size_log;0 1f));`name`params!(`named;enlist[`names]!enlist `a`b));"segment: eg_refused label named names 2 segments, and model tiers makes 3";"names for the wrong number of tiers"]};

.qt.qetl.segment.test_a_segmentations_statistics_are_held_to_what_they_mean:{[t]
    .qt.qetl.segment.refuses[enlist[`min_sample]!enlist 5;"segment: eg_refused min_sample, shrink and weighting need an entity of many trades, and trade is one trade";"a least sample of one trade"];
    .qt.qetl.segment.refuses[enlist[`shrink]!enlist 2f;"segment: eg_refused min_sample, shrink and weighting need an entity of many trades*";"shrinking one trade"];
    .qt.qetl.segment.refuses[enlist[`weighting]!enlist `equal;"segment: eg_refused min_sample, shrink and weighting need an entity of many trades*";"weighting one trade: the weights of one trade are not a choice"];
    .qt.qetl.segment.refuses[enlist[`weighting]!enlist `volume;"segment: eg_refused weighting must be `notional or `equal";"a weighting that is not one"];
    .qt.qetl.segment.refuses[enlist[`weights]!enlist enlist[`aggressor]!enlist 2f;"segment: eg_refused weights name aggressor which is not one of its features";"a weight on a feature it does not have"];
    .qt.qetl.segment.refuses[enlist[`weights]!enlist enlist[`size]!enlist 0f;"segment: eg_refused weights must be positive";"a weight of nothing"];
    .qt.qetl.segment.refuses[enlist[`fit_span]!enlist 0D;"segment: eg_refused fit_span must be a positive, finite timespan";"a fit window of nothing"];
    .qt.qetl.segment.refuses[enlist[`input]!enlist `;"segment: eg_refused input must be the non-null name*";"no input"];
    .qt.qetl.segment.refuses[`model`min_fit!(`name`params!(`kmeans;enlist[`k]!enlist 2 3 4 5);3);"segment: eg_refused min_fit 3 is below the 6 entities model kmeans needs to fit";"a fit that cannot hold its largest k"]};

/ The source reads the fit_span before a window and nothing older: a window that reaches further back was accepted, and judged its
/ entities over less history than its config_id names.
.qt.qetl.segment.test_a_window_longer_than_the_fit_span_is_refused:{[t]
    many:{[w;span] `entity`features`model`label`window`fit_span!(`venue;enlist `size;`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`name`params!(`named;enlist[`names]!enlist `a`b);w;span)};
    trail:`name`params!(`trailing;enlist[`span]!enlist 5D);
    decay:`name`params!(`exp_decay;enlist[`halflife]!enlist 5D);
    .qt.qetl.segment.refuses[many[trail;1D];"segment: eg_refused window trailing needs 5D00:00:00.000000000 of history, and fit_span 1D00:00:00.000000000 is all that is read*";"a span the read does not cover"];
    .qt.qetl.segment.refuses[many[decay;1D];"segment: eg_refused window exp_decay needs 5D00:00:00.000000000 of history*";"a half-life the read does not cover"];
    .qunit.assertTrue[all {[d] .qt.qetl.segment.id_of[d] like "flow_segmentation_*"} each many[;5D] each (trail;decay);"a fit_span as long as the window covers it"];
    .qunit.assertThrows[.qetl.segment.add_window[`eg_w];`many`defaults`revision`check`fn`reach!(1b;(`symbol$())!();1;(::);{[age;p] age};7D);"segment: window eg_w's reach must be a function of the params";"a reach that is not a function"]};

/ #3262: a weight on a describing feature was accepted, ignored by the fit, and changed the config_id.
.qt.qetl.segment.test_a_weight_on_a_describing_feature_is_refused:{[t]
    .qt.qetl.segment.refuses[`features`weights!(`markout_curve`size`venue;`markout_curve`venue!3 9f);
        "segment: eg_refused weights name venue, which only describe - a describing feature is never measured, so it takes no weight";"venue describes"]};

.qt.qetl.segment.test_registering_a_part_is_refused_when_it_is_malformed:{[t]
    .qunit.assertThrows[.qetl.segment.add_entity[`eg_e];`keys`many!(`venue;0b);"segment: entity eg_e must define exactly keys, many and revision";"an entity without a revision"];
    .qunit.assertThrows[.qetl.segment.add_feature[`eg_f];`needs`defaults`role`level`many`revision`check`fn!(enlist `size;(`symbol$())!();`measure;`trade;0b;1;(::);{x});"segment: feature eg_f's role must be `distance or `describe";"a role that is neither"];
    .qunit.assertThrows[.qetl.segment.add_window[`eg_w];`many`defaults`revision`check`fn!(1b;(`symbol$())!();1;(::);42);"segment: window eg_w's fn must be a function*";"a window that is not a function"];
    .qunit.assertThrows[.qetl.segment.add_label[`eg_l];enlist[`defaults]!enlist (`symbol$())!();"segment: label eg_l must define exactly*";"a label with a key missing"];
    .qunit.assertThrows[.qetl.segment.add_entity[`];`keys`many`revision!(`venue;0b;1);"segment: the entity's name must be a non-null symbol";"a null name"]};

/ --- the features -------------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.test_the_curve_is_in_bps_over_a_volatility_from_the_same_data:{[t]
    / ten trades at one horizon with bps -3 to 6: the median is 1.5, the absolute deviations have median 2.25... worked in the assertion
    bps:-3 -2 -1 0 1 2 3 4 5 6f;
    med_:(avg bps 4 5);
    abs_dev:abs bps-med_;
    vol:1.4826*(avg (asc abs_dev) 4 5);
    t0:2026.09.17D09:00:00;
    tr:([] source_time:t0+0D00:01*til 10; venue:10#`a; fill_id:"t",/:string til 10; sym:10#`X; side:10#1; size:10#1f; price:10#100f; bps:enlist each bps);
    long:.qt.qetl.segment.long_rows[tr;.qt.qetl.segment.one_horizon];
    / a vol_shrink of zero leaves the sym's own
    .qt.qetl.segment.declare[`eg_curve;`features`model`label!(enlist `name`params!(`markout_curve;enlist[`vol_shrink]!enlist 0f);`name`params!(`tiers;`column`edges!(`curve_1000ms;enlist 0f));`name`params!(`named;enlist[`names]!enlist `down`up))];
    p:(.qetl.segment.prepare[`eg_curve;long;2026.09.18D00:00:00;0Wp])`entities;
    .qt.support.assertApprox[p`curve_1000ms;bps%vol;1e-12;"bps over the robust standard deviation of the first horizon"];
    / and a sym with few trades borrows the market's: one trade of sym Y among nine of X
    mixed:update sym:`Y from tr where i=9;
    .qt.qetl.segment.declare[`eg_curve_s;`features`model`label!(enlist `name`params!(`markout_curve;enlist[`vol_shrink]!enlist 1000f);`name`params!(`tiers;`column`edges!(`curve_1000ms;enlist 0f));`name`params!(`named;enlist[`names]!enlist `down`up))];
    q:(.qetl.segment.prepare[`eg_curve_s;.qt.qetl.segment.long_rows[mixed;.qt.qetl.segment.one_horizon];2026.09.18D00:00:00;0Wp])`entities;
    market:1.4826*med abs bps-med bps;
    .qt.support.assertApprox[last q`curve_1000ms;6f%market;5e-3;"a sym with one trade is divided, almost exactly, by the market's figure"]};

.qt.qetl.segment.test_a_trade_missing_a_horizon_is_left_out_and_counted:{[t]
    full:.qf.demo.flow_markouts[10;5;2026.09.16D00:00:00];
    ids:exec distinct fill_id from full;
    holed:delete from full where fill_id in enlist first ids, horizon=0D00:00:30;
    tr:.qetl.segment.trades holed;
    .qunit.assertEquals[tr`seen;30;"thirty trades seen"];
    .qunit.assertEquals[tr`kept;29;"the one with a hole in its curve is not comparable to the rest"];
    .qunit.assertEquals[tr`grid;.qf.demo.flow_horizons;"the grid is every horizon the data carries"];
    unpriced:update move:0n from full where fill_id in enlist ids 1, horizon=0D00:00:05;
    .qunit.assertEquals[(.qetl.segment.trades unpriced)`kept;29;"and so is one whose move is null"];
    .qunit.assertEquals[(.qetl.segment.trades select from full where kind=`execution)`seen;0;"only the `total curve is read"]};

.qt.qetl.segment.test_the_trades_are_what_the_long_rows_say:{[t]
    tr:(.qetl.segment.trades .qetl.segment.eg_markouts[2026.09.17D00:00:00;6])`trades;
    .qunit.assertEquals[count tr;6;"a row per trade"];
    / ins_0 is 1 3 6 10 bps at the four horizons: 2 bps x the pattern 0.5 1.5 3 5
    .qt.support.assertApprox[(tr`bps) 0;1 3 6 10f;1e-9;"the informed trade's curve, from the move over the price"];
    .qt.support.assertApprox[(tr`bps) 1;6 4 1 0f;1e-9;"the spike's"];
    .qt.support.assertApprox[(tr`notional) 0 3;30000 60000f;1e-9;"size x price"]};

.qt.qetl.segment.test_an_example_worked_by_hand_comes_out_as_worked:{[t]
    / the fit's first-horizon bps are 1, 6 and 0 in equal numbers: median 1, deviations 1, 0 and 5 with median 1, so 1.4826 is the unit
    r:.qetl.segment.run[`public_trade_curve;.qetl.segment.eg_markouts[2026.09.16D00:00:00;36];.qetl.segment.eg_markouts[2026.09.17D00:00:00;6];2026.09.17D00:00:00;2026.09.18D00:00:00];
    rows:r`rows;
    u:1.4826;
    .qt.support.assertApprox[rows`curve_end;(10%u;0f;0f;10%u;0f;0f);1e-9;"the informed trades end at 10 bps, the others at nothing"];
    .qt.support.assertApprox[rows`curve_peak;(10%u;6%u;0f;10%u;6%u;0f);1e-9;"the spike peaks at 6 bps"];
    .qunit.assertEquals[rows`label;`informed`fast_reverting`noise`informed`fast_reverting`noise;"and is named for it"];
    .qt.support.assertApprox[rows`size_log;log 30000 30000 30000 60000 60000 60000f;1e-9;"size is log notional"];
    .qunit.assertEquals[rows`aggressor;1 1 1 -1 -1 -1f;"the side"];
    .qunit.assertEquals[distinct rows`entity;enlist `trade;"one trade is the entity"];
    .qunit.assertEquals[distinct rows`sym;enlist `$"BTC-USDT";"the sym is carried"]};

/ #3102: the window a source's ready hook sizes (fit_size_with) is the one run_with then fits on: prepared once, and the run's rows are what a
/ cold run gives.
.qt.qetl.segment.calls:0
.qt.qetl.segment.test_the_fit_window_a_ready_hook_prepares_is_not_prepared_again_by_the_run:{[t]
    fit:.qf.demo.flow_markouts[60;11;2026.09.16D00:00:00];
    apply:.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];
    wf:2026.09.17D00:00:00;
    wt:2026.09.18D00:00:00;
    tape:.qetl.segment.market.empty_tape[];
    orig:.qetl.segment.prepare_opts;
    `.qt.qetl.segment.calls set 0;
    `.qetl.segment.prepared set ();
    `.qetl.segment.prepare_opts set {[orig;a;b;c;d;e;f] .qt.qetl.segment.calls+:1; orig[a;b;c;d;e;f]}[orig];
    r:.[{[fit;apply;wf;wt;tape]
        n:.qetl.segment.fit_size_with[`public_trade_curve;fit;wf;tape];
        c1:.qt.qetl.segment.calls;
        warm:.qetl.segment.run_with[`public_trade_curve;fit;apply;wf;wt;tape];
        (n;c1;.qt.qetl.segment.calls;warm)};(fit;apply;wf;wt;tape);{[e] e}];
    `.qetl.segment.prepare_opts set orig;
    `.qetl.segment.prepared set ();
    .qunit.assertEquals[r 1;1;"the ready hook prepared the fit window once"];
    .qunit.assertEquals[r 2;2;"and the run added only the assigned window's preparation"];
    cold:.qetl.segment.run_with[`public_trade_curve;fit;apply;wf;wt;tape];
    .qunit.assertEquals[(r 3)`rows;cold`rows;"the rows are the cold run's"];
    .qunit.assertEquals[r 0;count ((r 3)`fit_prep)`entities;"and the size the hook gave is the fit's entities"];
    / another window is another key: a different as_of is not served the last window's preparation
    .qetl.segment.prepare_with[`public_trade_curve;fit;wf;wf;tape];
    .qetl.segment.prepare_with[`public_trade_curve;fit;wf+0D00:30;wf+0D00:30;tape];
    .qunit.assertEquals[((first .qetl.segment.prepared) 2);wf+0D00:30;"a window at another instant is prepared afresh and replaces the entry"];
    `.qetl.segment.prepared set ()}

/ #3152: the dry-run test is not trapped - a mode that cannot be read fails the check, never defaults to a write.
.qt.qetl.segment.test_the_guard_fails_on_a_mode_it_cannot_read:{[t]
    r:.qetl.segment.demo[];
    setenv[`UQF_MODE;"plna"];
    .qunit.assertThrows[.qetl.segment.check_rows;r`rows;"mode: plna is not one of validate, plan, dry_run, run";"a typo for plan is not a run"]};

/ #3389 CORED3-12: 0Wn and 0w passed (range_from-0Wn wraps; 0w made every
/ coordinate inf), and a list weight died with a bare 'type.
.qt.qetl.segment.test_an_infinite_fit_span_or_weight_and_a_list_weight_are_refused_by_name:{[t]
    .qt.qetl.segment.refuses[enlist[`fit_span]!enlist 0Wn;"segment: eg_refused fit_span must be a positive, finite timespan";"an endless fit window"];
    .qt.qetl.segment.refuses[enlist[`weights]!enlist enlist[`size]!enlist 0w;"segment: eg_refused weight of size must be finite";"an infinite weight"];
    .qt.qetl.segment.refuses[enlist[`weights]!enlist enlist[`size]!enlist 1 2f;"segment: eg_refused weight of size must be a float";"a list weight"]};
