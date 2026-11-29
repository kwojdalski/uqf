/ segment_tools.q - flow segmentation read back for an analyst: the segmentations, a stored model, a window's segment statistics, two
/ models compared (.qetl.segment.tools, #3053).
/ .
/ `uqs segment list`, `show`, `model show` and `model diff` - and so the uqs-mcp tools derived from them, uqs_segment_* - each call ONE
/ function here, in a short-lived q, and print what it returns. Every number an analyst is shown is computed here; Python only shapes the
/ document. Nothing here writes: the models are read from the snapshot store (load_model, digest checked), the rows from the table a
/ caller has loaded, and each answer is bounded - a window of at most max_span, at most max_limit venues and syms in a breakdown, a model's
/ own k segments and d columns.
/ .
/ The pure parts (describe, stats_of, breakdown, compare_models) take what they read as arguments, so a test hands them a hand-built model
/ or rows and works the answer by hand.

\d .

/ The longest window a statistics read may span: an analyst's question is about days, and a month of a busy venue's trades is the most
/ one read loads.
.qetl.segment.tools.max_span:31D

/ The most venues, and the most syms, a breakdown lists - the largest by notional - and the default.
.qetl.segment.tools.max_limit:100
.qetl.segment.tools.default_limit:20

/ The most stored model ids a listing names per segmentation, the newest.
.qetl.segment.tools.listed_models:10

/ The tables statistics are read from: the batch job's, and the live job's (whose latest row per trade is the trade's segment now).
.qetl.segment.tools.tables:`flow_segment`flow_segment_live

/ The registered segmentations, as an analyst first meets them: what each groups, by what, into what, and the models stored for it.
/ @return a table: name, config_id, entity, features, window, model, label, input, models (how many are stored) and model_ids (the newest
/ listed_models of them, oldest first)
/ @throws error when the snapshot file is not a snapshot table
/ @eg `public_trade_curve in (.qetl.segment.tools.list[])`name  ->  1b
.qetl.segment.tools.list:{[]
    one:{[nm]
        d:.qetl.segment.def nm;
        s:d`spec;
        ids:(.qetl.segment.stored_models nm)`snapshot_id;
        `name`config_id`entity`features`window`model`label`input`models`model_ids!(
            nm;d`config_id;first s`entity;`symbol$(s`features)[;0];first s`window;first s`model;first s`label;s`input;count ids;
            (neg .qetl.segment.tools.listed_models&count ids)#ids)};
    names:key .qetl.segment.segmentations;
    $[count names; one each names;
      ([] name:`symbol$(); config_id:`symbol$(); entity:`symbol$(); features:(); window:`symbol$(); model:`symbol$(); label:`symbol$();
          input:`symbol$(); models:`long$(); model_ids:())]}

/ The registered segmentations whose configuration a model was fitted under.
/ @param cid a config_id
/ @return their names, empty when the configuration is no longer registered
/ @eg .qetl.segment.tools.named .qetl.segment.config_id `public_trade_curve  ->  enlist `public_trade_curve
.qetl.segment.tools.named:{[cid]
    names:key .qetl.segment.segmentations;
    names where cid=.qetl.segment.config_id each names}

/ A stored model's content, refusing an id that names another kind of snapshot.
/ @param id a snapshot id
/ @return the model dictionary
/ @throws error when the id is not a symbol, is not recorded, fails its digest, or names a snapshot that is not a fitted model
/ @eg .qetl.segment.tools.stored `flow_model_0000000000000000  ->  throws
.qetl.segment.tools.stored:{[id]
    if[not $[-11h=type id; not null id; 0b]; '"segment: a model id is a non-null symbol, a flow_model_ snapshot id"];
    s:.qetl.snapshot.require id;
    k:first s`kind;
    if[not k=.qetl.segment.model_kind; '"segment: ",string[id]," is a ",string[k]," snapshot, not a fitted model (",string[.qetl.segment.model_kind],")"];
    .qetl.snapshot.decode first s`content}

/ A fitted model as an analyst reads it: where it came from, its segments, its standardisation and its centroids.
/ @param id the model's id
/ @param m the model, as fit returns it
/ @return a dictionary: model_id, config_id, segmentations (the registered ones under its configuration), model_name, k, n_fit, fit_from,
/ fit_to, code_revision, grid (the horizons), segments (segment, label, size, share), standardisation (column, feature, mean, scale, weight)
/ and centroids (segment, label, column, feature, centroid in the column's own units; none for a model without centroids)
/ @eg {(.qetl.segment.tools.describe[x`model_id;x`model])`k} .qetl.segment.demo[]  ->  3
.qetl.segment.tools.describe:{[id;m]
    segs:([] segment:til m`k; label:m`labels; size:m`sizes; share:m`share);
    std:([] column:m`columns; feature:m`owner; mean:m`mean; scale:m`scale; weight:m`weights);
    cents:select segment, label, column, feature, centroid from .qetl.segment.model_rows m;
    `model_id`config_id`segmentations`model_name`k`n_fit`fit_from`fit_to`code_revision`grid`segments`standardisation`centroids!(
        id;m`config_id;.qetl.segment.tools.named m`config_id;m`model_name;m`k;m`n_fit;m`fit_from;m`fit_to;m`code_revision;m`grid;segs;std;cents)}

/ A stored model, described.
/ @param id a flow_model_ snapshot id
/ @return as describe
/ @throws error as stored does
/ @eg .qetl.segment.tools.model `flow_model_0000000000000000  ->  throws
.qetl.segment.tools.model:{[id] .qetl.segment.tools.describe[id;.qetl.segment.tools.stored id]}

/ Refuse a window that is not bounded at both ends, is empty or reversed, or is longer than max_span.
/ @param range_from the start, inclusive, a timestamp
/ @param range_to the end, exclusive, a timestamp
/ @return null
/ @throws error naming what is wrong with the window
/ @eg .qetl.segment.tools.require_window[2026.09.17D00:00:00;2026.09.18D00:00:00]
.qetl.segment.tools.require_window:{[range_from;range_to]
    if[not all -12h=type each (range_from;range_to); '"segment: a window is two timestamps, from (inclusive) and to (exclusive)"];
    if[any null range_from,range_to; '"segment: a window needs both ends - an unbounded read is refused"];
    if[range_to<=range_from; '"segment: the window ends at ",string[range_to],", which is not after its start ",string range_from];
    if[(range_to-range_from)>.qetl.segment.tools.max_span;
        '"segment: the window is ",string[range_to-range_from]," long, more than the ",string[.qetl.segment.tools.max_span]," a statistics read may span - narrow it"];
    }

/ Refuse a breakdown limit outside 1 to max_limit.
/ @param n how many venues, and syms, a breakdown lists
/ @return n
/ @throws error when n is not a long in range
/ @eg .qetl.segment.tools.require_limit 20  ->  20
.qetl.segment.tools.require_limit:{[n]
    if[not $[-7h=type n; (n>=1) and n<=.qetl.segment.tools.max_limit; 0b];
        '"segment: a breakdown lists 1 to ",string[.qetl.segment.tools.max_limit]," venues and syms - the limit is a long in that range"];
    n}

/ The rows of a segment table in a window of source_time, half-open: the date partitions that can hold it first, when the table is a
/ partitioned one, so a read never maps more than the days around the window.
/ @param tbl the table's name
/ @param range_from the start, inclusive
/ @param range_to the end, exclusive
/ @return the rows, in the table's columns (and date, for a partitioned one), a saved table's enumerated columns as plain symbols
/ @eg count .qetl.segment.tools.window_rows[`.qetl.plant.flow_segment;2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  0
.qetl.segment.tools.window_rows:{[tbl;range_from;range_to]
    inside:((>=;`source_time;range_from);(<;`source_time;range_to));
    / a partition's date is the day a row was written, which is not before its trade and may be the day after (its curve ends then)
    days:((`date$range_from)-1),1+`date$range_to;
    where_:$[1b~.Q.qp value tbl; enlist[(within;`date;days)],inside; inside];
    t:.qetl.query.local[`storage;{[tbl;where_] ?[tbl;where_;0b;()]};(tbl;where_)];
    / decoded here, where the HDB's rows come in: every answer built from them is JSON, and PeachQ's .j.j refuses an enumeration 'nyi
    / where KDB-X's writes its symbols
    flip .qetl.mapped.plain each flip t}

/ One breakdown of a window's rows by a column: each value's rows and notional per segment, and the share of the value's notional each
/ segment has. Only the `limit` values with the most notional are listed.
/ @param r the rows: the column, segment, label and notional
/ @param c the column, venue or sym
/ @param limit how many values to list
/ @return a dictionary: rows (c, segment, label, entities, notional, share - largest value first), values (how many there were) and
/ truncated (whether some were left out)
/ @eg (.qetl.segment.tools.breakdown[([] venue:`a`a`b; segment:0 1 0; label:`x`y`x; notional:1 3 1f);`venue;1])`values  ->  2
.qetl.segment.tools.breakdown:{[r;c;limit]
    t:([] grp:r c; segment:r`segment; label:r`label; notional:r`notional);
    tot:`notional xdesc 0!select notional:sum notional by grp from t;
    keep:limit sublist tot`grp;
    b:`grp`segment xasc 0!select entities:count i, notional:sum notional by grp, segment, label from t where grp in keep;
    b:update share:notional%sum notional by grp from b;
    b:b iasc keep?b`grp;
    `rows`values`truncated!((c,1_cols b) xcol b;count tot;limit<count tot)}

/ A window's segment statistics, from its rows: what share of the flow each segment is, overall, by venue and by sym, and the mean shape
/ of its curve.
/ .
/ The rows counted are the segmentation's configuration's (config_id); a row made under another is counted apart (other_config), never
/ mixed in, since its segments are another grouping. A live table's latest row per trade is the trade's segment now, so it is the one
/ counted.
/ @param name a registered segmentation
/ @param tbl the table the rows are from, one of tables
/ @param t the rows, in the table's columns
/ @param limit how many venues and syms each breakdown lists
/ @return a dictionary: entities, trades, notional, other_config (rows under another configuration), models (model_id, entities),
/ segments (segment, label, entities, trades, notional, share of notional, entity_share, mean confidence and mean curve_end, curve_peak and
/ curve_retain), by_venue and by_sym (as breakdown returns)
/ @throws error when the segmentation is not registered, or the limit is out of range
/ @eg (.qetl.segment.tools.stats_of[`public_trade_curve;`flow_segment;(.qetl.segment.demo[])`rows;20])`entities  ->  180
.qetl.segment.tools.stats_of:{[name;tbl;t;limit]
    cid:.qetl.segment.config_id name;
    .qetl.segment.tools.require_limit limit;
    if[tbl=`flow_segment_live; t:0!select by venue, fill_id from t];
    other:count select from t where not config_id=cid;
    r:select from t where config_id=cid;
    tot:sum r`notional;
    n:count r;
    segs:0!select entities:count i, trades:sum n_trades, notional:sum notional, confidence:avg confidence, curve_end:avg curve_end,
        curve_peak:avg curve_peak, curve_retain:avg curve_retain by segment, label from r;
    segs:`segment`label`entities`trades`notional`share`entity_share`confidence`curve_end`curve_peak`curve_retain#
        update share:notional%tot, entity_share:entities%n from segs;
    models:0!select entities:count i by model_id from r;
    `entities`trades`notional`other_config`models`segments`by_venue`by_sym!(
        n;sum r`n_trades;tot;other;models;segs;.qetl.segment.tools.breakdown[r;`venue;limit];.qetl.segment.tools.breakdown[r;`sym;limit])}

/ A segmentation's statistics over a window of the table loaded here.
/ @param name a registered segmentation
/ @param tbl flow_segment or flow_segment_live
/ @param range_from the start, inclusive
/ @param range_to the end, exclusive
/ @param limit how many venues and syms each breakdown lists
/ @return the window (segmentation, config_id, table, range_from, range_to) and what stats_of returns
/ @throws error naming the segmentation, the table, the window or the limit refused, or a table this process has not loaded
/ @eg .qetl.segment.tools.stats[`public_trade_curve;`flow_segment;2026.09.17D00:00:00;2026.10.30D00:00:00;20]  ->  throws
.qetl.segment.tools.stats:{[name;tbl;range_from;range_to;limit]
    cid:.qetl.segment.config_id name;
    if[not tbl in .qetl.segment.tools.tables; '"segment: ",string[tbl]," is not a segment table - one of ",", " sv string .qetl.segment.tools.tables];
    .qetl.segment.tools.require_window[range_from;range_to];
    .qetl.segment.tools.require_limit limit;
    if[not tbl in tables[]; '"segment: no ",string[tbl]," table is loaded - the HDB holds no segment rows of that table yet"];
    (`segmentation`config_id`table`range_from`range_to!(name;cid;tbl;range_from;range_to)),
        .qetl.segment.tools.stats_of[name;tbl;.qetl.segment.tools.window_rows[tbl;range_from;range_to];limit]}

/ Two fitted models compared: how far each segment's centroid moved, whether its label changed, and how the flow's shares shifted.
/ .
/ A's segments are matched to B's nearest centroid, both in A's standardised and weighted space (the space A assigns in), so the distance
/ is in A's units. Models fitted on different columns are refused: their centroids are in different spaces. A model without centroids
/ (the rule-based tiers) has no centroid distance; its label shares are still compared.
/ @param ida the first model's id
/ @param ma the first model
/ @param idb the second model's id
/ @param mb the second model
/ @return a dictionary: model_a, model_b, same_config, fit_a and fit_b (fit_from, fit_to, n_fit), labels (label, share_a, share_b, shift),
/ matches (segment_a, label_a, segment_b, label_b, distance, label_changed, share_a, share_b, shift - empty without centroids) and
/ distances (A's segments by B's)
/ @throws error when the two were fitted on different columns
/ @eg {(.qetl.segment.tools.compare_models[x`model_id;x`model;x`model_id;x`model])`same_config} .qetl.segment.demo[]  ->  1b
.qetl.segment.tools.compare_models:{[ida;ma;idb;mb]
    if[not (ma`columns)~mb`columns;
        '"segment: ",string[ida]," was fitted on columns ",(", " sv string ma`columns)," and ",string[idb]," on ",(", " sv string mb`columns),
            " - their centroids are in different spaces"];
    labs:distinct (ma`labels),mb`labels;
    share:{[m;l] sum (m`share) where (m`labels)=l};
    labels:update shift:share_b-share_a from ([] label:labs; share_a:share[ma] each labs; share_b:share[mb] each labs);
    both:(0<count ma`centroids_raw) and 0<count mb`centroids_raw;
    / a model's raw centroids (k vectors of d) in A's space: standardised and weighted, as A assigns
    into:{[m;c] flip (m`weights)*.qf.math.zscore_apply[`mean`scale!(m`mean;m`scale);flip c]}[ma];
    d:$[both; {[zb;x] {sqrt sum x*x} each zb-\:x}[into mb`centroids_raw] each into ma`centroids_raw; ()];
    nb:{x?min x} each d;
    matches:$[both;
        update label_changed:not label_a=label_b, shift:share_b-share_a from
            ([] segment_a:til ma`k; label_a:ma`labels; segment_b:nb; label_b:(mb`labels) nb; distance:min each d; share_a:ma`share; share_b:(mb`share) nb);
        ([] segment_a:`long$(); label_a:`symbol$(); segment_b:`long$(); label_b:`symbol$(); distance:`float$(); share_a:`float$(); share_b:`float$();
            label_changed:`boolean$(); shift:`float$())];
    fit:`fit_from`fit_to`n_fit;
    `model_a`model_b`same_config`fit_a`fit_b`labels`matches`distances!(ida;idb;(ma`config_id)=mb`config_id;fit#ma;fit#mb;labels;matches;d)}

/ Two stored models, compared.
/ @param ida a flow_model_ snapshot id
/ @param idb another
/ @return as compare_models
/ @throws error as stored and compare_models do
/ @eg .qetl.segment.tools.compare[`flow_model_0000000000000000;`flow_model_0000000000000001]  ->  throws
.qetl.segment.tools.compare:{[ida;idb] .qetl.segment.tools.compare_models[ida;.qetl.segment.tools.stored ida;idb;.qetl.segment.tools.stored idb]}

\d .
