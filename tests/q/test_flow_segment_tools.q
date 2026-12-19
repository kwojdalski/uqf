/ test_flow_segment_tools.q - flow segmentation read back for an analyst (src/etl/core/segment_tools.q, .qetl.segment.tools, #3053):
/ what `uqs segment` and the uqs-mcp tools derived from it print.
/ .
/ WHAT IS HELD HERE, each as a reference value worked by hand:
/   two models compared: each of A's segments matched to B's nearest centroid in A's standardised space, the distance in A's units, the
/     label change and the share shift, the label shares compared whole; models on different columns refused by name;
/   a window's statistics, from flow_segment_stats's cells (#3061): entities, notional and shares per segment, two intervals' cells
/     added and their means weighed by entities, the breakdowns by venue and sym (largest first, cut at the limit and saying so), cells of
/     another configuration counted apart, the window half-open on the interval's start;
/   the cells across the tiers: the RDB's only those stamped after the HDB's newest partition, an RDB without the table, a gateway not
/     reached or refusing, each saying why;
/   a stored model described as it was fitted, and an id naming another kind of snapshot refused;
/   every bound refused by name: an unbounded, empty, reversed or over-long window, a breakdown limit out of range, a segmentation that is
/     not registered, a window no tier holds the table for.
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

/ --- a window's statistics, from flow_segment_stats's cells ----------------------------------------------------------------------------

/ The window's rows as cells, one interval: what flow_segment_stats1 would publish for them (.qpipe.transform.segment_cells.cells).
.qt.qetl.segment.tools.cells:{[] .qpipe.transform.segment_cells.cells update bar_start:2026.09.17D01:00:00 from .qt.qetl.segment.tools.window[]}

.qt.qetl.segment.tools.test_the_statistics_of_a_window_are_its_cells_summed:{[t]
    s:.qetl.segment.tools.summed[`public_trade_curve;.qt.qetl.segment.tools.cells[];20];
    .qunit.assertEquals[s`entities;4;"the configuration's four trades"];
    .qunit.assertEquals[s`notional;10f;"1+3+4+2"];
    .qunit.assertEquals[s`other_config;1;"the trade under another configuration is counted apart, not in"];
    g:s`segments;
    .qunit.assertEquals[g`label;`noise`informed;"by segment"];
    .qunit.assertEquals[g`entities;2 2;"two of each"];
    .qunit.assertEquals[g`share;0.5 0.5;"5 and 5 of 10"];
    .qunit.assertEquals[g`entity_share;0.5 0.5;"two of four"];
    .qunit.assertEquals[g`confidence;0.5 0.5;"each trade's 0.5"];
    .qunit.assertEquals[(s`models)`entities;enlist 4;"one model named"]};

/ Two intervals' cells add: entities, trades and notional sum, and a mean is weighted by the cells' entities.
.qt.qetl.segment.tools.test_two_intervals_cells_add_and_their_means_weigh_by_entities:{[t]
    w:.qt.qetl.segment.tools.window[];
    w:update confidence:0.2 0.8 0.5 0.5 0.5, bar_start:2026.09.17D01:00:00 2026.09.17D01:05:00 2026.09.17D01:00:00 2026.09.17D01:00:00 2026.09.17D01:00:00 from w;
    w:update segment:0, label:`noise from w where fill_id="2";
    s:.qetl.segment.tools.summed[`public_trade_curve;.qpipe.transform.segment_cells.cells w;20];
    g:first select from s`segments where segment=0;
    .qunit.assertEquals[g`entities;3;"trade 1 and 3 in one interval, trade 2 in the next"];
    .qunit.assertEquals[g`notional;8f;"1+4+3"];
    .qunit.assertEquals[g`confidence;0.5;"(0.2+0.5)/2 over two trades and 0.8 over one, weighed: 1.5/3"]};

.qt.qetl.segment.tools.test_a_breakdown_is_largest_first_and_says_when_it_is_cut:{[t]
    s:.qetl.segment.tools.summed[`public_trade_curve;.qt.qetl.segment.tools.cells[];1];
    v:s`by_venue;
    .qunit.assertEquals[distinct (v`rows)`venue;enlist `b;"b's notional is 6, a's 4"];
    .qunit.assertEquals[(v`rows)`share;(4%6),2%6;"within b: noise 4, informed 2"];
    .qunit.assertEquals[v`values;2;"two venues were there"];
    .qunit.assertTrue[v`truncated;"and one was left out"];
    w:(.qetl.segment.tools.summed[`public_trade_curve;.qt.qetl.segment.tools.cells[];20])`by_venue;
    .qunit.assertEquals[(w`rows)`venue;`b`b`a`a;"every venue, largest first"];
    .qunit.assertTrue[not w`truncated;"none left out"]};

.qt.qetl.segment.tools.test_a_window_is_half_open_on_the_intervals_start:{[t]
    `.qt.qetl.segment.tools.held set update bar_start:source_time from .qt.qetl.segment.tools.window[];
    r:.qetl.segment.tools.window_rows[`.qt.qetl.segment.tools.held;2026.09.17D01:00:00;2026.09.17D03:00:00];
    .qunit.assertEquals[r`fill_id;("1";"2");"from is in, to is out"]};

/ A saved table's symbols come back enumerated; they leave as plain symbols, which every interpreter's .j.j writes (PeachQ's refuses an
/ enumeration 'nyi).
.qt.qetl.segment.tools.test_a_saved_tables_enumerations_come_back_as_symbols:{[t]
    r:update bar_start:source_time from .qt.qetl.segment.tools.window[];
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
    .qunit.assertThrows[st[`nosuch;2026.09.17D00:00:00;2026.09.18D00:00:00;20];"no stack";"segment: nosuch is not a registered segmentation*";"an unknown segmentation"];
    .qunit.assertThrows[st[`public_trade_curve;2026.09.17D00:00:00;2026.09.18D00:00:00;20];"no stack";
        "segment: no tier holds a flow_segment_stats table*(no stack)";"no tier holds the table"]};

/ An infinite end is no end: its span overflows to a negative one that passed the max_span guard (#3197).
.qt.qetl.segment.tools.test_an_infinite_end_is_refused_as_unbounded:{[t]
    w:.qetl.segment.tools.require_window;
    .qunit.assertThrows[w[-0Wp];2026.01.01D00:00:00;"segment: a window needs both ends*";"from minus infinity"];
    .qunit.assertThrows[w[2026.01.01D00:00:00];0Wp;"segment: a window needs both ends*";"to infinity"];
    .qunit.assertThrows[w[-0Wp];0Wp;"segment: a window needs both ends*";"both"]};

/ --- across the tiers (#3061) ------------------------------------------------------------------------------------------------------------

/ A gateway standing in for the stack's: the HDB tier answers from `hdb_cells` (its newest partition 2026.09.17), the RDB tier runs the
/ program it was sent, as a TorQ tier's `value` does, against a flow_segment_stats in this process - after checking it was a .gw.syncexec.
.qt.qetl.segment.tools.gw:{[m]
    if[not `.gw.syncexec~m 0; '"not a .gw.syncexec"];
    if[`hdb~m 2; :$[(first m 1)~.qetl.segment.tools.through_program; 2026.09.17; .qt.qetl.segment.tools.hdb_cells]];
    if[not `rdb~m 2; '"routed to ",string m 2];
    value m 1}

/ The window's cells, stamped (`time`) on 2026.09.17 for two trades and 2026.09.18 for the other three.
.qt.qetl.segment.tools.stamped:{[] update time:2026.09.17D23:00:00 2026.09.17D23:00:00 2026.09.18D01:00:00 2026.09.18D01:00:00 2026.09.18D01:00:00 from
    .qpipe.transform.segment_cells.cells update bar_start:source_time from .qt.qetl.segment.tools.window[]}

/ The no-double-count rule: the RDB gives only the cells stamped on a day after the HDB's newest partition - a cell of a day the HDB
/ holds is the HDB's, even while an RDB still holds it too.
.qt.qetl.segment.tools.test_the_rdb_gives_only_cells_stamped_after_the_hdbs_newest_partition:{[t]
    `.qt.qetl.segment.tools.hdb_cells set 0#.qt.qetl.segment.tools.stamped[];
    `flow_segment_stats set .qt.qetl.segment.tools.stamped[];
    c:.qetl.segment.tools.cells[.qt.qetl.segment.tools.gw;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[c`tiers`reason;(`rdb`hdb;"");"both tiers read"];
    .qunit.assertEquals[count c`rows;3;"the three cells stamped on 2026.09.18, not the two of the HDB's day"];
    delete flow_segment_stats from `.};

/ A stack whose day rolls at 17:00 UTC: a cell stamped 18:05 UTC is on the day after the HDB's newest partition, so the RDB gives it.
.qt.qetl.segment.tools.test_the_rdb_cutoff_is_the_stack_calendars_not_utc_midnight:{[t]
    saved:(.qetl.io.calendar;.qetl.io.native_day_fn);
    `.qetl.io.calendar set "off=25200000000000,adj=0";
    `.qetl.io.native_day_fn set {[times] `date$times+0D07:00};
    `.qt.qetl.segment.tools.hdb_cells set 0#.qt.qetl.segment.tools.stamped[];
    `flow_segment_stats set update time:2026.09.17D18:05:00 2026.09.17D01:00:00 2026.09.17D18:05:00 2026.09.17D18:05:00 2026.09.17D18:05:00 from .qt.qetl.segment.tools.stamped[];
    c:.qetl.segment.tools.cells[.qt.qetl.segment.tools.gw;2026.09.17D00:00:00;2026.09.18D00:00:00];
    delete flow_segment_stats from `.;
    `.qetl.io.calendar set saved 0; `.qetl.io.native_day_fn set saved 1;
    .qunit.assertEquals[count c`rows;4;"the 18:05 cells (calendar day 09-18) are read, the 01:00 one (09-17, the HDB's) is not"]};

.qt.qetl.segment.tools.test_an_rdb_without_the_table_or_a_gateway_not_reached_says_why:{[t]
    `.qt.qetl.segment.tools.hdb_cells set .qt.qetl.segment.tools.stamped[];
    c:.qetl.segment.tools.cells[.qt.qetl.segment.tools.gw;2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[c`tiers`reason;(enlist `hdb;"the RDB holds no flow_segment_stats table");"the HDB alone, and why"];
    .qunit.assertEquals[count c`rows;5;"its five cells"];
    n:.qetl.segment.tools.cells["gateway1 is not running";2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[n`tiers`reason;(`symbol$();"gateway1 is not running");"no gateway, no HDB loaded here: no tier, and why"];
    f:.qetl.segment.tools.cells[{[m] '"access denied"};2026.09.17D00:00:00;2026.09.18D00:00:00];
    .qunit.assertTrue[f[`reason] like "reading the HDB through the gateway failed: access denied";"a refusal, named"]};

/ An HDB without the table, an RDB with it (a stack before the table's first end of day): the RDB alone, and the HDB named as the tier
/ not read - `rdb` never comes with an empty reason (#3063).
.qt.qetl.segment.tools.test_an_hdb_without_the_table_is_named_as_the_tier_not_read:{[t]
    `.qt.qetl.segment.tools.hdb_cells set ();
    `flow_segment_stats set .qt.qetl.segment.tools.stamped[];
    c:.qetl.segment.tools.cells[.qt.qetl.segment.tools.gw;2026.09.17D00:00:00;2026.09.18D00:00:00];
    delete flow_segment_stats from `.;
    .qunit.assertEquals[c`tiers`reason;(enlist `rdb;"the HDB holds no flow_segment_stats table");"the RDB alone, and why"];
    .qunit.assertEquals[count c`rows;3;"the RDB's cells stamped after the HDB's newest partition"]};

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
    .qunit.assertThrows[.qetl.segment.tools.model;`flow_model_absent;"segment: flow_model_absent is no stored model - see `uqs segment list`*";
        "an id never stored, refused in a model's words (#3063)"];
    .qunit.assertThrows[.qetl.segment.tools.model;"text";"segment: a model id is a non-null symbol*";"not a symbol"]};

.qt.qetl.segment.tools.test_two_stored_models_are_compared_by_id:{[t]
    a:.qt.qetl.segment.tools.store .qt.qetl.segment.tools.model_a[];
    b:.qt.qetl.segment.tools.store .qt.qetl.segment.tools.model_b[];
    c:.qetl.segment.tools.compare[a;b];
    .qunit.assertEquals[c`model_a`model_b;a,b;"named"];
    .qunit.assertEquals[(c`matches)`distance;1 0f;"what compare_models works out"]};

.qt.qetl.segment.tools.test_breakdown_sums_int_notional_without_wrapping:{[t]
    r:.qetl.segment.tools.breakdown[([] venue:`a`a`b; segment:0 1 0; label:`x`y`x; entities:1 1 1; notional:3#1500000000i);`venue;1];
    .qunit.assertEquals[distinct (r`rows)`venue;enlist `a;"venue a holds 3e9, not a wrapped int"]};

.qt.qetl.segment.tools.test_summed_sums_int_notional_without_wrapping:{[t]
    c:([] model_id:`m`m; config_id:2#.qetl.segment.config_id `public_trade_curve; segment:0 0; label:`a`a; venue:`v`v; sym:`s`s; entities:2 1; trades:2 1; notional:2#1500000000i; confidence:0.5 0.5; curve_end:1 1f; curve_peak:1 1f; curve_retain:1 1f; retain_entities:2 1);
    r:.qetl.segment.tools.summed[`public_trade_curve;c;20];
    .qunit.assertEquals[r`notional;3000000000f;"3e9, not a wrapped int"];
    .qunit.assertEquals[(first r`segments)`share;1f;"the share is of the real total"]};
