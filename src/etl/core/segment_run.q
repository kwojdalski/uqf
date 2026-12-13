/ segment_run.q - fit a segmentation on a past window, assign it forward (.qetl.segment, #3014).
/ .
/ THE INPUT is markouts in the LONG layout crypto_markout has (src/etl/plant_tables.q): a row per trade, horizon and kind, the
/ trade's move in price units, its price, size, side and source_time. Any table with those columns works - the first application is
/ markouts of public trades, the same layout - so nothing here names a venue or a table. The kind `total is the curve; a row with no
/ move is a horizon that could not be priced.
/ .
/ THE STEPS, each a function of the last:
/ .
/   trades    long markouts -> one row per trade: its curve in bps at EVERY horizon present. A trade missing any horizon is
/             left out, and counted: a curve with a hole is not comparable to one without.
/   prepare   trades -> one row per ENTITY: the window's weights, each feature (aggregated, shrunk toward the population and
/             weighted by notional where the entity is many trades), the entities too small to count set aside
/   fit       entities -> a MODEL: the standardisation, the weights, the model's own part (centroids), the labels, the sizes. The
/             model is a plain dictionary that renders to a digest, so it is content-addressed: model_id
/   assign    entities + model -> segment, label, distance, margin, confidence. The model is all it needs, so a live job holding
/             the stored model assigns the same way
/   run       the three above on two windows: fit on the PAST, assign the window, refuse a fit that looks ahead
/ .
/ NO LOOK-AHEAD, two ways. A fit row at or after the window it is applied to is refused. And a fit trade counts only when its WHOLE
/ curve was known strictly before the window's start - its time plus its furthest horizon is before it - because a trade just before the
/ boundary has markouts that read prices from inside the window, and the window's first instant is inside it.
/ .
/ A STORED MODEL is the fitted model's snapshot (config_snapshot.q, kind flow_model): write-once, digest-checked, read back with
/ load_model. That is the small versioned table of centroids and standardisation the live job assigns from (segment_live.q).

\d .

/ The columns the long markouts must carry.
.qetl.segment.trade_columns:`venue`fill_id`sym`source_time`side`size`price`horizon`kind`move

/ The trade table, empty and typed.
/ @return the empty trade table
/ @eg cols .qetl.segment.empty_trades[]
.qetl.segment.empty_trades:{[]
    ([] venue:`symbol$(); fill_id:(); sym:`symbol$(); source_time:`timestamp$(); side:`long$(); size:`float$(); price:`float$(); notional:`float$(); bps:())}

/ Long markouts to one row per trade, each with its curve at every horizon present.
/ .
/ The horizons are the distinct horizons of the `total rows that have a move; a trade is kept when it has a priced move at ALL of them,
/ and its bps is 10000 x move / price, in the order of the grid. A trade that is not kept is counted in `seen` and not in `kept`. A row
/ with no time, or a non-finite move, size or price, is no observation and is set aside before any of that; a horizon delivered twice for
/ one trade is one markout, the last given. A trade is (venue; sym; fill_id): a venue's trade id is not unique across its syms.
/ @param rows markouts: venue, fill_id, sym, source_time, side, size, price, horizon, kind, move
/ @return a dictionary: trades (venue, fill_id, sym, source_time, side, size, price, notional, bps), grid (the horizons, ascending), seen and kept (trade counts)
/ @throws error naming the columns rows lacks
/ @eg (.qetl.segment.trades[([] venue:2#`a; fill_id:2#enlist "f1"; sym:2#`X; source_time:2#2026.09.17D10:00:00; side:2#1; size:2#1f; price:2#100f; horizon:0D00:00:01 0D00:00:10; kind:2#`total; move:0.01 0.02)])`grid  ->  0D00:00:01 0D00:00:10
.qetl.segment.trades:{[rows] .qetl.segment.trades_on[rows;`timespan$()]}

/ trades, on a grid given: what a window assigned by a model is read against, so a trade the model's horizons are not all priced for is
/ counted as incomplete, as in a fit window, instead of shrinking the window's grid until the model refuses it.
/ .
/ Completeness is judged over the grid's horizons ONLY. With a grid given, a row at a horizon the grid does not have is not read (one stray row
/ must not make every trade incomplete), and a window with trades but no row at all at one of the grid's horizons is refused by name: its
/ markouts are not the model's curve, and an empty answer would let the window be published and its coverage claimed. With none given, the
/ grid is the horizon set most trades carry (the larger set on a tie), and a trade is complete when it has every one of them: a stray
/ horizon on a few trades is neither the grid nor a reason to leave the rest out.
/ @param rows markouts, as trades takes them
/ @param want the horizons the trades must be complete over, ascending; empty for those the rows have
/ @return the dictionary trades returns
/ @throws error naming the columns rows lacks, or the horizons of the grid the window has no markout at
/ @eg (.qetl.segment.trades_on[([] venue:enlist `a; fill_id:enlist "f1"; sym:enlist `X; source_time:enlist 2026.09.17D10:00:00; side:enlist 1; size:enlist 1f; price:enlist 100f; horizon:enlist 0D00:00:01; kind:enlist `total; move:enlist 0.01);enlist 0D00:00:01])`kept  ->  1
.qetl.segment.trades_on:{[rows;want]
    .qf.util.require_cols[`segment;`rows;rows;.qetl.segment.trade_columns];
    tot:select source_time, venue, fill_id, sym, side, size, price, horizon, move from rows where kind=`total, not null move, not null source_time, price>0f, size>0f, 0w>abs move, 0w>abs size, 0w>abs price;
    if[0=count tot; :`trades`grid`seen`kept!(.qetl.segment.empty_trades[];$[count want; want; `timespan$()];0;0)];
    if[count want;
        if[count lack:want except distinct tot`horizon; '"segment: the window has trades but no markout at horizon ",(" " sv string lack)," of the model's grid ",(" " sv string want)," - it is not the model's curve"];
        tot:select from tot where horizon in want];
    / a redelivered row is the same markout: one per (venue; sym; fill_id; horizon), the last
    tot:0!select source_time:last source_time, side:last side, size:last size, price:last price, move:last move by venue, sym, fill_id, horizon from tot;
    tot:`horizon xasc tot;
    t:0!select source_time:first source_time, side:first side, size:first size, price:first price, hz:horizon, bps:1e4*move%price by venue, sym, fill_id from tot;
    grid:$[count want; want; .qetl.segment.modal_grid t`hz];
    / a trade is complete when it has every horizon of the grid; a horizon of its own beyond the grid is not read
    full:{[g;h] g~h inter g}[grid] each t`hz;
    kept:select from t where full;
    kept:update bps:{[g;h;b] b where h in g}[grid]'[hz;bps] from kept;
    kept:update notional:size*price from kept;
    kept:`source_time`venue`sym`fill_id xasc kept;
    `trades`grid`seen`kept!(`venue`fill_id`sym`source_time`side`size`price`notional`bps#kept;grid;count t;count kept)}

/ The horizon set most trades carry: a fit window's grid when none is given.
/ @param hzs each trade's horizons, ascending
/ @return the most common set, the larger on a tie, the first met on a further tie
/ @eg .qetl.segment.modal_grid (0D00:00:01 0D00:00:10;0D00:00:01 0D00:00:10;0D00:00:01 0D00:00:45)  ->  0D00:00:01 0D00:00:10
.qetl.segment.modal_grid:{[hzs]
    u:distinct hzs;
    n:{[hzs;u] sum hzs~\:u}[hzs] each u;
    u first idesc (1000*n)+count each u}

/ One feature's columns added to those gathered so far: the feature is run over the trades, and a trade-level one is aggregated to an entity.
/ @param t the trade table
/ @param ctx the grid, each trade's entity, the entity count and the instant
/ @param w each trade's weight
/ @param idx the trades' indices by entity
/ @param n_in the effective number of each entity's trades inside the window
/ @param k the shrinkage prior's strength
/ @param acc the columns so far: cols, owner (the feature each belongs to) and role
/ @param f the feature's triple (name; revision; params)
/ @return acc with the feature's columns added
/ @throws error when a feature reads a column the trades lack, returns the wrong number of rows, or names a column another feature does
/ @eg (.qetl.segment.feature_columns[([] source_time:enlist 2026.09.17D00:00:00;notional:enlist 100f);`grid`grp`m`as_of!(enlist 0D00:00:01;enlist 0;1;2026.09.18D00:00:00);enlist 1f;enlist enlist 0;enlist 1j;0f;`cols`owner`role!(()!();()!();()!());(`size;1;()!())])`owner  ->  enlist[`size_log]!enlist `size
.qetl.segment.feature_columns:{[t;ctx;w;idx;n_in;k;acc;f]
    fd:.qetl.segment.part_def["feature";.qetl.segment.features;f 0];
    if[count miss:(fd`needs) except cols t; '"segment: feature ",string[f 0]," reads ",(", " sv string miss)," and the trades have no such column"];
    res:(fd`fn)[t;ctx;f 2];
    want:$[`trade=fd`level; count t; ctx`m];
    if[not (98h=type res) and want=count res; '"segment: feature ",string[f 0]," must return a table of ",string[want]," rows, one per ",$[`trade=fd`level;"trade";"entity"]];
    if[count dup:(cols res) inter key acc`cols; '"segment: feature ",string[f 0]," returns ",(", " sv string dup)," which another feature already does"];
    vals:$[`trade=fd`level; .qetl.segment.aggregate[res;w;idx;n_in;k]; res];
    names:cols vals;
    `cols`owner`role!(acc[`cols],flip vals;acc[`owner],names!(count names)#f 0;acc[`role],names!(count names)#fd`role)}

/ The feature columns of a registered segmentation's features, one entity per row.
/ .
/ The window gives each trade a weight by its age at as_of, and the notional weights it again when the segmentation says so. A trade-level
/ feature is the weighted mean over an entity's trades inside the window, shrunk toward the population's by the entity's trade count; an
/ entity-level feature (burstiness) is its own. An entity with fewer trades than min_sample inside the window, or a missing feature, is set
/ aside and counted.
/ @param name a registered segmentation
/ @param rows long markouts, as trades takes them
/ @param as_of the instant the window is read at: the end of the window being assigned, or of the one being fitted
/ @param known_by a trade whose curve is not complete by this instant is left out (0Wp for none): what keeps a fit from reading the future
/ @return a dictionary: entities (the key columns, n_trades, notional, source_time and every feature column), columns (the measured ones), owner (the feature each belongs to), describe, grid, seen, kept, insufficient, incomplete
/ @throws error when a feature returns the wrong number of rows or names a column another feature does
/ @eg (.qetl.segment.prepare[`public_trade_curve;.qf.demo.flow_markouts[40;1;2026.09.16D00:00:00];2026.09.17D00:00:00;0Wp])`kept  ->  120
.qetl.segment.prepare:{[name;rows;as_of;known_by]
    .qetl.segment.market.refuse_without_tape[name;`prepare];
    .qetl.segment.prepare_with[name;rows;as_of;known_by;.qetl.segment.market.empty_tape[]]}

/ prepare, with the books of the market a segmentation's features of its state read (segment_market.q).
/ .
/ The tape is the books of each trade's (instrument; venue) over the reach its features ask for, as .qetl.mapped.window_books returns them; it is
/ arranged here, once, and every trade's window is found in it. A segmentation that reads no market ignores it. A trade with no book in
/ force, or one older than its feature's max_age, has a null coordinate and is counted in `incomplete`, as a trade with a hole in its curve is.
/ @param name a registered segmentation
/ @param rows long markouts, as trades takes them
/ @param as_of the instant the window is read at
/ @param known_by a trade whose curve is not complete by this instant is left out (0Wp for none)
/ @param tape0 the market's books
/ @return the dictionary prepare returns
/ @throws error as prepare does
/ @eg (.qetl.segment.prepare_with[`public_trade_curve;.qf.demo.flow_markouts[40;1;2026.09.16D00:00:00];2026.09.17D00:00:00;0Wp;.qetl.segment.market.empty_tape[]])`kept  ->  120
.qetl.segment.prepare_with:{[name;rows;as_of;known_by;tape0]
    k:(name;rows;as_of;known_by;tape0;.qetl.segment.def name);
    if[(2=count .qetl.segment.prepared) and k~first .qetl.segment.prepared; :last .qetl.segment.prepared];
    r:.qetl.segment.prepare_opts[name;rows;as_of;known_by;tape0;.qetl.segment.no_opts];
    `.qetl.segment.prepared set (k;r);
    r}

/ The last prepare_with: its arguments and its result, so the same window prepared twice - once by a source's `ready` hook (fit_size_with) and
/ again by run_with, in one run - is prepared once (#3102). prepare is a function of its arguments and the segmentation's declaration, which the
/ key holds, so a hit is the answer a fresh call would give. One entry: the next window replaces it.
/ @private
.qetl.segment.prepared:()

/ What prepare_opts takes when it is given nothing: no stored volatility, the rows' own grid, every entity.
.qetl.segment.no_opts:`anchor`grid`since!(0n;`timespan$();0Np)

/ prepare_with, for a window a model assigns, which is read against the model.
/ .
/ `anchor` is the market volatility the model was fitted at: a window of few trades is divided by it, not by the spread of its few trades (a
/ trade's coordinates then do not depend on how many others share its window). `grid` is the model's horizons: a trade not priced at all of
/ them is counted incomplete instead of shrinking the window's grid. `since` keeps only the entities with a trade at or after it, so the window's
/ history can give an entity of many trades the span its window asks for without assigning entities that did not trade in the window.
/ @param name a registered segmentation
/ @param rows long markouts, as trades takes them
/ @param as_of the instant the window is read at
/ @param known_by a trade whose curve is not complete before this instant is left out (0Wp for none)
/ @param tape0 the market's books
/ @param opts a dictionary of anchor (float, null for the rows' own), grid (timespans, empty for the rows' own) and since (timestamp, null for all)
/ @return the dictionary prepare returns, and `anchor`: the market volatility of the trades read, null where the segmentation has no markout curve
/ @throws error as prepare does
/ @eg (.qetl.segment.prepare_opts[`public_trade_curve;.qf.demo.flow_markouts[40;1;2026.09.16D00:00:00];2026.09.17D00:00:00;0Wp;.qetl.segment.market.empty_tape[];.qetl.segment.no_opts])`kept  ->  120
.qetl.segment.prepare_opts:{[name;rows;as_of;known_by;tape0;opts]
    spec:(.qetl.segment.def name)`spec;
    ent:.qetl.segment.part_def["entity";.qetl.segment.entities;first spec`entity];
    win:.qetl.segment.part_def["window";.qetl.segment.windows;first spec`window];
    tr:.qetl.segment.trades_on[rows;opts`grid];
    grid:tr`grid;
    t:tr`trades;
    if[count grid; t:select from t where known_by>source_time+last grid];
    out:`entities`columns`owner`describe`grid`seen`kept`insufficient`incomplete`anchor!(
        0#([] n_trades:`long$(); notional:`float$(); source_time:`timestamp$());`symbol$();`symbol$();`symbol$();grid;tr`seen;count t;0;0;0n);
    if[0=count t; :out];
    n:count t;
    ek:(ent`keys)#t;
    u:distinct ek;
    grp:u?ek;
    m:count u;
    win_w:(win`fn)[as_of-t`source_time;(spec`window) 2];
    w:win_w*$[`notional~spec`weighting; t`notional; n#1f];
    idx:value group grp;
    inwin:win_w>0f;
    / how many trades an entity has in the window is its EFFECTIVE sample size, (sum w)^2 / sum w^2 over the window's own weights: a trade weighted
    / 1e-15 by a decay is not a trade (it is 1 for the 0/1 weights of a trailing window, and the count of them)
    n_in:{[wt;ix] v:wt ix; s:sum v; 0f^(s*s)%sum v*v}[win_w] each idx;
    k:spec`shrink;
    tape:$[.qetl.segment.market.needed name; .qetl.mapped.arrange[.qetl.segment.market.order[];tape0]; tape0];
    t:.qetl.segment.market.frame[name;t;tape];
    ctx:`grid`grp`m`as_of`tape`inwin`anchor!(grid;grp;m;as_of;tape;inwin;opts`anchor);
    step:.qetl.segment.feature_columns[t;ctx;w;idx;n_in;k];
    acc:step/[`cols`owner`role!(()!();()!();()!());spec`features];
    / a feature column the entity's key already holds (venue, for a trade) is the key's
    keep_cols:(key acc`cols) except ent`keys;
    cols_all:keep_cols#acc`cols;
    fcols:key cols_all;
    measured:fcols where (acc[`role] fcols)=`distance;
    described:fcols where (acc[`role] fcols)=`describe;
    nulls:$[count measured; sum null cols_all measured; n#0];
    last_trade:max each (t`source_time) idx;
    / an entity that did not trade in the window assigned is not assigned (its trades are only the history it is read over)
    present:$[null opts`since; m#1b; last_trade>=opts`since];
    keep:present and (n_in>=spec`min_sample) and 0=nulls;
    curve_t:$[`markout_curve in first each spec`features; first each t`bps; ()];
    ents:u,'([] n_trades:`long$n_in; notional:sum each (t[`notional]*win_w) idx; source_time:last_trade),'flip cols_all;
    `entities`columns`owner`describe`grid`seen`kept`insufficient`incomplete`anchor!(
        select from ents where keep;measured;(acc`owner) measured;described;grid;tr`seen;count t;`long$sum present and n_in<spec`min_sample;`long$sum present and (n_in>=spec`min_sample) and 0<nulls;$[count curve_t; .qetl.segment.market_volatility curve_t; 0n])}

/ A trade-level feature's columns aggregated to one value per entity: the weighted mean over the entity's trades, shrunk toward the
/ weighted mean over all of them by the entity's trade count; a text column is the value the entity's trades share, null when they differ.
/ @param res the feature's table, one row per trade
/ @param w each trade's weight
/ @param idx the trades' indices by entity
/ @param n_in the effective number of each entity's trades inside the window
/ @param k the prior's strength, in trades
/ @return a table, one row per entity
/ @eg .qetl.segment.aggregate[([] x:1 3 10f);1 1 1f;(0 1;enlist 2);2 1;0f]`x  ->  2 10f
.qetl.segment.aggregate:{[res;w;idx;n_in;k]
    one:{[w;idx;n_in;k;x]
        / a text column describes the entity when its trades agree, and is null when they do not
        if[not 9h=type x; :{$[1=count distinct x; first x; `]} each x idx];
        population:(sum w*x)%sum w;
        weighted:(sum each (w*x) idx)%sum each w idx;
        / an entity of one trade is that trade's value exactly, not its value through a weighted mean: a threshold on it is a threshold on the feature
        mean_:?[1=count each idx; x first each idx; weighted];
        $[0f=k; mean_; .qf.math.shrink[n_in;k;mean_;population]]}[w;idx;n_in;k];
    flip (cols res)!one each value flip res}

/ Deterministic, noise-free markouts in the three behaviours, for an example that can be worked by hand: `n` trades, a third of each, ten
/ minutes apart from t0, every curve exactly its behaviour's pattern at the invented-flow horizons in units of 2 bps. Sizes and sides cycle.
/ @param t0 the first trade's time
/ @param n the number of trades, a multiple of 3
/ @return the long markouts: a `total row per trade and horizon, with the fill_id's prefix naming the behaviour
/ @eg count .qetl.segment.eg_markouts[2026.09.17D00:00:00;6]  ->  24
.qetl.segment.eg_markouts:{[t0;n]
    amp:value .qf.demo.flow_patterns;
    leg:{[t0;amp;n;j]
        i:til n;
        which:i mod 3;
        price:n#60000f;
        bps:2f*(amp[;j]) which;
        pair:(i div 3) mod 2;
        ([] source_time:t0+(0D00:10*i); venue:n#`a; fill_id:(("ins_";"spk_";"noi_") which),'string i; sym:n#`$"BTC-USDT";
            side:1-(2*pair); size:0.5*(1+(i div 3) mod 4); price:price; horizon:n#.qf.demo.flow_horizons j; kind:n#`total; move:price*bps%10000f)}[t0;amp;n];
    raze leg each til count .qf.demo.flow_horizons}

/ How many entities a fit window would give a segmentation: what a source asks before it lets a window be assigned.
/ @param name a registered segmentation
/ @param fit_rows long markouts of the fit window
/ @param range_from the start of the window to be assigned: only trades whose curve was complete by then count
/ @return the number of entities the fit would learn from
/ @eg .qetl.segment.fit_size[`public_trade_curve;.qf.demo.flow_markouts[40;1;2026.09.16D00:00:00];2026.09.17D00:00:00]  ->  120
.qetl.segment.fit_size:{[name;fit_rows;range_from]
    .qetl.segment.market.refuse_without_tape[name;`fit_size];
    .qetl.segment.fit_size_with[name;fit_rows;range_from;.qetl.segment.market.empty_tape[]]}

/ fit_size, with the market's books (see prepare_with).
/ @param name a registered segmentation
/ @param fit_rows long markouts of the fit window
/ @param range_from the start of the window to be assigned
/ @param tape the market's books
/ @return the number of entities the fit would learn from
/ @eg .qetl.segment.fit_size_with[`public_trade_curve;.qf.demo.flow_markouts[40;1;2026.09.16D00:00:00];2026.09.17D00:00:00;.qetl.segment.market.empty_tape[]]  ->  120
.qetl.segment.fit_size_with:{[name;fit_rows;range_from;tape]
    count (.qetl.segment.prepare_with[name;fit_rows;range_from;range_from;tape])`entities}

/ An empty long-markout table, typed, for a window with nothing in it.
/ @return the empty table
/ @eg count .qetl.segment.empty_long[]  ->  0
.qetl.segment.empty_long:{[]
    ([] source_time:`timestamp$(); venue:`symbol$(); fill_id:(); sym:`symbol$(); side:`long$(); size:`float$(); price:`float$(); horizon:`timespan$(); kind:`symbol$(); move:`float$())}

/ The measured features of a prepared window as a matrix: a list of d float vectors, one per column.
/ @param prep a prepare result
/ @return the list of vectors
/ @eg count .qetl.segment.matrix `entities`columns!(([] a:1 2f;b:3 4f);`a`b)  ->  2
.qetl.segment.matrix:{[prep] {[t;c] t c}[prep`entities] each prep`columns}

/ The segment, label and confidence of each entity under a model, and nothing else: the table assignment returns.
/ @param model a fitted model
/ @param prep a prepared window, whose measured columns and horizons are the model's
/ @return a table of segment, label, distance, margin and confidence, one row per entity
/ @throws error naming what differs when the window's columns or horizons are not the ones the model was fitted on
/ @eg {count .qetl.segment.assign[x`model;x`prep]} .qetl.segment.demo[]  ->  180
.qetl.segment.assign:{[model;prep]
    if[not (model`grid)~prep`grid; '"segment: the model was fitted on horizons ",(" " sv string model`grid)," and the window has ",$[count prep`grid; " " sv string prep`grid; "none"]];
    if[not (model`columns)~prep`columns; '"segment: the model was fitted on columns ",(", " sv string model`columns)," and the window has ",", " sv string prep`columns];
    mdef:.qetl.segment.part_def["model";.qetl.segment.models;model`model_name];
    raw:.qetl.segment.matrix prep;
    x:(model`weights)*.qf.math.zscore_apply[`mean`scale!(model`mean;model`scale);raw];
    a:(mdef`assign)[model;`x`raw`columns!(x;raw;model`columns)];
    update label:(model`labels) segment from a}

/ A float vector at 12 significant digits: the last digits of a derived figure are the arithmetic's, not the data's, and differ between
/ interpreters (avg and var differ in the last place). It narrows that difference to the rare value that sits on a rounding boundary.
/ @param x a float vector
/ @return x rounded to 12 significant digits; zeros, nulls and infinities as they were
/ @eg .qetl.segment.round_sig 1.2345678901234 0.000123456789012345 0 0n  ->  1.23456789012 0.000123456789012 0 0n
/ @eg 0<.qetl.segment.round_sig enlist 1e-300  ->  enlist 1b
/ @eg .qetl.segment.round_sig enlist 123456789012.5  ->  enlist 123456789013f
.qetl.segment.round_sig:{[x]
    ok:(not null x) and (x<>0f) and 0w>abs x;
    e:floor 10 xlog abs ?[ok;x;1f];
    up:11-e;
    / below ~1e-297 the scale 10^up passes the largest float and the value rounded to 0 (#3197): there it is taken in two steps, 1e100 first
    big:up>300;
    scale:10f xexp abs up-(100*big);
    y:?[big;x*1e100;x];
    / rounded half away from zero by .qf.math.round_half_away, not `long$, which rounds a half to even on PeachQ (#3265)
    r:?[up>=0; (`float$.qf.math.round_half_away y*scale)%scale; (`float$.qf.math.round_half_away y%scale)*scale];
    ?[ok;?[big;r%1e100;r];x]}

/ The model's figures that are derived from data, not declared: the ones whose last digits are arithmetic.
.qetl.segment.derived_figures:`mean`scale`centroids`centroids_raw`silhouettes`silhouette`share`vol_anchor`fit_distance_p50`fit_distance_p90`fit_confidence

/ A value with every float in it at 12 significant digits (round_sig), whatever it is nested in.
/ @param x a value: a float, a float vector or a list or dictionary of them
/ @return x with its floats rounded
/ @eg .qetl.segment.round_nested (`a`b!(1.2345678901234;(1 2f;enlist 0.000123456789012345)))  ->  `a`b!(1.23456789012;(1 2f;enlist 0.000123456789012))
.qetl.segment.round_nested:{[x]
    t:type x;
    $[t=-9h; first .qetl.segment.round_sig enlist x;
      t=9h; .qetl.segment.round_sig x;
      t=0h; .qetl.segment.round_nested each x;
      t=99h; (key x)!.qetl.segment.round_nested each value x;
      x]}

/ A model in its canonical form: the figures derived from the data at 12 significant digits, so that a deterministic model is the same model
/ (and has the same model_id) under two interpreters. What was declared (edges, softness, weights) is exact.
/ @param model a fitted model
/ @return the model with its derived figures rounded
/ @eg (.qetl.segment.canonical `mean`edges!(1.2345678901234 2f;enlist 4.605170185988092))`edges  ->  enlist 4.605170185988092
.qetl.segment.canonical:{[model]
    ks:(key model) inter .qetl.segment.derived_figures;
    model,ks!.qetl.segment.round_nested each model ks}

/ The market volatility a model was fitted at, which a window it assigns is shrunk toward.
/ @param model a fitted model, or one stored before models carried it
/ @return the figure, null for a model with no markout curve or one stored before it was kept
/ @eg .qetl.segment.anchor_of enlist[`k]!enlist 3  ->  0n
.qetl.segment.anchor_of:{[model] $[`vol_anchor in key model; model`vol_anchor; 0n]}

/ Fit a segmentation's model on a prepared window.
/ @param name a registered segmentation
/ @param prep a prepare result: the window the model is learned from
/ @param fit_from the start of that window
/ @param fit_to the end of it, exclusive
/ @return a dictionary: model_id (the digest of the model) and model (a plain dictionary: the standardisation, weights, the model's own part, labels, sizes and the window it was fitted on)
/ @throws error when the window holds fewer entities than the segmentation's min_fit, or lib/ml is needed and absent, or the label names another number of segments than the model made
/ @eg ({.qetl.segment.fit[`public_trade_curve;x`fit_prep;2026.09.10D00:00:00;2026.09.17D00:00:00]} .qetl.segment.demo[])[`model_id] like "flow_model_*"  ->  1b
.qetl.segment.fit:{[name;prep;fit_from;fit_to]
    d:.qetl.segment.def name;
    spec:d`spec;
    ents:prep`entities;
    if[(count ents)<spec`min_fit; '"segment: ",string[name]," needs ",string[spec`min_fit]," entities to fit and the window ",string[fit_from]," to ",string[fit_to]," holds ",string count ents];
    mdl:spec`model;
    mdef:.qetl.segment.part_def["model";.qetl.segment.models;mdl 0];
    ldef:.qetl.segment.part_def["label";.qetl.segment.labels;first spec`label];
    cols_:prep`columns;
    raw:.qetl.segment.matrix prep;
    wvec:(spec`weights) prep`owner;
    zfit:.qf.math.zscore_fit[raw;prep`owner];
    x:wvec*.qf.math.zscore_apply[zfit;raw];
    mp:(mdef`fit)[`x`raw`columns!(x;raw;cols_);mdl 2];
    cent_raw:$[count mp`centroids; {[zfit;wvec;c] .qf.math.zscore_invert[zfit;c%wvec]}[zfit;wvec] each mp`centroids; ()];
    model:(`config_id`model_name`columns`owner`mean`scale`weights`grid`curve_idx!(d`config_id;mdl 0;cols_;prep`owner;zfit`mean;zfit`scale;wvec;prep`grid;where (prep`owner)=`markout_curve)),mp,enlist[`centroids_raw]!enlist cent_raw;
    / the market volatility the curves were divided by: a window assigned later is shrunk toward it, not toward the spread of its own few trades
    if[not null prep`anchor; model[`vol_anchor]:prep`anchor];
    a:(mdef`assign)[model;`x`raw`columns!(x;raw;cols_)];
    k:model`k;
    lab:(ldef`fn)[model;(spec`label) 2];
    if[not k=count lab; '"segment: label ",string[first spec`label]," names ",string[count lab]," segments, and model ",string[mdl 0]," made ",string k];
    model,:`labels`sizes`share`fit_from`fit_to`n_fit`code_revision!(lab;{[s;i] `long$sum s=i}[a`segment] each til k;{[s;nt;i] (sum nt where s=i)%sum nt}[a`segment;ents`notional] each til k;fit_from;fit_to;count ents;.qetl.segment.code_revision);
    / what the fit's own assignment looked like, for the drift of live assignment from it (segment_drift.q)
    model,:.qetl.segment.drift.fit_stats a;
    / the id digests the model, and the model is what the id names: both are the model at 9 significant digits, which two interpreters agree on
    model:.qetl.segment.canonical model;
    id:.qetl.snapshot.id_of[.qetl.segment.model_kind;model];
    .qetl.segment.fitted[id]:enlist model;
    `model_id`model!(id;model)}

/ The models fitted in this process, by id: what a publish check records before rows naming one are visible.
.qetl.segment.fitted:(`symbol$())!()

/ A model as a long table, one row per segment and column: the small versioned table a live assignment reads centroids from.
/ @param model a fitted model
/ @return table segment, label, size, share, column, feature, centroid (in the column's own units), mean, scale
/ @eg {count .qetl.segment.model_rows x`model} .qetl.segment.demo[]  ->  24
.qetl.segment.model_rows:{[model]
    k:model`k;
    if[0=count model`centroids_raw; :([] segment:`long$(); label:`symbol$(); size:`long$(); share:`float$(); column:`symbol$(); feature:`symbol$(); centroid:`float$(); mean:`float$(); scale:`float$())];
    d:count model`columns;
    ([] segment:raze (d#) each til k; label:raze (d#) each model`labels; size:raze (d#) each model`sizes; share:raze (d#) each model`share;
        column:(k*d)#model`columns; feature:(k*d)#model`owner; centroid:raze model`centroids_raw; mean:(k*d)#model`mean; scale:(k*d)#model`scale)}

/ Read a stored model back: the dictionary a fit returned, from its write-once snapshot.
/ @param model_id the id a fit returned and rows carry
/ @return the model
/ @throws error when no such model was recorded, or its digest fails
/ @eg .qetl.segment.load_model `flow_model_0000000000000000  ->  throws
.qetl.segment.load_model:{[model_id] .qetl.snapshot.content_of model_id}

/ Record the models of a batch durably, before rows naming them become visible; refuse a model this process did not fit.
/ @param ids the model ids to record
/ @return the ids
/ @throws error when an id names a model neither stored nor fitted here
/ @eg .qetl.segment.pin_models `symbol$()  ->  `symbol$()
.qetl.segment.pin_models:{[ids]
    {[id]
        if[id in .qetl.snapshot.verified; :(::)];
        if[not id in key .qetl.segment.fitted; '"segment: model ",string[id]," was not fitted in this process, so it cannot be recorded"];
        .qetl.snapshot.record_as[id;.qetl.segment.model_kind;first .qetl.segment.fitted id;.z.u;"flow segmentation model"]} each distinct ids;
    ids}

/ The publish guard, in the shape a job's `check` takes: no failures when the configuration and every model the rows name are durably
/ recorded, and no row is without a segment, label or confidence.
/ @param batch the rows about to be published
/ @return an empty failure table, or the failures: check, status, detail
/ @eg count .qetl.segment.check_rows[0#.qetl.plant.shape `flow_segment]  ->  0
.qetl.segment.check_rows:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    bad:`unlabelled`unconfident!(sum null batch`label;sum null batch`confidence);
    names:where 0<bad;
    / unprotected (#3152): a mode that cannot be read fails the check, never defaults to a write
    dry:.qetl.job.bounded.runtime.is_dry_run[];
    r:$[dry; (1b;::); @[{[b] .qetl.segment.pin_models distinct b`model_id; .qetl.snapshot.require_pinned (distinct b`config_id),distinct b`model_id; (1b;::)};batch;{[e] (0b;e)}]];
    pinned:$[first r; .qetl.job.bounded.no_failures[]; ([] check:enlist `snapshot_unpinned; status:enlist `fail; detail:enlist last r)];
    $[0=count names; pinned;
      pinned,([] check:names; status:(count names)#`fail; detail:{[n;c] string[c]," row(s) without a ",$[n=`unlabelled;"label";"confidence"]}'[names;bad names])]}

/ Fit on the past, assign the window: the whole of a segmentation's job in one call, with no look-ahead.
/ .
/ The fit rows are the markouts BEFORE the window; they are refused if any is at or after range_from, and only trades whose whole
/ curve was known before range_from count. The model is fitted on them, then the window's own entities are assigned.
/ @param name a registered segmentation
/ @param fit_rows long markouts of the fit window
/ @param apply_rows long markouts of the window to assign
/ @param range_from the start of the window assigned, inclusive
/ @param range_to the end of it, exclusive
/ @return a dictionary: model_id, model, rows (the flow_segment rows of the window), prep (the window's prepared entities) and fit_prep
/ @throws error when the window is empty or reversed, a fit row is not in the fit_span before it, the fit window is too small, or lib/ml is absent
/ @eg count (.qetl.segment.demo[])`rows  ->  180
.qetl.segment.run:{[name;fit_rows;apply_rows;range_from;range_to]
    .qetl.segment.market.refuse_without_tape[name;`run];
    .qetl.segment.run_with[name;fit_rows;apply_rows;range_from;range_to;.qetl.segment.market.empty_tape[]]}

/ run, with the market's books for both windows: the fit window's trades and the assigned window's (see prepare_with).
/ @param name a registered segmentation
/ @param fit_rows long markouts of the fit window
/ @param apply_rows long markouts of the window to assign
/ @param range_from the start of the window assigned, inclusive
/ @param range_to the end of it, exclusive
/ @param tape the books of every trade of both windows
/ @return as run
/ @throws error as run does
/ @eg count (.qetl.segment.run_with[`public_trade_curve;.qf.demo.flow_markouts[60;11;2026.09.16D00:00:00];.qf.demo.flow_markouts[60;12;2026.09.17D00:00:00];2026.09.17D00:00:00;2026.09.18D00:00:00;.qetl.segment.market.empty_tape[]])`rows  ->  180
.qetl.segment.run_with:{[name;fit_rows;apply_rows;range_from;range_to;tape]
    .qetl.coverage.require_interval[range_from;range_to];
    spec:(.qetl.segment.def name)`spec;
    .qf.util.require_cols[`segment;`fit_rows;fit_rows;.qetl.segment.trade_columns];
    .qf.util.require_cols[`segment;`apply_rows;apply_rows;.qetl.segment.trade_columns];
    late:$[count fit_rows; max fit_rows`source_time; 0Np];
    if[not null late; if[late>=range_from; '"segment: look-ahead - the fit window holds a trade at ",string[late]," and the window assigned starts at ",string range_from]];
    / and its other end: the model records the window [range_from - fit_span; range_from) it was fitted on, so a fit row before that window
    / would be a fit the model misreports (#3197) - the source reads exactly the fit_span before the window
    early:$[count fit_rows; min fit_rows`source_time; 0Np];
    if[not null early; if[early<range_from-spec`fit_span; '"segment: the fit window starts at ",string[range_from-spec`fit_span]," (",string[spec`fit_span]," before the window assigned) and holds a trade at ",string[early]," - fit rows are the fit_span before the window"]];
    / the other half of the same rule: a window is never assigned rows that are not its own - the fit's, or a later window's
    outside:sum not ((apply_rows`source_time)>=range_from) and (apply_rows`source_time)<range_to;
    if[outside; '"segment: ",string[outside]," of the rows to assign are not in the window [",string[range_from],"; ",string[range_to],") - a model is never applied to trades it was fitted on, or to another window's"];
    fp:.qetl.segment.prepare_with[name;fit_rows;range_from;range_from;tape];
    f:.qetl.segment.fit[name;fp;range_from-spec`fit_span;range_from];
    / an entity of many trades is read over the span its window asks for, as the fit's were: the past rows are its history, and an entity that
    / did not trade in the window is not assigned
    many:(.qetl.segment.part_def["entity";.qetl.segment.entities;first spec`entity])`many;
    history:$[many; .qetl.segment.trade_columns#fit_rows; 0#.qetl.segment.trade_columns#fit_rows];
    opts:`anchor`grid`since!(.qetl.segment.anchor_of f`model;(f`model)`grid;range_from);
    ap:.qetl.segment.prepare_opts[name;history,.qetl.segment.trade_columns#apply_rows;range_to;0Wp;tape;opts];
    / no trade of the window has a whole curve: there is nothing to assign, and that is not an error
    a:$[count ap`entities; .qetl.segment.assign[f`model;ap]; ([] segment:`long$(); label:`symbol$(); distance:`float$(); margin:`float$(); confidence:`float$())];
    `model_id`model`rows`prep`fit_prep!(f`model_id;f`model;.qetl.segment.rows[name;f;ap;a;range_from];ap;fp)}

/ The whole of a segmentation on synthetic flow: one fit window of invented trades (three behaviours: informed drift, spike and revert,
/ noise) and the day after it assigned. What the examples, the notebook and the tests run, so that they agree.
/ @return the run's result: model_id, model, rows, prep, fit_prep
/ @throws error when lib/ml is absent
/ The seeds are 1 and 2 because the silhouette picks three of the candidates for most draws of this flow, not all (a quarter of the seeds
/ 1 to 24 pick two on one q or another), and a q's generator gives a seed its own stream: seeds 11 and 12 recover the behaviours on KDB-X and
/ PeachQ v0.92 but not on PeachQ v0.94 (#3531). Seeds 1 and 2 recover them, to the letter of the tests, on all three.
/ @eg count (.qetl.segment.demo[])`rows  ->  180
.qetl.segment.demo:{[]
    .qetl.segment.run[`public_trade_curve;.qf.demo.flow_markouts[60;1;2026.09.16D00:00:00];.qf.demo.flow_markouts[60;2;2026.09.17D00:00:00];2026.09.17D00:00:00;2026.09.18D00:00:00]}

/ The flow_segment rows of an assignment.
/ @param name a registered segmentation
/ @param f a fit result: model_id and model
/ @param prep the prepared window that was assigned
/ @param a the assignment: segment, label, distance, margin, confidence
/ @param period the start of the window assigned
/ @return the rows, in the columns of the flow_segment plant table
/ @eg {count .qetl.segment.rows[`public_trade_curve;`model_id`model!(x`model_id;x`model);x`prep;.qetl.segment.assign[x`model;x`prep];2026.09.17D00:00:00]} .qetl.segment.demo[]  ->  180
.qetl.segment.rows:{[name;f;prep;a;period]
    d:.qetl.segment.def name;
    spec:d`spec;
    ents:prep`entities;
    n:count ents;
    if[0=n; :.qetl.plant.shape `flow_segment];
    model:f`model;
    grid:prep`grid;
    key_or_null:{[ents;n;c] $[c in cols ents; ents c; c=`fill_id; n#enlist ""; n#`]}[ents;n];
    optional:{[ents;n;c] $[c in cols ents; ents c; n#0n]}[ents;n];
    cm:$[all (.qetl.segment.curve_column each grid) in cols ents; flip ents .qetl.segment.curve_column each grid; ()];
    s:$[count cm; {[g;c] .qf.exec.curve_shape[g;c]}[grid] each cm; ()];
    peak:$[count cm; {x`peak} each s; n#0n];
    end:$[count cm; {x`end} each s; n#0n];
    retain:$[count cm; {x`retain} each s; n#0n];
    t:([] time:(ents`source_time)+last grid; source_time:ents`source_time; venue:key_or_null`venue; fill_id:key_or_null`fill_id; sym:key_or_null`sym;
        entity:n#first spec`entity; period:n#period; fit_to:n#model`fit_to; segment:a`segment; label:a`label; distance:a`distance; margin:a`margin;
        confidence:a`confidence; n_trades:ents`n_trades; notional:ents`notional; size_log:optional`size_log; aggressor:optional`aggressor;
        curve_end:end; curve_peak:peak; curve_retain:retain; model_id:n#f`model_id; config_id:n#d`config_id);
    (cols .qetl.plant.shape `flow_segment)#t}

\d .
