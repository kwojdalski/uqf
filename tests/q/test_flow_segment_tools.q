/ test_flow_segment_tools.q - flow segmentation read back for an analyst (src/etl/core/segment_tools.q, .qetl.segment.tools, #3053):
/ what `uqs segment` and the uqs-mcp tools derived from it print.
/ .
/ WHAT IS HELD HERE, each as a reference value worked by hand:
/   two models compared: each of A's segments matched to B's nearest centroid in A's standardised space, the distance in A's units, the
/     label change and the share shift, the label shares compared whole; models on different columns refused by name;
/   a window's statistics: entities, notional and shares per segment, the breakdowns by venue and sym (largest first, cut at the limit and
/     saying so), rows of another configuration counted apart, a live trade's latest row the one counted, the window half-open;
/   a stored model described as it was fitted, and an id naming another kind of snapshot refused;
/   every bound refused by name: an unbounded, empty, reversed or over-long window, a breakdown limit out of range, a table that is not
/     a segment table, a segmentation that is not registered.
/ .
/ THE HAND MODELS have two columns, no standardisation (mean 0, scale 1, weight 1) unless a test says otherwise, so a distance is the
/ plain Euclidean one between centroids.

.qt.qetl.segment.tools.dir:"build/test-status-flow-segment-tools"

.qt.qetl.segment.tools.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.segment.tools.dir];
    system"mkdir -p ",.qt.qetl.segment.tools.dir;
    }

.qt.qetl.segment.tools.setUp_fresh:{[] .qt.support.reset_snapshots[]; }

/ --- builders -----------------------------------------------------------------------------------------------------------------------

/ The configuration the hand rows and models are made under: the shipped segmentation's.
.qt.qetl.segment.tools.cid:{[] .qetl.segment.config_id `public_trade_curve}

/ A hand-built model of two columns.
/ @param cents its centroids, each a pair
/ @param labels the segments' names
/ @param share each segment's notional share
/ @param scale the scale of each column
.qt.qetl.segment.tools.model:{[cents;labels;share;scale]
    k:count cents;
    `config_id`model_name`columns`owner`mean`scale`weights`grid`curve_idx`k`centroids`centroids_raw`labels`sizes`share`fit_from`fit_to`n_fit`code_revision!(
        .qt.qetl.segment.tools.cid[];`kmeans;`x`y;`fx`fy;0 0f;scale;1 1f;enlist 0D00:00:01;`long$();k;cents%\:scale;cents;labels;k#10;share;
        2026.09.10D00:00:00;2026.09.17D00:00:00;10*k;1)}

.qt.qetl.segment.tools.model_a:{[] .qt.qetl.segment.tools.model[(0 0f;3 4f);`a`b;0.6 0.4;1 1f]}
.qt.qetl.segment.tools.model_b:{[] .qt.qetl.segment.tools.model[(3 4f;0 1f);`b`c;0.5 0.5;1 1f]}

/ Store a model in the snapshot store, as a fit's pin does.
/ @return its id
.qt.qetl.segment.tools.store:{[m]
    .qetl.snapshot.record_as[.qetl.snapshot.id_of[.qetl.segment.model_kind;m];.qetl.segment.model_kind;m;`test;"a model for a test"]}

/ flow_segment rows, from a table of the columns a test sets; the rest are the shape's nulls.
/ @param t venue, fill_id, sym, source_time, segment, label, notional and config_id per row
.qt.qetl.segment.tools.rows:{[t]
    s:.qetl.plant.shape `flow_segment;
    n:count t;
    nul:{[n;x] $[0h=type x; n#enlist ""; n#x 0N]}[n] each flip s;
    base:flip nul;
    base:update n_trades:1, model_id:`flow_model_eg, confidence:0.5 from base;
    base,'t}

/ Four rows of the configuration and one of another: venue a (notional 1 + 3) and b (6), sym X and Y.
.qt.qetl.segment.tools.window:{[]
    cid:.qt.qetl.segment.tools.cid[];
    .qt.qetl.segment.tools.rows ([] venue:`a`a`b`b`a; fill_id:("1";"2";"3";"4";"5"); sym:`X`X`Y`Y`X;
        source_time:2026.09.17D01:00:00+0D01*til 5; segment:0 1 0 1 0; label:`noise`informed`noise`informed`noise;
        notional:1 3 4 2 100f; config_id:(4#cid),`flow_segmentation_other)}

/ --- two models compared --------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.tools.test_each_segment_is_matched_to_the_nearest_centroid_of_the_other_model:{[t]
    c:.qetl.segment.tools.compare_models[`ma;.qt.qetl.segment.tools.model_a[];`mb;.qt.qetl.segment.tools.model_b[]];
    m:c`matches;
    .qunit.assertEquals[m`segment_b;1 0;"A's (0,0) is nearest B's (0,1), A's (3,4) is B's (3,4)"];
    .qunit.assertEquals[m`distance;1 0f;"the distances, by hand"];
    .qunit.assertEquals[m`label_changed;10b;"a became c; b stayed b"];
    .qunit.assertEquals[m`shift;-0.1 0.1;"0.6 to 0.5, and 0.4 to 0.5"];
    .qunit.assertEquals[c`distances;(5 1f;0f,sqrt 18f);"every pair: A's segments by B's"];
    .qunit.assertTrue[c`same_config;"both were fitted under the shipped configuration"]};

.qt.qetl.segment.tools.test_a_distance_is_in_the_first_models_standardised_space:{[t]
    a:.qt.qetl.segment.tools.model[(0 0f;3 4f);`a`b;0.6 0.4;2 2f];
    c:.qetl.segment.tools.compare_models[`ma;a;`mb;.qt.qetl.segment.tools.model_b[]];
    .qunit.assertEquals[(c`matches)`distance;0.5 0f;"a scale of 2 halves A's distances"]};

.qt.qetl.segment.tools.test_label_shares_are_compared_whole:{[t]
    c:.qetl.segment.tools.compare_models[`ma;.qt.qetl.segment.tools.model_a[];`mb;.qt.qetl.segment.tools.model_b[]];
    labs:c`labels;
    .qunit.assertEquals[labs`label;`a`b`c;"every label of either"];
    .qunit.assertEquals[labs`share_a;0.6 0.4 0f;"A's shares; c is not A's"];
    .qunit.assertEquals[labs`share_b;0 0.5 0.5;"B's shares; a is not B's"];
    .qunit.assertEquals[labs`shift;-0.6 0.1 0.5;"the shifts"]};

.qt.qetl.segment.tools.test_models_on_different_columns_are_refused:{[t]
    b:@[.qt.qetl.segment.tools.model_b[];`columns;:;`x`z];
    .qunit.assertThrows[.qetl.segment.tools.compare_models[`ma;.qt.qetl.segment.tools.model_a[];`mb];b;
        "segment: ma was fitted on columns x, y and mb on x, z*";"centroids in different spaces are not compared"]};

.qt.qetl.segment.tools.test_without_centroids_only_the_label_shares_are_compared:{[t]
    b:@[.qt.qetl.segment.tools.model_b[];`centroids_raw;:;()];
    c:.qetl.segment.tools.compare_models[`ma;.qt.qetl.segment.tools.model_a[];`mb;b];
    .qunit.assertEquals[count c`matches;0;"no centroid, no match"];
    .qunit.assertEquals[(c`labels)`shift;-0.6 0.1 0.5;"the shares still"]};

/ --- a window's statistics ------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.tools.test_the_statistics_of_a_window_are_its_segments_shares:{[t]
    s:.qetl.segment.tools.stats_of[`public_trade_curve;`flow_segment;.qt.qetl.segment.tools.window[];20];
    .qunit.assertEquals[s`entities;4;"the configuration's four rows"];
    .qunit.assertEquals[s`notional;10f;"1+3+4+2"];
    .qunit.assertEquals[s`other_config;1;"the row under another configuration is counted apart, not in"];
    g:s`segments;
    .qunit.assertEquals[g`label;`noise`informed;"by segment"];
    .qunit.assertEquals[g`entities;2 2;"two of each"];
    .qunit.assertEquals[g`share;0.5 0.5;"5 and 5 of 10"];
    .qunit.assertEquals[g`entity_share;0.5 0.5;"two of four"];
    .qunit.assertEquals[(s`models)`entities;enlist 4;"one model named"]};

.qt.qetl.segment.tools.test_a_breakdown_is_largest_first_and_says_when_it_is_cut:{[t]
    s:.qetl.segment.tools.stats_of[`public_trade_curve;`flow_segment;.qt.qetl.segment.tools.window[];1];
    v:s`by_venue;
    .qunit.assertEquals[distinct (v`rows)`venue;enlist `b;"b's notional is 6, a's 4"];
    .qunit.assertEquals[(v`rows)`share;(4%6),2%6;"within b: noise 4, informed 2"];
    .qunit.assertEquals[v`values;2;"two venues were there"];
    .qunit.assertTrue[v`truncated;"and one was left out"];
    w:(.qetl.segment.tools.stats_of[`public_trade_curve;`flow_segment;.qt.qetl.segment.tools.window[];20])`by_venue;
    .qunit.assertEquals[(w`rows)`venue;`b`b`a`a;"every venue, largest first"];
    .qunit.assertTrue[not w`truncated;"none left out"]};

.qt.qetl.segment.tools.test_a_live_trades_latest_row_is_its_segment:{[t]
    r:.qt.qetl.segment.tools.window[];
    later:update segment:1, label:`informed, source_time:source_time+0D00:00:01 from 1#r;
    s:.qetl.segment.tools.stats_of[`public_trade_curve;`flow_segment_live;r,later;20];
    .qunit.assertEquals[s`entities;4;"trade 1 is counted once"];
    .qunit.assertEquals[(s`segments)`entities;1 3;"in the segment its latest row gives"];
    b:.qetl.segment.tools.stats_of[`public_trade_curve;`flow_segment;r,later;20];
    .qunit.assertEquals[b`entities;5;"the batch table's rows are each an entity"]};

.qt.qetl.segment.tools.test_a_window_is_half_open:{[t]
    `.qt.qetl.segment.tools.held set .qt.qetl.segment.tools.window[];
    r:.qetl.segment.tools.window_rows[`.qt.qetl.segment.tools.held;2026.09.17D01:00:00;2026.09.17D03:00:00];
    .qunit.assertEquals[r`fill_id;("1";"2");"from is in, to is out"]};

/ A saved table's symbols come back enumerated; they leave as plain symbols, which every interpreter's .j.j writes (PeachQ's refuses an
/ enumeration 'nyi).
.qt.qetl.segment.tools.test_a_saved_tables_enumerations_come_back_as_symbols:{[t]
    r:.qt.qetl.segment.tools.window[];
    `.qt.qetl.segment.tools.domain set distinct r[`venue],r`label;
    `.qt.qetl.segment.tools.held set update venue:`.qt.qetl.segment.tools.domain$venue, label:`.qt.qetl.segment.tools.domain$label from r;
    w:.qetl.segment.tools.window_rows[`.qt.qetl.segment.tools.held;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[type each w`venue`label;11 11h;"plain symbols"];
    .qunit.assertEquals[w`venue;r`venue;"the same symbols"];
    .qunit.assertEquals[.j.j w`label;.j.j r`label;"written as the symbols"]};

.qt.qetl.segment.tools.test_every_bound_is_refused_by_name:{[t]
    w:.qetl.segment.tools.require_window;
    .qunit.assertThrows[w[0Np];2026.09.18D00:00:00;"segment: a window needs both ends*";"unbounded"];
    .qunit.assertThrows[w[2026.09.18D00:00:00];2026.09.17D00:00:00;"segment: the window ends at*";"reversed"];
    .qunit.assertThrows[w[2026.09.01D00:00:00];2026.10.03D00:00:00;"segment: the window is 32D*";"longer than max_span"];
    .qunit.assertThrows[w[2026.09.17];2026.09.18;"segment: a window is two timestamps*";"dates are not timestamps"];
    .qunit.assertEquals[w[2026.09.01D00:00:00;2026.10.02D00:00:00];::;"exactly max_span is allowed"];
    .qunit.assertThrows[.qetl.segment.tools.require_limit;101;"segment: a breakdown lists 1 to 100*";"over the limit"];
    .qunit.assertThrows[.qetl.segment.tools.require_limit;0;"segment: a breakdown lists 1 to 100*";"under it"];
    st:.qetl.segment.tools.stats;
    .qunit.assertThrows[st[`public_trade_curve;`trade;2026.09.17D00:00:00;2026.09.18D00:00:00];20;"segment: trade is not a segment table*";"another table"];
    .qunit.assertThrows[st[`nosuch;`flow_segment;2026.09.17D00:00:00;2026.09.18D00:00:00];20;"segment: nosuch is not a registered segmentation*";"an unknown segmentation"]};

/ --- the segmentations and a stored model ----------------------------------------------------------------------------------------------

.qt.qetl.segment.tools.test_a_listing_names_the_models_stored_for_each_segmentation:{[t]
    id:.qt.qetl.segment.tools.store .qt.qetl.segment.tools.model_a[];
    seg:.qetl.segment.tools.list[];
    one:first select from seg where name=`public_trade_curve;
    .qunit.assertEquals[one`config_id;.qt.qetl.segment.tools.cid[];"its configuration"];
    .qunit.assertEquals[one`models;1;"the model stored under it"];
    .qunit.assertEquals[one`model_ids;enlist id;"by id"];
    .qunit.assertEquals[one`model;`kmeans;"its model kind"];
    .qunit.assertTrue[`markout_curve in one`features;"its features by name"];
    .qunit.assertEquals[(first select from seg where name=`public_trade_market_state)`models;0;"none under the other"]};

.qt.qetl.segment.tools.test_a_stored_model_is_described_as_it_was_fitted:{[t]
    id:.qt.qetl.segment.tools.store .qt.qetl.segment.tools.model_a[];
    d:.qetl.segment.tools.model id;
    .qunit.assertEquals[d`model_id;id;"named"];
    .qunit.assertEquals[d`segmentations;enlist `public_trade_curve;"the segmentation declared under its configuration"];
    .qunit.assertEquals[(d`segments)`label;`a`b;"its segments"];
    .qunit.assertEquals[(d`standardisation)`column;`x`y;"its columns"];
    .qunit.assertEquals[(d`centroids)`centroid;0 0 3 4f;"each centroid in its column's units, segment by segment"];
    .qunit.assertEquals[d`fit_to;2026.09.17D00:00:00;"the end of its fit window"]};

.qt.qetl.segment.tools.test_an_id_of_another_kind_of_snapshot_is_refused:{[t]
    .qetl.snapshot.record_as[`markout_eg;`markout;enlist[`a]!enlist 1;`test;"not a model"];
    .qunit.assertThrows[.qetl.segment.tools.model;`markout_eg;"segment: markout_eg is a markout snapshot, not a fitted model*";"by kind"];
    .qunit.assertThrows[.qetl.segment.tools.model;`flow_model_absent;"snapshot: flow_model_absent is not recorded*";"an id never stored"];
    .qunit.assertThrows[.qetl.segment.tools.model;"text";"segment: a model id is a non-null symbol*";"not a symbol"]};

.qt.qetl.segment.tools.test_two_stored_models_are_compared_by_id:{[t]
    a:.qt.qetl.segment.tools.store .qt.qetl.segment.tools.model_a[];
    b:.qt.qetl.segment.tools.store .qt.qetl.segment.tools.model_b[];
    c:.qetl.segment.tools.compare[a;b];
    .qunit.assertEquals[c`model_a`model_b;a,b;"named"];
    .qunit.assertEquals[(c`matches)`distance;1 0f;"what compare_models works out"]};
