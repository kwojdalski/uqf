/ test_flow_segment_core_fixes.q - the defects the flow-segmentation core was found to have (#3063), each held as a reference value or a refusal
/ that names its cause (src/etl/core/segment_library.q, segment_run.q, segment_registry.q, .qetl.segment).
/ .
/ WHAT IS HELD HERE:
/   the volatility a curve is divided by: a sym with no spread of its own takes the market's, not a sliver of it; a trade with no first-horizon
/     markout is no observation; a window of few trades leans on the market volatility its model was fitted at;
/   a window with no trade of a whole curve is nothing to assign, not an error; a window is assigned only rows of its own; an entity of many trades
/     is read over the span its window asks for; burstiness counts only the trades inside the window;
/   what is no observation (an unusable size or price, no time, a redelivered row) is set aside or collapsed, and the trade is (venue; sym; fill_id);
/   k-means: a singleton scores 0 in the silhouette, a k that cannot be made is skipped or refused by name;
/   a declaration that can never fit, or names a position as meaning something, is refused or is one configuration;
/   a model's id is the same under two interpreters.

.qt.qetl.segment.core_fixes.dir:"build/test-status-flow-segment-core-fixes"

.qt.qetl.segment.core_fixes.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.segment.core_fixes.dir];
    system"mkdir -p ",.qt.qetl.segment.core_fixes.dir;
    }

.qt.qetl.segment.core_fixes.setUp_fresh:{[]
    .qt.support.reset_snapshots[];
    .qetl.segment.fitted:(`symbol$())!();
    }

.qt.qetl.segment.core_fixes.tearDown_forget:{[]
    keep:(key .qetl.segment.segmentations) where not (key .qetl.segment.segmentations) like "cf_*";
    .qetl.segment.segmentations:keep#.qetl.segment.segmentations;
    .qetl.segment.ml.root:"lib/ml";
    }

/ --- builders -------------------------------------------------------------------------------------------------------------------------

/ A trade segmentation of the curve and the size under its own name, with the parts the test changes.
.qt.qetl.segment.core_fixes.declare:{[name;changes]
    base:`entity`features`window`model`label`input!(`trade;`markout_curve`size`sym;`single;`name`params!(`kmeans;enlist[`k]!enlist 3);`curve_shape;`crypto_trade_markout);
    .qetl.segment.define[name;base,changes];
    name}

.qt.qetl.segment.core_fixes.fit_rows:{[] .qf.demo.flow_markouts[60;11;2026.09.16D00:00:00]}
.qt.qetl.segment.core_fixes.apply_rows:{[] .qf.demo.flow_markouts[60;12;2026.09.17D00:00:00]}

.qt.qetl.segment.core_fixes.run_demo:{[fit;app] .qetl.segment.run[`public_trade_curve;fit;app;2026.09.17D00:00:00;2026.09.18D00:00:00]}

/ --- CORE-1, LIVE-1, CORE-3: the volatility -------------------------------------------------------------------------------------------

.qt.qetl.segment.core_fixes.test_a_sym_with_no_spread_of_its_own_takes_the_markets_not_a_sliver_of_it:{[t]
    / A: a hundred markouts, all 0, so it has no spread of any kind (its median absolute deviation and its standard deviation are 0). B: 1 to 100 bps.
    a:100#0f;
    b:`float$1+til 100;
    sym:(100#`A),100#`B;
    mkt:.qf.math.robust_std a,b;
    v:.qetl.segment.volatility[sym;a,b;20f];
    .qunit.assertEquals[(.qf.math.robust_std a;dev a);0 0f;"A really has no spread of its own"];
    .qt.support.assertApprox[first v;mkt;1e-12;"A falls back to the market's volatility before it is shrunk, and shrinking the market to itself is itself"];
    .qt.support.assertApprox[first .qetl.segment.volatility[sym;a,b;0f];first v;1e-12;"as with no shrinkage at all: the figure is not a function of the prior's strength"];
    / B has a spread, shrunk by n/(n+k) toward the market: (100 x 37.065 + 20 x market) / 120
    own_b:.qf.math.robust_std b;
    .qt.support.assertApprox[last v;((100f*own_b)+20f*mkt)%120f;1e-12;"a sym with a spread is shrunk toward the market by n/(n+k)"]};

.qt.qetl.segment.core_fixes.test_a_trade_with_no_first_markout_is_no_observation_of_the_volatility:{[t]
    / sym a has three priced trades and one that is not in yet; sym b has five priced
    sym:`a`a`a`a`b`b`b`b`b;
    bps:1 2 4 0n 10 20 30 50 90f;
    ok:not null bps;
    v:.qetl.segment.volatility[sym;bps;20f];
    ref:.qetl.segment.volatility[sym where ok;bps where ok;20f];
    .qunit.assertEquals[v where ok;ref;"the priced trades are divided as if the unpriced one had never been there"];
    .qunit.assertEquals[v 3;ref 0;"and the unpriced one by its sym's figure"];
    .qunit.assertEquals[.qetl.segment.volatility[8#`s;2 3 4 5 6f,3#0n;0f];8#first .qetl.segment.volatility[5#`s;2 3 4 5 6f;0f];"q's med does not skip a null: the primitive has to"];
    .qunit.assertEquals[.qetl.segment.volatility[`a`a;0n 0n;0f];2#1f;"no priced trade at all: the curve stays in bps"]};

.qt.qetl.segment.core_fixes.test_trades_in_flight_do_not_move_the_coordinates_of_the_trades_assigned_with_them:{[t]
    r:.qt.qetl.segment.core_fixes.run_demo[.qt.qetl.segment.core_fixes.fit_rows[];.qt.qetl.segment.core_fixes.apply_rows[]];
    model:r`model;
    name:`public_trade_curve;
    live:.qetl.segment.live_trades .qt.qetl.segment.core_fixes.apply_rows[];
    whole:.qetl.segment.live_frame[model`grid;12#live];
    / three more trades, delivered with the rest, none of which has its first horizon yet
    late:update bps:{[b] 0n,1_b} each bps from 3#live;
    both:whole,.qetl.segment.live_frame[model`grid;late];
    alone_x:.qetl.segment.live_features_with[name;model;whole;.qetl.segment.market.empty_tape[]];
    with_x:.qetl.segment.live_features_with[name;model;both;.qetl.segment.market.empty_tape[]];
    .qunit.assertEquals[{[x;n] n#/:x}[with_x;12];alone_x;"the twelve whole trades have the coordinates they have alone"]};

.qt.qetl.segment.core_fixes.test_a_window_of_few_trades_leans_on_the_volatility_its_model_was_fitted_at:{[t]
    / the market's figure is the model's: two trades of one sym are shrunk toward it, by 2/(2+20), and not toward their own two-trade spread
    own:.qf.math.robust_std 1 3f;
    anchor:10f;
    v:.qetl.segment.volatility_anchored[`a`a;1 3f;20f;anchor];
    .qt.support.assertApprox[v;2#((2f*own)+20f*anchor)%22f;1e-12;"(n x own + k x the fitted market) / (n + k)"];
    .qt.support.assertApprox[.qetl.segment.volatility_anchored[`a`a;0 0f;20f;anchor];2#anchor;1e-12;"no spread of its own: the fitted market's"];
    .qunit.assertEquals[.qetl.segment.volatility_anchored[`a`a;1 3f;20f;0n];.qetl.segment.volatility[`a`a;1 3f;20f];"no anchor is the volatility of the trades themselves"];
    r:.qt.qetl.segment.core_fixes.run_demo[.qt.qetl.segment.core_fixes.fit_rows[];.qt.qetl.segment.core_fixes.apply_rows[]];
    fp:r`fit_prep;
    .qt.support.assertApprox[(r`model)`vol_anchor;fp`anchor;1e-11;"the model stores the market volatility of the window it was fitted on"];
    ft:.qetl.segment.trades .qt.qetl.segment.core_fixes.fit_rows[];
    known:select from ft`trades where 2026.09.17D00:00:00>source_time+last ft`grid;
    .qt.support.assertApprox[fp`anchor;.qetl.segment.market_volatility first each known`bps;1e-12;"which is the robust spread of the first horizon of the trades the fit used"];
    / a window of two trades is read at the stored figure: its curve is the trade's bps over (2 own + 20 anchor)/22
    two:2#.qt.qetl.segment.core_fixes.apply_rows[];
    two:select from .qt.qetl.segment.core_fixes.apply_rows[] where fill_id in exec distinct fill_id from two;
    thin:.qetl.segment.run[`public_trade_curve;.qt.qetl.segment.core_fixes.fit_rows[];two;2026.09.17D00:00:00;2026.09.18D00:00:00];
    tr:.qetl.segment.trades two;
    first_bps:first each (tr`trades)`bps;
    want:(first each (tr`trades)`bps)%.qetl.segment.volatility_anchored[(tr`trades)`sym;first_bps;20f;(r`model)`vol_anchor];
    got:(thin`prep)[`entities]`curve_1000ms;
    .qt.support.assertApprox[got;want;1e-12;"the first horizon's coordinate is bps over the shrunk volatility"];
    .qunit.assertEquals[thin`model_id;r`model_id;"and the model the thin window was assigned by is the same one"]};

.qt.qetl.segment.core_fixes.test_a_trades_label_does_not_depend_on_how_many_others_share_its_window:{[t]
    fit:.qt.qetl.segment.core_fixes.fit_rows[];
    app:.qt.qetl.segment.core_fixes.apply_rows[];
    go:{[fit;rows] r:.qetl.segment.run[`public_trade_curve;fit;rows;2026.09.17D00:00:00;2026.09.18D00:00:00]; ([] fill_id:r[`rows]`fill_id; label:r[`rows]`label)}[fit];
    full:go app;
    ids:distinct app`fill_id;
    / the trades two at a time, in a window of their own
    thin:raze {[go;app;ids;at] pair:ids at+0 1; go select from app where fill_id in pair}[go;app;ids] each 2*til 8;
    j:thin lj `fill_id xkey select fill_id, in_full:label from full;
    .qunit.assertEquals[count j;16;"sixteen trades, each assigned in a window of two"];
    .qunit.assertEquals[j`label;j`in_full;"the label each had in the window of the whole day"]};

/ --- CORE-2, BATCH-5: nothing to assign -----------------------------------------------------------------------------------------------

.qt.qetl.segment.core_fixes.test_a_window_with_no_trade_priced_through_every_horizon_has_nothing_to_assign:{[t]
    fit:.qt.qetl.segment.core_fixes.fit_rows[];
    win:.qf.demo.flow_markouts[5;12;2026.09.17D00:00:00];
    unpriced:update move:0n from win;
    r:.qetl.segment.run[`public_trade_curve;fit;unpriced;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[count r`rows;0;"every move missing: no row, and no refusal that every rerun would repeat"];
    .qunit.assertEquals[cols r`rows;cols .qetl.plant.shape `flow_segment;"the flow_segment shape"];
    / the last horizon is unpriced for the whole window: trades with no row at one of the model's horizons are not the model's curve, refused by name (#3080)
    short:update move:0n from win where horizon=0D00:02:00;
    .qunit.assertThrows[.qetl.segment.run[`public_trade_curve;fit;short;2026.09.17D00:00:00];2026.09.18D00:00:00;"segment: the window has trades but no markout at horizon 0D00:02:00*";"a window without one of the model's horizons is refused by name, not published empty"];
    / the worker's own transform says the same
    w:.qpipe.job.hdb_flow_segment_backfill.rows[unpriced;fit;([] range_from:enlist 2026.09.17D00:00:00; range_to:enlist 2026.09.18D00:00:00);.qetl.segment.market.empty_tape[]];
    .qunit.assertEquals[count w;0;"as the worker's rows do"];
    / some trades priced through and some not: exactly those with a whole curve are assigned
    ids:exec distinct fill_id from win;
    part:update move:0n from win where fill_id in 2#ids, horizon=0D00:02:00;
    r:.qetl.segment.run[`public_trade_curve;fit;part;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[count r`rows;(count ids)-2;"the two trades short of a horizon are left out and counted"];
    .qunit.assertEquals[(r`prep)`seen;count ids;"seen"]};

.qt.qetl.segment.core_fixes.test_a_window_that_has_horizons_the_model_does_not_has_them_left_unread:{[t]
    clean:.qt.qetl.segment.core_fixes.apply_rows[];
    extra:update horizon:0D00:10:00 from 1#clean;
    r0:.qetl.segment.run[`public_trade_curve;.qt.qetl.segment.core_fixes.fit_rows[];clean;2026.09.17D00:00:00;2026.09.18D00:00:00];
    r1:.qetl.segment.run[`public_trade_curve;.qt.qetl.segment.core_fixes.fit_rows[];clean,extra;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[count r1`rows;count r0`rows;"a row at a horizon the model does not know is not read: it does not make every trade incomplete"];
    .qunit.assertEquals[r1`rows;r0`rows;"and nothing it says changes the rows"];
    .qunit.assertEquals[(r1`prep)`grid;(r1`model)`grid;"the window is read on the model's horizons"]};

/ --- CORE-4, CORE-5: k-means ----------------------------------------------------------------------------------------------------------

/ The standard silhouette (Rousseeuw, sklearn): a point alone in its cluster scores 0.
.qt.qetl.segment.core_fixes.silhouette:{[x;cl]
    d:{[x;i;j] sqrt sum (x[;i]-x[;j]) xexp 2}[x];
    s:{[x;cl;d;i]
        own:where cl=cl i;
        if[1=count own; :0f];
        a:(sum d[i] each own)%(count own)-1;
        b:min {[d;i;cl;c] avg d[i] each where cl=c}[d;i;cl] each (distinct cl) except cl i;
        (b-a)%a|b}[x;cl;d] each til count cl;
    avg s}

/ Two groups of fifteen points over two units, at 0 and at 4, and one point further out: the outlier.
.qt.qetl.segment.core_fixes.groups_and_outlier:{[o]
    g:(2f%14f)*til 15;
    (enlist g,(4f+g),o),enlist 31#0f}

.qt.qetl.segment.core_fixes.test_a_point_alone_in_its_cluster_scores_zero_in_the_silhouette:{[t]
    x:.qt.qetl.segment.core_fixes.groups_and_outlier 20f;
    system "S 7";
    fit:.qetl.segment.kmeans_one[x;100;3];
    .qunit.assertEquals[fit 0;3;"three clusters"];
    cl:(.qf.math.nearest[fit 1;x])`segment;
    .qunit.assertEquals[asc value count each group cl;1 15 15;"the outlier is alone in its own"];
    .qt.support.assertApprox[fit 2;.qt.qetl.segment.core_fixes.silhouette[x;cl];1e-9;"the silhouette is the standard one, the singleton scoring 0"];
    / lib/ml's mean skips the singleton's null, and is higher: the old selection
    lib_mean:avg .ml.clust.silhouette[x;`edist;cl;0b];
    .qunit.assertTrue[lib_mean>fit 2;"lib/ml's own mean leaves the singleton out and would favour the k that isolates it"];
    .qunit.assertTrue[fit[2]>0f;"a clear split, with the singleton counted at 0, is still well separated"]};

.qt.qetl.segment.core_fixes.test_k_is_chosen_by_the_standard_silhouette_not_by_isolating_an_outlier:{[t]
    x:.qt.qetl.segment.core_fixes.groups_and_outlier 8.8;
    m:(first .qetl.segment.models`kmeans)`fit;
    r:m[`x`raw`columns!(x;x;`a`b);`k`seed`max_silhouette!(2 3;7;2000)];
    .qunit.assertEquals[r`k;2;"two segments, the outlier staying with the group nearest it"];
    .qunit.assertEquals[r`ks;2 3;"of the candidates 2 and 3"]};

.qt.qetl.segment.core_fixes.test_k_means_with_fewer_distinct_points_than_k_is_refused_by_name_or_makes_fewer_segments:{[t]
    / noise-free flow with only the curve measured: three behaviours, so exactly three distinct points
    .qt.qetl.segment.core_fixes.declare[`cf_k4;`features`model!(`markout_curve`sym;`name`params!(`kmeans;enlist[`k]!enlist 4))];
    .qt.qetl.segment.core_fixes.declare[`cf_k34;`features`model!(`markout_curve`sym;`name`params!(`kmeans;enlist[`k]!enlist 3 4))];
    fit:.qetl.segment.eg_markouts[2026.09.16D00:00:00;60];
    p:.qetl.segment.prepare[`cf_k4;fit;2026.09.17D00:00:00;2026.09.17D00:00:00];
    .qunit.assertEquals[count distinct flip .qetl.segment.matrix p;3;"three distinct points in sixty entities"];
    .qunit.assertThrows[.qetl.segment.fit[`cf_k4;p;2026.09.16D00:00:00];2026.09.17D00:00:00;"kmeans: 60 entities hold only 3 distinct points, so cannot form 4 segments";"named, not a bare length"];
    f:.qetl.segment.fit[`cf_k34;p;2026.09.16D00:00:00;2026.09.17D00:00:00];
    m:f`model;
    .qunit.assertEquals[m`k;3;"the k that can be made"];
    .qunit.assertEquals[m`ks;enlist 3;"the only candidate tried"];
    .qunit.assertEquals[count m`centroids;m`k;"and k is the number of centroids"];
    .qunit.assertEquals[sum m`sizes;60;"every entity is in a segment"]};

/ --- CORE-6, CORE-11, CORE-13, BATCH-1: what is an observation, and what a trade is ---------------------------------------------------

.qt.qetl.segment.core_fixes.test_a_non_finite_size_or_price_or_a_missing_time_is_set_aside:{[t]
    fit:.qt.qetl.segment.core_fixes.fit_rows[];
    bad:first fit`fill_id;
    good:.qetl.segment.trades fit;
    inf_size:.qetl.segment.trades update size:0w from fit where fill_id~\:bad;
    inf_price:.qetl.segment.trades update price:0w from fit where fill_id~\:bad;
    no_time:.qetl.segment.trades update source_time:0Np from fit where fill_id~\:bad;
    .qunit.assertEquals[(inf_size`kept;inf_price`kept;no_time`kept);3#(good`kept)-1;"a trade with an infinite size, an infinite price or no time is not a trade"];
    .qunit.assertEquals[inf_size`trades;select from good`trades where not fill_id~\:bad;"and the other trades are exactly what they were"];
    / and a fit window holding it is the fit window without it
    clean:.qetl.segment.prepare[`public_trade_curve;fit;2026.09.17D00:00:00;2026.09.17D00:00:00];
    leaky:.qetl.segment.prepare[`public_trade_curve;update size:0w from fit where fill_id~\:bad;2026.09.17D00:00:00;2026.09.17D00:00:00];
    f:.qetl.segment.fit[`public_trade_curve;leaky;2026.09.10D00:00:00;2026.09.17D00:00:00];
    .qunit.assertEquals[(f`model)`n_fit;(count clean`entities)-1;"the model is fitted on the other trades"]};

.qt.qetl.segment.core_fixes.test_a_trade_without_a_time_cannot_pass_the_look_ahead_guard:{[t]
    / a segmentation with no time_of_day, which would otherwise have marked such a trade incomplete
    .qt.qetl.segment.core_fixes.declare[`cf_nt;()!()];
    fit:.qt.qetl.segment.core_fixes.fit_rows[];
    win:.qt.qetl.segment.core_fixes.apply_rows[];
    ids:10#distinct win`fill_id;
    leak:update source_time:0Np, fill_id:("w",'fill_id) from select from win where fill_id in ids;
    r:.qetl.segment.run[`cf_nt;fit,leak;win;2026.09.17D00:00:00;2026.09.18D00:00:00];
    alone:.qetl.segment.prepare[`cf_nt;fit;2026.09.17D00:00:00;2026.09.17D00:00:00];
    .qunit.assertEquals[(r`model)`n_fit;count alone`entities;"the ten trades of the window that lost their time are not in the fit"]};

.qt.qetl.segment.core_fixes.test_a_redelivered_markout_is_one_markout:{[t]
    rows:([] venue:3#`a; fill_id:3#enlist "f1"; sym:3#`X; source_time:3#2026.09.17D10:00:00; side:3#1; size:3#1f; price:3#100f; horizon:0D00:00:01 0D00:00:01 0D00:00:10; kind:3#`total; move:0.01 0.01 0.02);
    r:.qetl.segment.trades rows;
    .qunit.assertEquals[(r`seen;r`kept);1 1;"the trade is whole: its 1s row came twice"];
    .qunit.assertEquals[(r[`trades]`bps);enlist 1 2f;"a markout at each horizon, the 1s once"];
    changed:update move:0.03 from rows where i=1;
    .qunit.assertEquals[(.qetl.segment.trades changed)[`trades]`bps;enlist 3 2f;"a horizon given twice with another value is the last one given"];
    .qunit.assertEquals[.qetl.segment.trades[distinct rows]`trades;r`trades;"as the rows distinct would be"]};

.qt.qetl.segment.core_fixes.test_two_trades_sharing_a_venues_trade_id_in_different_syms_are_two_trades:{[t]
    base:select from .qetl.segment.eg_markouts[2026.09.17D00:00:00;6] where fill_id in 2#exec distinct fill_id from .qetl.segment.eg_markouts[2026.09.17D00:00:00;6];
    ids:exec distinct fill_id from base;
    / the second trade is another sym's, with the first's id: on one venue
    twin:update fill_id:(count i)#enlist first ids, sym:`$"ETH-USDT" from base where fill_id~\:ids 1;
    rows:(select from base where fill_id~\:ids 0),twin;
    r:.qetl.segment.trades rows;
    .qunit.assertEquals[(r`seen;r`kept);2 2;"two trades, neither lost to a doubled horizon list"];
    .qunit.assertEquals[asc (r`trades)`sym;asc `$("BTC-USDT";"ETH-USDT");"the trade is told apart by its sym"];
    .qunit.assertEquals[first (.qetl.segment.entities`trade)`keys;`venue`sym`fill_id;"the entity's key says so"];
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.row_key;`venue`sym`fill_id`horizon`kind;"and the source's row key"];
    .qunit.assertEquals[(.qetl.job.bounded.def `hdb_flow_segment_backfill)`target_key;`config_id`venue`sym`fill_id;"and the worker's target key, which would otherwise collapse them to one row"];
    ids_live:.qetl.segment.trade_ids ([] venue:2#`a; sym:`BTC`ETH; fill_id:2#enlist "t1");
    .qunit.assertEquals[count distinct ids_live;2;"and a live job's"]};

.qt.qetl.segment.core_fixes.test_the_worker_assigns_both_trades_that_share_an_id:{[t]
    b:.qpipe.source.hdb_flow_segment.fixture[];
    w:b`crypto_trade_markout;
    ta:exec distinct fill_id from w where venue=`a;
    / one venue's trade becomes another sym's, with the id of another trade of that venue
    w2:update fill_id:(count i)#enlist ta 0, sym:`$"ETH-USDT" from w where fill_id~\:ta 1;
    r0:.qpipe.job.hdb_flow_segment_backfill.rows[w;b`fit_markouts;b`window;b`market_book];
    r1:.qpipe.job.hdb_flow_segment_backfill.rows[w2;b`fit_markouts;b`window;b`market_book];
    .qunit.assertEquals[count r1;count r0;"every trade of the window is assigned, as before the id was shared"];
    shared:select from r1 where fill_id~\:ta 0;
    .qunit.assertEquals[asc shared`sym;asc `$("BTC-USDT";"ETH-USDT");"both of them, each under its own sym"]};

.qt.qetl.segment.core_fixes.declared_with:{[model;label]
    .qetl.segment.define[`cf_3537;`entity`features`window`model`label`input`min_fit!(`sym;enlist `size;`name`params!(`trailing;enlist[`span]!enlist 3D);model;label;`crypto_trade_markout;1)]}

/ #3537 ETL2-4, ETL2-5: a tiers model took an atom for its edges (a bare 'type), a null edge and an infinite softness; a
/ named label took a null name, and every run then withheld the batch as unlabelled.
.qt.qetl.segment.core_fixes.test_malformed_tiers_and_names_are_refused_at_define:{[t]
    lab:`name`params!(`named;enlist[`names]!enlist `small`large);
    tiers:{[e;s] `name`params!(`tiers;`column`edges`softness!(`size_log;e;s))};
    .qunit.assertThrows[.qt.qetl.segment.core_fixes.declared_with[;lab];tiers[5f;1f];"*edges must be a list of thresholds*";"an atom for edges"];
    .qunit.assertThrows[.qt.qetl.segment.core_fixes.declared_with[;lab];tiers[1 0nf;1f];"*edges must not hold a null*";"a null edge"];
    .qunit.assertThrows[.qt.qetl.segment.core_fixes.declared_with[;lab];tiers[enlist 1f;0w];"*softness must be positive and finite*";"an infinite softness"];
    .qunit.assertThrows[.qt.qetl.segment.core_fixes.declared_with[tiers[enlist 1f;1f];];`name`params!(`named;enlist[`names]!enlist `small`);"*names must not hold a null*";"a null name"]};

/ --- CORE-7, CORE-8, CORE-9: the window -----------------------------------------------------------------------------------------------

.qt.qetl.segment.core_fixes.trailing_declaration:{[]
    .qetl.segment.define[`cf_tr3;`entity`features`window`model`label`input`min_fit!(`sym;enlist `size;`name`params!(`trailing;enlist[`span]!enlist 3D);`name`params!(`tiers;`column`edges!(`size_log;enlist 10f));`name`params!(`named;enlist[`names]!enlist `small`large);`crypto_trade_markout;1)]}

/ Thirty trades of the invented flow on the day of t0, all of one size, with the day in their ids.
.qt.qetl.segment.core_fixes.day_of:{[t0;sz]
    r:.qetl.segment.eg_markouts[t0;30];
    p:string[`date$t0],"_";
    update size:sz, fill_id:(p,/:fill_id) from r}

.qt.qetl.segment.core_fixes.test_an_entity_of_many_trades_is_assigned_over_the_span_its_window_asks_for:{[t]
    .qt.qetl.segment.core_fixes.trailing_declaration[];
    / the three days before the window: big trades; the window's own day: small ones. The sym over its trailing 3 days is the big side
    fit:raze .qt.qetl.segment.core_fixes.day_of[;2f] each 2026.09.14D00:00:00 2026.09.15D00:00:00 2026.09.16D00:00:00;
    app:.qt.qetl.segment.core_fixes.day_of[2026.09.17D00:00:00;0.01];
    r:.qetl.segment.run[`cf_tr3;fit;app;2026.09.17D00:00:00;2026.09.18D00:00:00];
    row:first r`rows;
    ref:first (.qetl.segment.prepare[`cf_tr3;fit,app;2026.09.18D00:00:00;0Wp])`entities;
    .qunit.assertEquals[row`n_trades;ref`n_trades;"the trades of the span, history and window, as the fit's entities are"];
    .qt.support.assertApprox[row`size_log;ref`size_log;1e-12;"and the feature over them"];
    .qunit.assertTrue[row[`n_trades]>30;"more than the window's own day"];
    .qunit.assertEquals[row`entity;`sym;"one row for the sym"];
    / a sym that did not trade in the window is not assigned
    other:update sym:`$"ETH-USDT" from .qt.qetl.segment.core_fixes.day_of[2026.09.16D00:00:00;2f];
    r2:.qetl.segment.run[`cf_tr3;fit,other;app;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[(r2`rows)`sym;enlist `$"BTC-USDT";"a sym with history and no trade in the window has no row"]};

.qt.qetl.segment.core_fixes.test_burstiness_counts_only_the_trades_inside_the_window:{[t]
    .qetl.segment.define[`cf_vb;`entity`features`window`model`label`input`min_fit!(`venue;`size`burstiness;`name`params!(`trailing;enlist[`span]!enlist 1D);`name`params!(`tiers;`column`edges!(`burstiness;enlist 0f));`name`params!(`named;enlist[`names]!enlist `calm`bursty);`x;1)];
    mk:{[ts] n:count ts; raze {[ts;n;h] ([] source_time:ts; venue:n#`a; fill_id:string til n; sym:n#`X; side:n#1; size:n#1f; price:n#100f; horizon:n#h; kind:n#`total; move:n#0.01)}[ts;n] each 0D00:00:01 0D00:00:10};
    / a trade every ten minutes through the window's day, and twenty in twenty seconds six days before it
    inwin:2026.09.17D00:00:00+0D00:10*til 100;
    old:2026.09.10D00:00:00+0D00:00:01*til 20;
    p1:.qetl.segment.prepare[`cf_vb;mk inwin;2026.09.18D00:00:00;0Wp];
    p2:.qetl.segment.prepare[`cf_vb;mk old,inwin;2026.09.18D00:00:00;0Wp];
    .qunit.assertEquals[(p1`entities)`burstiness;enlist -1f;"a metronome is minus one"];
    .qunit.assertEquals[(p2`entities)`burstiness;(p1`entities)`burstiness;"and trades outside the window, weight 0, do not make it bursty"];
    .qunit.assertEquals[(p2`entities)`n_trades;(p1`entities)`n_trades;"as they do not count as trades"]};

.qt.qetl.segment.core_fixes.test_the_rows_assigned_are_the_windows_and_nobody_elses:{[t]
    fit:.qt.qetl.segment.core_fixes.fit_rows[];
    / (like 'nyi on KDB-X with three or more wildcards)
    pat:"*of the rows to assign are not in the window*";
    .qunit.assertThrows[.qetl.segment.run[`public_trade_curve;fit;fit;2026.09.17D00:00:00];2026.09.18D00:00:00;pat;"the rows the model was fitted on"];
    later:.qf.demo.flow_markouts[60;12;2026.09.20D00:00:00];
    .qunit.assertThrows[.qetl.segment.run[`public_trade_curve;fit;later;2026.09.17D00:00:00];2026.09.18D00:00:00;pat;"another window's"];
    app:.qt.qetl.segment.core_fixes.apply_rows[];
    stray:app,update fill_id:("x",'fill_id), source_time:2026.09.18D00:00:00 from 1#app;
    .qunit.assertThrows[.qetl.segment.run[`public_trade_curve;fit;stray;2026.09.17D00:00:00];2026.09.18D00:00:00;pat;"a trade at the window's end, which is the next window's"];
    .qunit.assertEquals[count (.qt.qetl.segment.core_fixes.run_demo[fit;app])`rows;count distinct app`fill_id;"the window's own rows are all assigned"]};

/ --- CORE-12: the half-open boundary --------------------------------------------------------------------------------------------------

.qt.qetl.segment.core_fixes.test_a_trade_whose_last_price_is_the_windows_first_instant_is_not_fitted_on:{[t]
    wf:2026.09.17D00:00:00;
    rows:.qetl.segment.eg_markouts[wf-0D00:02:00;3];
    .qunit.assertEquals[(.qetl.segment.prepare[`public_trade_curve;rows;wf;wf])`kept;0;"its 2m markout is the price at the window's first instant"];
    just:update source_time:source_time-0D00:00:00.000000001 from rows;
    .qunit.assertEquals[(.qetl.segment.prepare[`public_trade_curve;just;wf;wf])`kept;1;"a nanosecond earlier, its curve was complete before the window (the other two trades are the window's)"]};

/ --- registry: CORE-10, CORE-14 to CORE-18 --------------------------------------------------------------------------------------------

.qt.qetl.segment.core_fixes.test_names_for_a_number_of_segments_the_model_does_not_always_make_are_refused:{[t]
    d:`entity`features`window`model`label`input!(`trade;`markout_curve`size`sym;`single;`name`params!(`kmeans;enlist[`k]!enlist 2 3 4 5);`name`params!(`named;enlist[`names]!enlist `a`b`c`d`e`f`g);`x);
    .qunit.assertThrows[.qetl.segment.define[`cf_n7];d;"segment: cf_n7 label named names 7 segments, and model kmeans makes one of 2, 3, 4, 5";"seven names for a k that is two to five"];
    d3:@[d;`label;:;`name`params!(`named;enlist[`names]!enlist `a`b`c)];
    .qunit.assertThrows[.qetl.segment.define[`cf_n3];d3;"segment: cf_n3 label named names 3 segments, and model kmeans makes one of 2, 3, 4, 5";"three names fit only when the silhouette happens to pick three"];
    one:@[d3;`model;:;`name`params!(`kmeans;enlist[`k]!enlist 3)];
    .qunit.assertEquals[.qetl.segment.define[`cf_one;one];`cf_one;"a fixed k that names its segments is accepted"];
    listed:@[d3;`model;:;`name`params!(`kmeans;enlist[`k]!enlist enlist 3)];
    .qunit.assertEquals[.qetl.segment.define[`cf_listed;listed];`cf_listed;"and so is a list of the one candidate"];
    .qunit.assertThrows[.qetl.segment.define[`cf_wrong];@[one;`label;:;`name`params!(`named;enlist[`names]!enlist `a`b)];"segment: cf_wrong label named names 2 segments, and model kmeans makes 3";"the count is still named when it is one"];
    curve:@[d;`label;:;`curve_shape];
    .qunit.assertEquals[.qetl.segment.define[`cf_curve;curve];`cf_curve;"a label that takes whatever count the model makes"]};

/ kmeans's k is a set of candidates: every spelling of one set is one config_id, so a model stored under one is found under any (#3197).
/ A value below ~1e-297 kept its 12 significant digits instead of rounding to zero: the scale passed the largest float (#3197).
.qt.qetl.segment.core_fixes.test_round_sig_keeps_a_tiny_value:{[t]
    x:1e-300 -2.5e-299 1.234567890123e-290 1e-200;
    .qunit.assertTrue[all 1e-11>abs 1-(.qetl.segment.round_sig x)%x;"each within 12 significant digits of itself, none zero"];
    .qunit.assertEquals[.qetl.segment.round_sig 1.2345678901234 0n 0 -0w;1.23456789012 0n 0 -0w;"an ordinary value as before"]};

.qt.qetl.segment.core_fixes.test_one_set_of_kmeans_candidates_is_one_config_id:{[t]
    d:`entity`features`window`model`label`input!(`trade;`markout_curve`size;`single;`kmeans;`curve_shape;`crypto_markout);
    id:{[d;k] .qetl.segment.define[`cf_kspell;@[d;`model;:;`name`params!(`kmeans;enlist[`k]!enlist k)]]; .qetl.segment.config_id`cf_kspell}[d];
    .qunit.assertEquals[count distinct id each (3;enlist 3);1;"3 and a list of the one candidate 3"];
    .qunit.assertEquals[count distinct id each (3 5;5 3;3 3 5);1;"3 5, 5 3 and 3 3 5"];
    .qunit.assertEquals[id 3;.qetl.segment.config_id .qetl.segment.define[`cf_kdefault;d];"the default k keeps its id"]};

.qt.qetl.segment.core_fixes.test_features_given_as_one_name_are_a_list_of_one:{[t]
    d:`entity`window`model`label`input!(`trade;`single;`name`params!(`tiers;`column`edges!(`size_log;enlist 0f));`name`params!(`named;enlist[`names]!enlist `s`l);`x);
    .qetl.segment.define[`cf_atom;d,enlist[`features]!enlist `size];
    .qetl.segment.define[`cf_list;d,enlist[`features]!enlist enlist `size];
    .qunit.assertEquals[.qetl.segment.config_id `cf_atom;.qetl.segment.config_id `cf_list;"`size and enlist `size are one declaration"]};

.qt.qetl.segment.core_fixes.test_a_seed_of_zero_and_no_k_are_refused_where_they_are_declared:{[t]
    base:`entity`features`window`model`label`input!(`trade;`markout_curve`size;`single;`kmeans;`curve_shape;`x);
    .qunit.assertThrows[.qetl.segment.define[`cf_s0];@[base;`model;:;`name`params!(`kmeans;`k`seed!(3;0))];"segment: model kmeans: seed must not be zero*";"a seed q's generator refuses on KDB-X"];
    .qunit.assertThrows[.qetl.segment.define[`cf_ek];@[base;`model;:;`name`params!(`kmeans;enlist[`k]!enlist `long$())];"segment: model kmeans: k must name at least one candidate";"an empty list of candidates"];
    .qunit.assertEquals[.qetl.segment.define[`cf_s1;@[base;`model;:;`name`params!(`kmeans;`k`seed!(3;-3))]];`cf_s1;"a negative seed is q's own"]};

.qt.qetl.segment.core_fixes.test_a_describing_feature_has_no_place_in_the_configuration:{[t]
    d:`entity`features`window`model`label`input!(`trade;`markout_curve`size`venue`sym;`single;`kmeans;`curve_shape;`x);
    .qetl.segment.define[`cf_o1;d];
    .qetl.segment.define[`cf_o2;@[d;`features;:;`markout_curve`size`sym`venue]];
    .qetl.segment.define[`cf_o3;@[d;`features;:;`sym`venue`markout_curve`size]];
    .qetl.segment.define[`cf_o4;@[d;`features;:;`markout_curve`venue`size`sym]];
    ids:.qetl.segment.config_id each `cf_o1`cf_o2`cf_o3`cf_o4;
    .qunit.assertEquals[count distinct ids;1;"the same segmentation however its describing features were listed"];
    / a measured feature's place is the model's column order, which is part of the model
    .qetl.segment.define[`cf_o5;@[d;`features;:;`size`markout_curve`venue`sym]];
    .qunit.assertTrue[not (.qetl.segment.config_id `cf_o5)~first ids;"the order of the measured ones is the matrix's, and is another model"];
    fit:.qf.demo.flow_markouts[60;11;2026.09.16D00:00:00];
    app:.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];
    r1:.qetl.segment.run[`cf_o1;fit;app;2026.09.17D00:00:00;2026.09.18D00:00:00];
    r2:.qetl.segment.run[`cf_o3;fit;app;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[r1`rows;r2`rows;"the same rows, ids included"]};

/ --- CORE-19: the model's id --------------------------------------------------------------------------------------------------------

.qt.qetl.segment.core_fixes.test_a_models_derived_figures_are_the_same_to_twelve_digits_and_its_declared_ones_exact:{[t]
    / two interpreters differ in the last place of an avg or a var: 0.1+0.2 against 0.3 stands for that
    a:`mean`scale`edges!(0.1+0.2;1.1*1.1;enlist 4.605170185988092);
    b:`mean`scale`edges!(0.3;1.21;enlist 4.605170185988092);
    .qunit.assertTrue[0f<abs (a`mean)-b`mean;"the figures differ in the last place (q's ~ would not say so: it compares floats within a tolerance)"];
    .qunit.assertTrue[not .qetl.snapshot.id_of[.qetl.segment.model_kind;a]~.qetl.snapshot.id_of[.qetl.segment.model_kind;b];"and so would the id of each"];
    .qunit.assertEquals[.qetl.segment.canonical a;.qetl.segment.canonical b;"and are the same model once canonical"];
    .qunit.assertEquals[(.qetl.segment.canonical a)`edges;enlist 4.605170185988092;"an edge is what was declared, to the last digit"];
    .qunit.assertEquals[.qetl.segment.round_sig 1.2345678901234 0.000123456789012345 0 0n -0w 123456789012345f;1.23456789012 0.000123456789012 0 0n -0w 123456789012000f;"twelve significant digits, whatever the size"];
    .qunit.assertEquals[.qetl.snapshot.id_of[.qetl.segment.model_kind;.qetl.segment.canonical a];.qetl.snapshot.id_of[.qetl.segment.model_kind;.qetl.segment.canonical b];"and so is the id"]};

.qt.qetl.segment.core_fixes.test_the_stored_model_is_the_canonical_one_and_reads_back_as_it_is:{[t]
    r:.qt.qetl.segment.core_fixes.run_demo[.qt.qetl.segment.core_fixes.fit_rows[];.qt.qetl.segment.core_fixes.apply_rows[]];
    m:r`model;
    .qunit.assertEquals[.qetl.segment.canonical m;m;"a fitted model is canonical already"];
    .qetl.segment.pin_models enlist r`model_id;
    .qunit.assertEquals[.qetl.segment.load_model r`model_id;m;"and is what is stored under its id"];
    .qunit.assertEquals[.qetl.segment.anchor_of m;m`vol_anchor;"a model carries the volatility it was fitted at"];
    .qunit.assertTrue[null .qetl.segment.anchor_of `k`centroids!(3;());"a model stored before it did has none, and its window is read as it was"]};

.qt.qetl.segment.core_fixes.test_round_sig_and_curve_column_round_a_half_the_same_on_every_interpreter:{[t]
    / #3265: `long$ rounds a half away from zero on KDB-X and to even on PeachQ. round_sig of 123456789012.5 kept the twelfth digit
    / at 3 on one and 2 on the other; curve_column named 2.5ms curve_3ms on one and curve_2ms on the other, where 1.5ms was curve_2ms
    / too. A sub-millisecond horizon is named in microseconds, so two horizons never share a column.
    .qunit.assertEquals[.qetl.segment.round_sig 123456789012.5 -123456789012.5;123456789013 -123456789013f;"half away from zero"];
    .qunit.assertEquals[.qetl.segment.curve_column each 0D00:00:00.0025 0D00:00:00.0015 0D00:00:00.002 0D00:00:00.000000001 0D00:00:10;`curve_2500us`curve_1500us`curve_2ms`curve_1ns`curve_10000ms;"distinct names, whole milliseconds as before"]};

/ Identical non-zero markouts have a dev of float noise (5.6e-17), not a spread: the market's figure stands in.
.qt.qetl.segment.core_fixes.test_identical_markouts_have_no_spread:{[t]
    .qunit.assertEquals[.qetl.segment.spread 40#0.3;0f;"constant: zero, not noise"];
    .qunit.assertEquals[distinct .qetl.segment.volatility[40#`q;40#0.3;0f];enlist 1f;"so the market's 1 applies"];
    .qunit.assertTrue[0f<.qetl.segment.spread 1e6+0.5*-1 1 -1 1 0 0 0 0 0f;"a real spread on a large level"]};
