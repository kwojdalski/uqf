/ segment_tools.q - flow segmentation read back for an analyst: the segmentations, a stored model, a window's segment statistics, two
/ models compared (.qetl.segment.tools, #3053).
/ .
/ `uqs segment list`, `show`, `model show` and `model diff` - and so the uqs-mcp tools derived from them, uqs_segment_* - each call ONE
/ function here, in a short-lived q, and print what it returns; Python only shapes the document. Nothing here writes, and each answer
/ is bounded - a window of at most max_span, at most max_limit venues and syms in a breakdown, a model's own k segments and d columns.
/ .
/ WHAT IS READ. The registry and the snapshot store (load_model, digest checked) for the segmentations and the models. For a window's
/ statistics, flow_segment_stats (#3061): the cells flow_segment_stats1 publishes as assignments arrive and
/ hdb_flow_segment_stats_backfill re-derives (.qpipe.transform.segment_cells.cells, the one computation). They are read through the stack's
/ gateway from the RDB and the HDB - the RDB's only those stamped after the HDB's newest partition, so none twice - or, with no stack,
/ from the HDB this process loaded; the answer's `tiers` says which. A window's statistics are its cells summed: no trade is read here.
/ .
/ The pure parts (describe, summed, breakdown, compare_models) take what they read as arguments, so a test hands them a hand-built model
/ or cells and works the answer by hand.

\d .

/ The longest window a statistics read may span: an analyst's question is about days, and a month of a busy venue's trades is the most
/ one read loads.
.qetl.segment.tools.max_span:31D

/ The most venues, and the most syms, a breakdown lists - the largest by notional - and the default.
.qetl.segment.tools.max_limit:100
.qetl.segment.tools.default_limit:20

/ The most stored model ids a listing names per segmentation, the newest.
.qetl.segment.tools.listed_models:10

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
/ @throws error when the id is not a symbol, names no stored snapshot (refused here, in a model's words, not the store's - #3063), fails
/ its digest, or names a snapshot that is not a fitted model
/ @eg .qetl.segment.tools.stored `flow_model_0000000000000000  ->  throws
.qetl.segment.tools.stored:{[id]
    if[not $[-11h=type id; not null id; 0b]; '"segment: a model id is a non-null symbol, a flow_model_ snapshot id"];
    if[not id in (.qetl.snapshot.audit[])`snapshot_id; '"segment: ",string[id]," is no stored model - see `uqs segment list` for the models stored"];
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
    / an infinite end is no end either, and its span overflows past the max_span guard below (#3197)
    if[any (null range_from,range_to) or (range_from,range_to) in -0W 0Wp; '"segment: a window needs both ends - an unbounded read is refused"];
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

/ The program the HDB runs for a window's cells: bar_start in [a, b), from the date partitions the window can be filed under, which the caller computes and sends as `span`, with .qetl.io.hdb_dates to drop the neighbors that hold none (a cell's `time` is its
/ interval's end, so the day's last cell is in the next date's partition), its enumerations decoded where they are read; nothing when the
/ HDB has no such table. Sent as text with its arguments, so a TorQ tier's `value` applies it (.qetl.compare.on_tier).
.qetl.segment.tools.hdb_program:"{[a;b;span;prune] $[`flow_segment_stats in tables[]; [ds:prune[`flow_segment_stats;`bar_start;a;b;span]; flip {$[(abs type x) within 20 76h; value x; x]} each flip select from flow_segment_stats where date in ds, bar_start>=a, bar_start<b]; ()]}"

/ The program the HDB runs for its newest date partition, null when it has none. Its one argument is unused: a program sent with none
/ would be `value`d as a list of one string, not applied.
.qetl.segment.tools.through_program:"{[unused] p:@[value;`.Q.pv;{[e] ()}]; $[(14h=type p) and 0<count p; max p; 0Nd]}"

/ The program the RDB runs for a window's cells: bar_start in [a, b), stamped (`time`) at or after d - the first instant after the HDB's newest partition's day, in the stack's calendar, never UTC midnight - so
/ no cell the HDB holds is read twice; nothing when the RDB has no such table.
.qetl.segment.tools.rdb_program:"{[a;b;d] $[`flow_segment_stats in tables[]; select from flow_segment_stats where bar_start>=a, bar_start<b, time>=d; ()]}"

/ The cells of a window, from this process's own HDB (the one `uqs segment show` loads): bar_start in [a, b), the date partitions a day
/ either side first, the enumerations decoded - every answer built from them is JSON, and PeachQ's .j.j refuses an enumeration 'nyi.
/ @param tbl the table's name
/ @param range_from the start, inclusive
/ @param range_to the end, exclusive
/ @return the rows, without the HDB's date
/ @eg count .qetl.segment.tools.window_rows[`.qetl.plant.flow_segment_stats;2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  0
.qetl.segment.tools.window_rows:{[tbl;range_from;range_to]
    inside:((>=;`bar_start;range_from);(<;`bar_start;range_to));
    days:.qetl.io.hdb_dates[tbl;`bar_start;range_from;range_to;.qetl.io.partition_span[range_from;range_to]];
    where_:$[1b~.Q.qp value tbl; enlist[(in;`date;days)],inside; inside];
    t:.qetl.query.local[`storage;{[tbl;where_] ?[tbl;where_;0b;()]};(tbl;where_)];
    (cols[t] except `date)#flip .qetl.mapped.plain each flip t}

/ A window's cells, across the tiers: through the stack's gateway the HDB's and the RDB's - the RDB's only those stamped after the HDB's
/ newest partition, so a cell is never read twice - or, when the gateway was not reached or did not answer, this process's own HDB.
/ @param gw the stack's gateway: a handle, a function standing in for one, or - when it was not reached - why, as a string
/ @param range_from the start, inclusive
/ @param range_to the end, exclusive
/ @return a dictionary: tiers (the tiers whose cells were read, of `rdb`hdb), reason (why a tier was not read - each tier not read is
/ named, so `rdb alone has a reason - or "") and rows (the cells; an empty list when no tier holds the table)
/ @eg (.qetl.segment.tools.cells["no stack";2026.09.17D00:00:00;2026.09.18D00:00:00])`reason  ->  "no stack"
.qetl.segment.tools.cells:{[gw;range_from;range_to]
    local:{[why;a;b]
        here:`flow_segment_stats in tables[];
        `tiers`reason`rows!($[here; enlist `hdb; `symbol$()];why;$[here; .qetl.segment.tools.window_rows[`flow_segment_stats;a;b]; ()])};
    if[10h=type gw; :local[gw;range_from;range_to]];
    ask:{[gw;tier;prog;args] .[.qetl.compare.on_tier;(gw;tier;"flow_segment_stats cells on ",string tier;prog;args);{[e] (`failed;e)}]};
    failed:{[r] (0h=type r) and `failed~first r};
    through:ask[gw;`hdb;.qetl.segment.tools.through_program;enlist 0b];
    h:ask[gw;`hdb;.qetl.segment.tools.hdb_program;(range_from;range_to;.qetl.io.partition_span[range_from;range_to];.qetl.io.hdb_dates)];
    if[failed[through] or failed h; :local["reading the HDB through the gateway failed: ",last $[failed through; through; h];range_from;range_to]];
    r:ask[gw;`rdb;.qetl.segment.tools.rdb_program;(range_from;range_to;$[null day:first (),through; 0Np; .qetl.io.plant_day_start day+1])];
    whyr:$[failed r; "reading the RDB through the gateway failed: ",last r; not 98h=type r; "the RDB holds no flow_segment_stats table"; ""];
    whyh:$[98h=type h; ""; "the HDB holds no flow_segment_stats table"];
    why:$[count whyh; whyh,$[count whyr; "; ",whyr; ""]; whyr];
    tiers:`rdb`hdb where (98h=type r;98h=type h);
    rows:$[(98h=type h) and 98h=type r; {[c;t] c#t}[cols[h] inter cols r] each (h;r); 98h=type h; enlist h; 98h=type r; enlist r; ()];
    `tiers`reason`rows!(tiers;why;$[count rows; (,/) rows; ()])}

/ One breakdown of a window's cells by a column: each value's entities and notional per segment, and the share of the value's notional
/ each segment has. Only the `limit` values with the most notional are listed.
/ @param r the cells: the column, segment, label, entities and notional
/ @param c the column, venue or sym
/ @param limit how many values to list
/ @return a dictionary: rows (c, segment, label, entities, notional, share - largest value first), values (how many there were) and
/ truncated (whether some were left out)
/ @eg (.qetl.segment.tools.breakdown[([] venue:`a`a`b; segment:0 1 0; label:`x`y`x; entities:1 1 1; notional:1 3 1f);`venue;1])`values  ->  2
.qetl.segment.tools.breakdown:{[r;c;limit]
    t:([] grp:r c; segment:r`segment; label:r`label; entities:`long$r`entities; notional:`float$r`notional);
    tot:`notional xdesc 0!select notional:sum notional by grp from t;
    keep:limit sublist tot`grp;
    b:`grp`segment xasc 0!select entities:sum entities, notional:sum notional by grp, segment, label from t where grp in keep;
    b:update share:notional%sum notional by grp from b;
    b:b iasc keep?b`grp;
    `rows`values`truncated!((c,1_cols b) xcol b;count tot;limit<count tot)}

/ A window's statistics, read from flow_segment_stats's cells: the window's cells summed - entities, trades and notional added, each mean
/ the entity-weighted mean of the cells' (curve_retain by the trades that had one: retain_entities) - overall, by segment, by venue and by sym. Nothing is
/ computed from a trade here: the cells are flow_segment_stats1's (.qpipe.transform.segment_cells.cells).
/ .
/ The cells counted are the segmentation's configuration's (config_id); a cell made under another is counted apart (other_config, in
/ entities), never mixed in, since its segments are another grouping.
/ @param name a registered segmentation
/ @param c the cells
/ @param limit how many venues and syms each breakdown lists
/ @return a dictionary: entities, trades, notional, other_config, models (model_id, entities), segments (segment, label, entities,
/ trades, notional, share of notional, entity_share, mean confidence and mean curve_end, curve_peak and curve_retain), by_venue and by_sym
/ (as breakdown returns)
/ @throws error when the segmentation is not registered, the limit is out of range, or the cells have no retain_entities column (written before it)
/ @eg (.qetl.segment.tools.summed[`public_trade_curve;([] model_id:`m`m; config_id:2#.qetl.segment.config_id `public_trade_curve; segment:0 1; label:`a`b; venue:`v`v; sym:`s`s; entities:2 1; trades:2 1; notional:1 3f; confidence:0.5 0.5; curve_end:1 1f; curve_peak:1 1f; curve_retain:1 1f; retain_entities:2 1);20])`entities  ->  3
.qetl.segment.tools.summed:{[name;c;limit]
    cid:.qetl.segment.config_id name;
    .qetl.segment.tools.require_limit limit;
    if[0<count c; if[not `retain_entities in cols c; '"segment: the cells have no retain_entities column - they were written before it, and curve_retain cannot be summed across them exactly; rebuild them with hdb_flow_segment_stats_backfill"]];
    other:sum exec entities from c where not config_id=cid;
    r:update notional:`float$notional from select from c where config_id=cid; / an int notional would wrap summed
    tot:sum r`notional;
    n:sum r`entities;
    / a cell's curve_retain is the mean over the trades that HAVE one (a flat curve retains nothing): weighted by all the cell's entities, a cell
    / of mostly flat curves would count for as many as one of all curves
    segs:0!select confidence:entities wavg confidence, curve_end:entities wavg curve_end, curve_peak:entities wavg curve_peak,
        curve_retain:retain_entities wavg curve_retain, trades:sum trades, notional:sum notional, entities:sum entities by segment, label from r;
    segs:`segment`label`entities`trades`notional`share`entity_share`confidence`curve_end`curve_peak`curve_retain#
        update share:notional%tot, entity_share:entities%n from segs;
    models:0!select entities:sum entities by model_id from r;
    `entities`trades`notional`other_config`models`segments`by_venue`by_sym!(
        n;sum r`trades;tot;other;models;segs;.qetl.segment.tools.breakdown[r;`venue;limit];.qetl.segment.tools.breakdown[r;`sym;limit])}

/ A segmentation's statistics over a window: flow_segment_stats's cells whose interval starts in it, across the tiers (cells), summed.
/ @param name a registered segmentation
/ @param range_from the start, inclusive
/ @param range_to the end, exclusive
/ @param limit how many venues and syms each breakdown lists
/ @param gw the stack's gateway, as cells takes it
/ @return the window (segmentation, config_id, table, range_from, range_to), tiers (the tiers read), reason (why one was not, or "") and
/ what summed returns
/ @throws error naming the segmentation, the window or the limit refused, or a window no tier holds the table for
/ @eg .qetl.segment.tools.stats[`public_trade_curve;2026.09.17D00:00:00;2026.10.30D00:00:00;20;"no stack"]  ->  throws
.qetl.segment.tools.stats:{[name;range_from;range_to;limit;gw]
    cid:.qetl.segment.config_id name;
    .qetl.segment.tools.require_window[range_from;range_to];
    .qetl.segment.tools.require_limit limit;
    got:.qetl.segment.tools.cells[gw;range_from;range_to];
    if[0=count got`tiers;
        '"segment: no tier holds a flow_segment_stats table - start flow_segment_stats1, or backfill it with hdb_flow_segment_stats_backfill",
            $[count got`reason; " (",got[`reason],")"; ""]];
    (`segmentation`config_id`table`range_from`range_to`tiers`reason!(name;cid;`flow_segment_stats;range_from;range_to;got`tiers;got`reason)),
        .qetl.segment.tools.summed[name;got`rows;limit]}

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
