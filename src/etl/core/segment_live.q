/ segment_live.q - assign a stored model to trades whose markout curve is still arriving (.qetl.segment, #3045).
/ .
/ The batch job (segment_run.q) fits a model on the past and assigns a finished window: every trade in it has its whole curve. The live
/ job (src/etl/streaming/flow_segment_live.q) assigns a trade as its markouts arrive, with the model a fit has already stored, so what
/ it holds of a trade is a PREFIX of the curve - the horizons that have come in. This file is the part of that which is arithmetic and
/ has no state, so the same functions are what a test works by hand and what the job calls:
/ .
/   stored_models   the models recorded for a segmentation (config_snapshot.q, kind flow_model), oldest fit first
/   latest_model    the newest of them, which is the one a live job assigns by
/   live_check      refuses a segmentation a live job cannot assign (an entity of many trades, a model with no centroids)
/   live_trades     long markouts -> one row per trade, its horizons and bps so far
/   live_features   a segmentation's own feature functions over those trades, so a coordinate is computed by the code that computed it in the fit
/   nearest_available   nearest centroid over the coordinates a trade HAS, and how sure that is
/   live_assign     the whole of it: trades and a model -> flow_segment_live rows
/   live_features_with, live_assign_with   the same, with the market's books for a segmentation whose features of the market's state need them (#3051)
/ .
/ A COORDINATE THAT HAS NOT ARRIVED IS LEFT OUT, not guessed and not filled with the average: a trade's distance to a centroid is taken over
/ the coordinates it has, on the centroid's own coordinates. The model's size, aggressor and time of day are known when the trade is, and
/ its curve is known as far as the horizons that have come in. Distance is therefore a sum over fewer coordinates for a shorter prefix, so
/ it is not comparable across prefixes (confidence, a ratio of two such distances, nearly is). A trade with no priced horizon has no
/ curve coordinate and is not assigned at all: its size and side alone would be a guess about its behaviour, which is what a markout
/ segment is for. Once every horizon is in, the coordinates are exactly the batch job's, and so is the assignment.
/ .
/ A MARKET-STATE COORDINATE THAT IS NULL IS NOT LEFT OUT, and the trade is not assigned (#3051). The curve is a prefix that fills as horizons arrive; the
/ market at a trade is known when the trade is, from the books at or before it. A trade with no book in force, or a stale one, has no state - and the
/ batch sets such a trade aside as incomplete - so leaving the coordinate out of the distance would assign live what the batch never assigns. The job
/ assigns the trades .qetl.segment.market.known says have their whole state, and the rest wait for the books (or for expiry).
/ .
/ THE VOLATILITY the curve is divided by is the one thing a window gives the batch job that a live job does not have: it is estimated
/ from the first-horizon markouts of the window's trades. Here it is estimated from the first-horizon markouts of the trades handed to
/ live_features, so the caller chooses the sample: the live job hands it the trades it is assigning and a bounded memory of recent ones.
/ Given the same trades, live and batch divide by the same number.

\d .

/ The columns a live trade table has, besides its curve: what the features read.
.qetl.segment.live_columns:`id`venue`fill_id`sym`source_time`side`size`price`hz`bps

/ The live trade table, empty and typed.
/ @return the empty table
/ @eg cols .qetl.segment.empty_live[]
.qetl.segment.empty_live:{[]
    ([] id:`guid$(); venue:`symbol$(); fill_id:(); sym:`symbol$(); source_time:`timestamp$(); side:`long$(); size:`float$(); price:`float$(); hz:(); bps:())}

/ The models stored for a segmentation, the oldest fit first.
/ .
/ Ordered by the end of the window each was FITTED on (fit_to), the time the model describes, and only then by when it was stored (created_at) and by id: a
/ backfill of a past window stores a model while a live job runs, and that model is stored last and fitted first.
/ Reads the snapshot file, not memory, so a model another process stored is seen. A snapshot whose digest does not match its content is
/ left out here; load_model refuses it by name should it be asked for. Each model's configuration and fit_to are decoded once and kept by
/ digest (.qetl.segment.model_meta): a live job asks every minute, and decoding every model every time grew with the store (#3239 COREC-10).
/ @param name a registered segmentation
/ @return a table of snapshot_id, created_at and fit_to, one row per model fitted under the segmentation's configuration
/ @throws error when the snapshot file is not a snapshot table
/ @eg count .qetl.segment.stored_models `public_trade_curve
.qetl.segment.stored_models:{[name]
    cid:.qetl.segment.config_id name;
    k:.qetl.segment.model_kind;
    a:.qetl.snapshot.audit[];
    a:select snapshot_id, created_at, digest, content from a where kind=k, digest_ok;
    if[0=count a; :select snapshot_id, created_at, fit_to:`timestamp$() from a];
    new:a where not (a`digest) in exec digest from .qetl.segment.model_meta;
    dec:.qetl.snapshot.decode each new`content;
    `.qetl.segment.model_meta upsert ([] digest:new`digest; config_id:dec@\:`config_id; fit_to:`timestamp$dec@\:`fit_to);
    m:.qetl.segment.model_meta ([] digest:a`digest);
    a:update fit_to:m`fit_to from a;
    `fit_to`created_at`snapshot_id xasc select snapshot_id, created_at, fit_to from (a where cid~/:m`config_id)}

/ Private: the config_id and fit_to of every model stored_models has decoded, by digest. A digest names its content, so a row never goes stale.
/ @private
.qetl.segment.model_meta:([digest:`symbol$()] config_id:(); fit_to:`timestamp$())

/ The newest model for a segmentation, the one fitted on the latest window (ties: stored last): what a live job assigns by.
/ @param name a registered segmentation
/ @return a dictionary of model_id and model, or the empty list when no model has been stored for it
/ @throws error when the snapshot file is not a snapshot table, or the newest model fails its digest
/ @eg .qetl.segment.latest_model `public_trade_curve
.qetl.segment.latest_model:{[name]
    ids:.qetl.segment.stored_models name;
    if[0=count ids; :()];
    id:last ids`snapshot_id;
    `model_id`model!(id;.qetl.segment.load_model id)}

/ Refuse a segmentation a live job cannot assign.
/ .
/ A live assignment is one trade at a time against centroids. An entity of many trades (a venue, a sym) is a statistic over a window, and
/ has no prefix of a curve; a model with no centroids (the rule-based tiers) cuts one column at an edge, and a column that has not
/ arrived has no tier; a segmentation with no markout_curve feature has no curve whose horizons could all arrive, so its rows would be
/ complete:0b with horizons:0 for ever.
/ @param name a registered segmentation
/ @return the segmentation's name
/ @throws error naming the part that makes it unfit for live assignment
/ @eg .qetl.segment.live_check `public_trade_curve  ->  `public_trade_curve
.qetl.segment.live_check:{[name]
    spec:(.qetl.segment.def name)`spec;
    ent:.qetl.segment.part_def["entity";.qetl.segment.entities;first spec`entity];
    mdef:.qetl.segment.part_def["model";.qetl.segment.models;first spec`model];
    if[ent`many; '"segment: ",string[name]," segments a ",string[first spec`entity]," of many trades, and a live job assigns one trade at a time"];
    if[not mdef`centroids; '"segment: ",string[name],"'s model ",string[first spec`model]," has no centroids, and a live assignment is the nearest of them"];
    / a live trade is finished when every horizon of the curve has come in: with no curve there is nothing to wait for, and no row is ever complete
    if[not `markout_curve in first each spec`features; '"segment: ",string[name]," has no markout_curve feature, so a live trade has no curve to complete and none of its rows would ever be complete"];
    name}

/ The trade a markout row belongs to, as one fixed-width id: the md5 of the serialised (venue; sym; fill_id): a venue's trade id is not unique across its syms.
/ A symbol of it would be interned and never freed, so a live job would grow with every trade it ever saw.
/ @param t a table with venue, sym and fill_id
/ @return a guid per row
/ @eg count .qetl.segment.trade_ids ([] venue:enlist `a; sym:enlist `X; fill_id:enlist "t1")  ->  1
.qetl.segment.trade_ids:{[t] .qetl.job.stream.horizons.ids_of[enlist[`identity]!enlist `venue`sym`fill_id;t]}

/ Long markouts to one row per trade, with the horizons it has a priced total for and its markout in bps at each, in horizon order.
/ .
/ The rows kept are segment_run's, the same filters as `trades`: kind total, a move, a time, a positive and finite price and size. Unlike `trades` there is no grid to be complete over -
/ a trade is kept with however many horizons it has - and a horizon given twice is the last one given.
/ @param rows markouts: source_time, venue, fill_id, sym, side, size, price, horizon, kind, move
/ @return a table: id, venue, fill_id, sym, source_time, side, size, price, hz (the horizons) and bps (the markouts, in bps), one row per trade
/ @throws error naming the columns rows lacks
/ @eg count .qetl.segment.live_trades .qetl.segment.empty_long[]  ->  0
.qetl.segment.live_trades:{[rows]
    .qf.util.require_cols[`segment;`rows;rows;.qetl.segment.trade_columns];
    tot:select source_time, venue, fill_id, sym, side, size, price, horizon, move from rows where kind=`total, not null move, not null source_time, price>0f, size>0f, 0w>abs move, 0w>abs size, 0w>abs price;
    if[0=count tot; :.qetl.segment.empty_live[]];
    tot:update id:.qetl.segment.trade_ids tot, bps:1e4*move%price from tot;
    tot:`horizon xasc 0!select last source_time, last venue, last fill_id, last sym, last side, last size, last price, last bps by id, horizon from tot;
    0!select venue:first venue, fill_id:first fill_id, sym:first sym, source_time:first source_time, side:first side, size:first size, price:first price, hz:horizon, bps by id from tot}

/ The curve of a live trade table on the model's grid: a float vector per trade, a null at each horizon that has not come in.
/ @param grid the model's horizons
/ @param t a live trade table: hz and bps
/ @return a list of float vectors, as long as the grid, one per trade; horizons the grid does not have are dropped
/ @eg .qetl.segment.on_grid[0D00:00:01 0D00:00:05;([] hz:enlist enlist 0D00:00:05; bps:enlist enlist 3f)]  ->  enlist 0n 3f
.qetl.segment.on_grid:{[grid;t]
    place:{[g;hz;b] v:(count g)#0n; i:g?hz; ok:i<count g; v[i where ok]:b where ok; v}[grid];
    place'[t`hz;t`bps]}

/ Live trades as the features read them: the model's grid for the curve, and the notional.
/ @param grid the model's horizons
/ @param tr live trades, as live_trades returns them
/ @return a table: venue, fill_id, sym, source_time, side, size, price, notional and bps (a float vector on the grid, null where a horizon has not come in)
/ @eg count .qetl.segment.live_frame[enlist 0D00:00:01;.qetl.segment.empty_live[]]  ->  0
.qetl.segment.live_frame:{[grid;tr]
    t:select venue, fill_id, sym, source_time, side, size, price, notional:size*price from tr;
    b:.qetl.segment.on_grid[grid;tr];
    update bps:b from t}

/ The coordinates of live trades: each of the segmentation's features, computed by the function the fit used.
/ .
/ `t` carries the trades to assign FIRST and may carry more after them; every row's curve is divided by the volatility estimated over all of
/ them, and the rows returned are the model's columns, in its order, for all of them. The caller keeps the first n.
/ .
/ For a segmentation whose features read the market's books (segment_market.q), `t` carries the market's columns already
/ (.qetl.segment.market.frame, run by the caller over the tape, with .qetl.segment.market.blank for rows that stand in for no trade), and `tape`
/ is the same books: the window features read it through the rows' tape_lo and tape_hi. Otherwise pass .qetl.segment.market.empty_tape[].
/ @param name a registered segmentation
/ @param model a fitted model: its grid and the columns it reads
/ @param t trades as live_frame returns them, with the market attached when the segmentation reads it
/ @param tape the books the market columns were attached from, arranged
/ @return a list of float vectors, one per model column, one entry per row of t
/ @throws error when a feature reads a column t lacks, or the model reads a column the segmentation does not make
/ @eg count .qetl.segment.live_features_with[`public_trade_curve;(.qetl.segment.demo[])`model;0#.qetl.segment.empty_live[];.qetl.segment.market.empty_tape[]]
.qetl.segment.live_features_with:{[name;model;t;tape]
    spec:(.qetl.segment.def name)`spec;
    n:count t;
    / no trades: one empty float vector per model column - a batch with nothing to assign is not an error
    if[0=n; :(count model`columns)#enlist `float$()];
    / the model's fitted market volatility, as the batch's run_with passes it (#3063 CORE-3)
    ctx:`grid`grp`m`as_of`tape`anchor!(model`grid;til n;n;0Wp;tape;.qetl.segment.anchor_of model);
    w:$[`notional~spec`weighting; t`notional; n#1f];
    step:.qetl.segment.feature_columns[t;ctx;w;enlist each til n;n#1j;spec`shrink];
    acc:step/[`cols`owner`role!(()!();()!();()!());spec`features];
    if[count miss:(model`columns) except key acc`cols;
        '"segment: the model reads ",(", " sv string miss)," and segmentation ",string[name]," makes no such column"];
    (acc`cols) model`columns}

/ Each point's nearest centroid, over the coordinates the point has.
/ .
/ A null coordinate is one that has not arrived, and is left out of the distance: the points are grouped by which coordinates they have,
/ and each group is assigned by .qf.math.nearest on those coordinates of the points and of the centroids. Where every point has every
/ coordinate it is that function, unchanged. (q's `sum` of a matrix does not skip a null: it makes the whole distance null, which is why the
/ coordinates are removed and not summed over.)
/ @param centroids k centroids, each a d-vector
/ @param z the points: a list of d float vectors, each n long, null where a coordinate is not known
/ @return a table of segment, distance, margin and confidence, one row per point, as .qf.math.nearest returns
/ @throws error when a point has no coordinate at all, or the centroids' width is not the points'
/ @eg .qetl.segment.nearest_available[(0 0f;3 3f);(1 0n;1 5f)]`segment  ->  0 1
.qetl.segment.nearest_available:{[centroids;z]
    n:count first z;
    if[0=n; :([] segment:`long$(); distance:`float$(); margin:`float$(); confidence:`float$())];
    have:flip not null z;
    if[any 0=sum each have; '"nearest_available: a point has no coordinate at all"];
    pattern:distinct have;
    group_of:{[p;h] p?h}[pattern] each have;
    solve:{[centroids;z;group_of;p;i]
        keep:where p;
        at:where group_of=i;
        .qf.math.nearest[{[keep;c] c keep}[keep] each centroids;(z keep) @\: at]}[centroids;z;group_of];
    solved:solve'[pattern;til count pattern];
    order:raze {[group_of;i] where group_of=i}[group_of] each til count pattern;
    (raze solved) iasc order}

/ How a stored model assigns trades that may hold only part of their curve: the segment, label, distance, margin and confidence of each.
/ @param model a fitted model with centroids
/ @param raw the model's columns for each trade, as live_features returns them, null where a coordinate has not come in
/ @return a table of segment, distance, margin, confidence and label, one row per trade
/ @throws error when the model has no centroids, or a trade has no coordinate at all
/ @eg {count .qetl.segment.assign_partial[x`model;flip (x`model)`centroids_raw]} .qetl.segment.demo[]  ->  3
.qetl.segment.assign_partial:{[model;raw]
    if[0=count model`centroids; '"segment: a live assignment needs a model with centroids"];
    x:(model`weights)*.qf.math.zscore_apply[`mean`scale!(model`mean;model`scale);raw];
    a:.qetl.segment.nearest_available[model`centroids;x];
    update label:(model`labels) segment from a}

/ The flow_segment_live rows of trades assigned by a stored model, `time` left to the plant.
/ .
/ The first n rows of t are the trades assigned; any after them only widen the sample the volatility is estimated from (see live_features).
/ Each row is flow_segment's for the trade - the same columns, the same meaning - with the number of horizons the assignment used and whether that
/ is all of them. The curve's end, peak and retained share are those of the horizons that have come in.
/ @param name a registered segmentation
/ @param f a stored model: model_id and model
/ @param t trades as live_frame returns them, with the ones to assign first
/ @param n how many of t's first rows to assign
/ @return the rows, in the columns of the flow_segment_live plant table without `time`
/ @throws error as live_features and assign_partial do, or when a trade among the first n has no horizon on the model's grid
/ @eg count .qetl.segment.live_assign[`public_trade_curve;`model_id`model!(`m;(.qetl.segment.demo[])`model);0#.qetl.segment.empty_live[];0]  ->  0
.qetl.segment.live_assign:{[name;f;t;n]
    .qetl.segment.market.refuse_without_tape[name;`live_assign];
    .qetl.segment.live_assign_with[name;f;t;n;.qetl.segment.market.empty_tape[]]}

/ live_assign, with the market's books (see live_features_with): the first n rows of t are assigned, and their market columns are attached.
/ @param name a registered segmentation
/ @param f a stored model: model_id and model
/ @param t trades as live_frame returns them, with the market attached when the segmentation reads it, the ones to assign first
/ @param n how many of t's first rows to assign
/ @param tape the books the market columns were attached from
/ @return the rows, in the columns of the flow_segment_live plant table without `time`
/ @throws error as live_assign does
/ @eg count .qetl.segment.live_assign_with[`public_trade_curve;`model_id`model!(`m;(.qetl.segment.demo[])`model);0#.qetl.segment.empty_live[];0;.qetl.segment.market.empty_tape[]]  ->  0
.qetl.segment.live_assign_with:{[name;f;t;n;tape]
    d:.qetl.segment.def name;
    spec:d`spec;
    model:f`model;
    grid:model`grid;
    out:cols .qetl.plant.published `flow_segment_live;
    if[0=n; :out#.qetl.plant.shape `flow_segment_live];
    cm:(model`columns)!n#/:.qetl.segment.live_features_with[name;model;t;tape];
    a:.qetl.segment.assign_partial[model;value cm];
    opt:{[cm;n;c] $[c in key cm; cm c; n#0n]}[cm;n];
    curve_cols:.qetl.segment.curve_column each grid;
    has_curve:all curve_cols in key cm;
    curves:$[has_curve; flip cm curve_cols; n#enlist (count grid)#0n];
    got:`long$sum each not null curves;
    if[has_curve and any 0=got; '"segment: a trade with no priced horizon on the model's grid is not assigned - its size and side alone say nothing of how it behaves"];
    shape:{[g;v] k:where not null v; $[count k; .qf.exec.curve_shape[g k;v k]; `end`peak`retain!3#0n]}[grid];
    shapes:shape each curves;
    head:n#t;
    src:head`source_time;
    r:([] source_time:src; venue:head`venue; fill_id:head`fill_id; sym:head`sym; entity:n#first spec`entity; bar_start:`timestamp$`date$src;
        fit_to:n#model`fit_to; segment:a`segment; label:a`label; distance:a`distance; margin:a`margin; confidence:a`confidence;
        n_trades:n#1j; notional:head`notional; size_log:opt`size_log; aggressor:opt`aggressor;
        curve_end:shapes@\:`end; curve_peak:shapes@\:`peak; curve_retain:shapes@\:`retain; horizons:got; complete:got=count grid;
        model_id:n#f`model_id; config_id:n#d`config_id);
    out#r}

\d .
