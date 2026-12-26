/ vol_measure.q - the one computation of the volatility measure series (.qpipe.transform.vol_measure, #3064).
/ .
/ The live jobs (src/etl/streaming/vol_measure.q and vol_measure_trades.q) and their bounded twins (src/etl/workers/) call the SAME two
/ functions, `book_stats` and `trade_stats`, so a window the stack published and the same window re-derived from the HDB are one set of
/ rows. This file does no volatility arithmetic: it cuts what the rolling kind hands it into the standard windows (.qf.mkt.vol_book for a
/ book, the trade columns renamed for a trade), picks the measures, and computes every value through .qf.mkt.vol_measure - the registry's
/ one dispatcher.
/ .
/ WHAT IS PUBLISHED. One row per (sym; venue; window; as_of; measure): `val` in the unit the registry declares for the measure
/ (.qf.mkt.vol_measures), never annualised. A measure that cannot be computed on a window - fewer rows than its declared minimum, a
/ window too short for a model's look-back - has NO row: a missing row is "no support", and nothing is published as a null.
/ .
/ THE MEASURE SET is declared, not discovered per run: every estimator and proxy of the registry (the models are the fitted ones, below),
/ less `skip`, split by what they read:
/   book feed   (input book, bars, cross)  from market_data. A `bars` measure reads the window's mids cut into bars of
/               .qpipe.transform.vol_measure.bar_width (per window length). A `cross` measure over venues (venue_dispersion,
/               venue_crossing) reads all venues of a sym and is published with venue `all`.
/   trade feed  (input trade)              from crypto_public_trades.
/ Three measures need a declaration to mean anything, and publish nothing until it is made: tick_move (the sym's tick size, `ticks`),
/ volume_rv (the sym's traded size per volume bucket, `buckets`) and beta_residual (the reference series' sym, `reference`). basket_vol is
/ published equal-weighted over the syms of the window, under sym and venue `all`. tick_levels takes the tick when there is one.
/ .
/ THE MODELS. A fitted measure (garch, gjr, har, kalman, hawkes) runs only when a fit exists for its (sym; venue; measure): the daily fit
/ job (hdb_vol_fit_backfill) stores the fitted parameters as a write-once snapshot of kind `vol_model` (.qetl.snapshot), and `fits_at`
/ picks, per key, the one with the NEWEST fit end at or before the instant the window ends - by the fit's own end, never by the order the
/ snapshots were stored in (a refit of an older period stored later must not win), and never one fitted on data after the window. The
/ row's `model_id` names the snapshot, so a value is tied to the parameters that made it; it is null for a measure with no fit.
/ .
/ Part of the volatility job family, and removed with it (tests/qrun/test_vol_measure_removal.py).

\d .

/ The window lengths published, the lateness a row may arrive with, and the grid a publication is cut on (every 30 seconds, so the
/ shortest window's publications tile).
.qpipe.transform.vol_measure.windows:0D00:00:30 0D00:05:00 0D01:00:00
.qpipe.transform.vol_measure.lateness:0D00:00:10
.qpipe.transform.vol_measure.period:0D00:00:30

/ The width of the bars a range measure reads, per window length: six bars of a window, or twelve.
.qpipe.transform.vol_measure.bar_width:(0D00:00:30;0D00:05:00;0D01:00:00)!(0D00:00:05;0D00:00:30;0D00:05:00)

/ What a row spanning several syms or venues is published under.
.qpipe.transform.vol_measure.all:`all

/ The declarations the measures that need one take: sym -> tick size; sym -> traded size per volume bucket; the sym of the reference
/ series; measures to leave out.
.qpipe.transform.vol_measure.ticks:(`symbol$())!`float$()
.qpipe.transform.vol_measure.buckets:(`symbol$())!`float$()
.qpipe.transform.vol_measure.reference:`
.qpipe.transform.vol_measure.skip:`symbol$()

/ The snapshot kind of a fitted volatility model, and how long a read of the snapshot store is trusted for.
.qpipe.transform.vol_measure.model_kind:`vol_model
.qpipe.transform.vol_measure.cache_for:0D00:05

/ What each feed reads: the registry inputs it computes.
.qpipe.transform.vol_measure.feed_inputs:`book`trade!(`book`bars`cross;enlist `trade)

/ One registry column for a list of measures, in the order asked: the registry is keyed, and a keyed table indexed by several names is a table.
/ @param col a registry column, e.g. `kind
/ @param names measure names
/ @return that column's value for each
/ @eg .qpipe.transform.vol_measure.field[`input;`rv`parkinson]  ->  `book`bars
/ @private
.qpipe.transform.vol_measure.field:{[col;names] r:0!.qf.mkt.vol_measures; (r col) (r`name)?names}

/ The measures declared for a feed: its inputs' measures that need no fit, then the fitted models, less `skip`. (EWMA is a model with
/ nothing to fit: its half-life is a parameter, so it is not among the fitted.)
/ @param feed `book or `trade
/ @return measure names, estimators and proxies first, the models after
/ @eg `rv in .qpipe.transform.vol_measure.measures `book  ->  1b
.qpipe.transform.vol_measure.measures:{[feed]
    r:0!.qf.mkt.vol_measures;
    r:select name, fit from r where input in .qpipe.transform.vol_measure.feed_inputs feed;
    keep:not (r`name) in .qpipe.transform.vol_measure.skip;
    n:(r`name) where keep and null r`fit;
    m:(r`name) where keep and not null r`fit;
    n,m}

/ The shape of a result: the published columns of vol_measure.
/ @return an empty table
/ @private
.qpipe.transform.vol_measure.empty:{[] 0#.qetl.plant.published `vol_measure}

/ The rows of one key's measures, made from parallel lists; a measure with no value has no row.
/ @param sym the key's sym
/ @param venue its venue
/ @param win the window length
/ @param as_of the instant the window ends at
/ @param feed `book or `trade
/ @param names the measures
/ @param vals their values
/ @param ids the snapshot each was computed under (null for none)
/ @return rows of vol_measure, less time
/ @private
.qpipe.transform.vol_measure.rows:{[sym;venue;win;as_of;feed;names;vals;ids]
    ok:not null vals;
    n:count where ok;
    ([] sym:n#sym; venue:n#venue; window:n#win; as_of:n#as_of; measure:names where ok; val:vals where ok; model_id:ids where ok; feed:n#feed)}

/ The twins' window: one aligned hour. The grid a window's rows are published on, and the hour the first of them falls in.
.qpipe.transform.vol_measure.width:0D01

/ The start of the aligned window the first of some stamps falls in.
/ @param stamps the window's event stamps
/ @return a timestamp
/ @eg .qpipe.transform.vol_measure.window_start[enlist 2026.09.17D10:20:00]  ->  2026.09.17D10:00:00.000000000
.qpipe.transform.vol_measure.window_start:{[stamps] `timestamp$.qpipe.transform.vol_measure.width xbar min stamps}

/ The grid points a window of the live jobs publishes at: every period from its start.
/ @param ws the window's start
/ @return timestamps
/ @eg count .qpipe.transform.vol_measure.grid[2026.09.17D10:00:00]  ->  120
.qpipe.transform.vol_measure.grid:{[ws] ws+(.qpipe.transform.vol_measure.period*til `long$.qpipe.transform.vol_measure.width%.qpipe.transform.vol_measure.period)}

/ ------------------------------------------------------------------ the fits

/ The fits last read from the snapshot store, and when. The store is a file other processes write to (the fit job), so it is read, not
/ remembered, but not on every publication.
.qpipe.transform.vol_measure.cache:()
.qpipe.transform.vol_measure.cached_at:0Np

/ Every fitted volatility model in the snapshot store, as a table: its key, the span it was fitted on and its id. The parameters stay
/ in the store (read by id), because a column of dictionaries is not one q keeps.
/ @return sym, venue, measure, fit_from, fit_to, model_id and recorded (when the snapshot was stored, or last chosen again); one row per snapshot of kind vol_model whose digest holds
/ @eg cols .qpipe.transform.vol_measure.stored[]  ->  `sym`venue`measure`fit_from`fit_to`model_id`recorded
.qpipe.transform.vol_measure.stored:{[]
    / a process with no status directory has no snapshot store, so no fits - the transform's examples run in one
    if[0=count @[.qetl.status.status_dir;::;{[e] ""}]; :([] sym:`symbol$(); venue:`symbol$(); measure:`symbol$(); fit_from:`timestamp$(); fit_to:`timestamp$(); model_id:`symbol$(); recorded:`timestamp$())];
    a:.qetl.snapshot.audit[];
    a:update created_at:.qetl.snapshot.chosen_at a from a;
    a:select snapshot_id, content, created_at from a where kind=.qpipe.transform.vol_measure.model_kind, digest_ok;
    c:.qetl.snapshot.decode each a`content;
    ([] sym:{x`sym} each c; venue:{x`venue} each c; measure:{x`measure} each c; fit_from:{x`fit_from} each c; fit_to:{x`fit_to} each c; model_id:a`snapshot_id; recorded:a`created_at)}

/ Read the snapshot store now, whatever the cache holds.
/ @return the number of fits stored
/ @eg .qpipe.transform.vol_measure.reload[]  ->  0
.qpipe.transform.vol_measure.reload:{[]
    `.qpipe.transform.vol_measure.cache set .qpipe.transform.vol_measure.stored[];
    `.qpipe.transform.vol_measure.cached_at set .z.p;
    count .qpipe.transform.vol_measure.cache}

/ The fits a window ending at as_of may use: per (sym; venue; measure), the one with the newest fit_to at or before as_of. A tie on
/ fit_to is a day fitted again (the books corrected): the one recorded last wins, as vol_fit's replace on (sym; venue; measure; fit_to)
/ keeps the last write (#3199) - never the larger md5 id, which picked the superseded fit half the time. Only a tie on both goes to
/ the larger id, so the choice never depends on the order of the store.
/ @param as_of the instant the window ends at
/ @return a table keyed by sym, venue, measure, holding fit_from, fit_to and model_id
/ @eg count .qpipe.transform.vol_measure.fits_at 2026.09.17D10:00:00  ->  0
.qpipe.transform.vol_measure.fits_at:{[as_of]
    stale:$[null .qpipe.transform.vol_measure.cached_at; 1b; (.z.p-.qpipe.transform.vol_measure.cached_at)>.qpipe.transform.vol_measure.cache_for];
    if[stale; .qpipe.transform.vol_measure.reload[]];
    t:.qpipe.transform.vol_measure.cache;
    t:select from t where fit_to<=as_of;
    t:`fit_to`recorded`model_id xasc t;
    select last fit_from, last fit_to, last model_id by sym, venue, measure from t}

/ The params a fitted measure is called with: what the fit returned, under `params`, and the sampling keys the measure shares with it
/ (step, and for HAR the bucket and look-backs), so the measure reads the series the parameters were fitted on.
/ @param name the measure
/ @param fit the fitted dictionary
/ @return the params dictionary
/ @eg .qpipe.transform.vol_measure.model_params[`garch;`step`omega!(0D00:00:01;1e-6)]  ->  `step`params!(0D00:00:01;`step`omega!(0D00:00:01;1e-6))
.qpipe.transform.vol_measure.model_params:{[name;fit]
    row:.qf.mkt.vol_measures name;
    / `params` is what this builds, never a sampling key it shares: a fit holding one was appended twice ('mismatch)
    shared:((key row`defaults) except `params) inter key fit;
    (shared#fit),enlist[`params]!enlist fit}

/ The fitted dictionary of a snapshot.
/ @param model_id a vol_model snapshot
/ @return the dictionary the measure's fit returned
/ @eg .qpipe.transform.vol_measure.fitted_of `vol_model_0000000000000000  ->  throws
.qpipe.transform.vol_measure.fitted_of:{[model_id]
    / a snapshot is write-once, so its fit is read from the store once per process, not once per value published
    if[model_id in key .qpipe.transform.vol_measure.fitted; :.qpipe.transform.vol_measure.fitted model_id];
    f:(.qetl.snapshot.content_of model_id)`params;
    .qpipe.transform.vol_measure.fitted[model_id]:f;
    f}

/ model_id -> its fitted dictionary, as fitted_of has read it.
/ @private
.qpipe.transform.vol_measure.fitted:(enlist `)!enlist (::)

/ ---------------------------------------------------------------- the measures

/ A measure over a window, or null when the measure needs a declaration this key has not got.
/ @param name the measure
/ @param w the window it reads
/ @param p its params
/ @return a float
/ @private
.qpipe.transform.vol_measure.call:{[name;w;p] .qf.mkt.vol_measure[name;w;p]}

/ The params of a measure that is not fitted, for a sym; null where it needs a declaration the sym lacks.
/ @param name the measure
/ @param sym the key's sym
/ @return `ok and the params, or (0b;::)
/ @private
.qpipe.transform.vol_measure.plain_params:{[name;sym]
    t:.qpipe.transform.vol_measure.ticks;
    $[name=`tick_move; $[sym in key t; (1b;enlist[`tick]!enlist t sym); (0b;::)];
      name=`tick_levels; $[sym in key t; (1b;enlist[`tick]!enlist t sym); (1b;::)];
      name=`beta_residual; (1b;`reference`target!(.qpipe.transform.vol_measure.reference;sym));
      name=`volume_rv; $[sym in key .qpipe.transform.vol_measure.buckets; (1b;enlist[`bucket]!enlist .qpipe.transform.vol_measure.buckets sym); (0b;::)];
      (1b;::)]}

/ The values of the measures one key's window supports, in the order the measures are given.
/ @param names the measures
/ @param w the key's window (book or trade columns)
/ @param bars the same window as bars (empty for a trade window)
/ @param sym the key's sym
/ @param venue the key's venue
/ @param fits the fits a window may use, keyed
/ @return a list of two lists: values (float, null for no value) and snapshot ids (null for none)
/ @private
.qpipe.transform.vol_measure.values:{[names;w;bars;sym;venue;fits]
    one:{[w;bars;sym;venue;fits;name]
        row:.qf.mkt.vol_measures name;
        if[not null row`fit;
            f:fits `sym`venue`measure!(sym;venue;name);
            if[null f`model_id; :(0n;`)];
            :(.qpipe.transform.vol_measure.call[name;w;.qpipe.transform.vol_measure.model_params[name;.qpipe.transform.vol_measure.fitted_of f`model_id]];f`model_id)];
        pp:.qpipe.transform.vol_measure.plain_params[name;sym];
        if[not first pp; :(0n;`)];
        (.qpipe.transform.vol_measure.call[name;$[`bars=row`input; bars; w];last pp];`)}[w;bars;sym;venue;fits];
    r:one each names;
    (`float$r@\:0;`symbol$r@\:1)}

/ ------------------------------------------------------------------ book feed

/ The window a key's rows make, in the standard vocabulary.
/ @param rows market_data rows: source_time and the four ladders
/ @return the book window, ordered by time
/ @private
.qpipe.transform.vol_measure.book_of:{[rows] .qf.mkt.vol_book[`source_time xasc rows;`source_time]}

/ The measures of one window length over the book feed: every (sym; venue) on its own, then a sym's venues together, then the syms
/ together.
/ @param rows the inside rows of this window length
/ @param win the window length
/ @param as_of the instant it ends at
/ @param fits the fits it may use
/ @return rows of vol_measure, less time
/ @private
.qpipe.transform.vol_measure.book_window:{[rows;win;as_of;fits]
    names:.qpipe.transform.vol_measure.measures `book;
    own:names where (.qpipe.transform.vol_measure.field[`input;names]) in `book`bars;
    own:own where null .qpipe.transform.vol_measure.field[`fit;own];
    fitted:names where not null .qpipe.transform.vol_measure.field[`fit;names];
    bw:.qpipe.transform.vol_measure.bar_width win;
    ks:0!select n:count i by sym, venue from rows;
    per_key:{[rows;win;as_of;fits;names;bw;k]
        r:select from rows where sym=k`sym, venue=k`venue;
        w:.qpipe.transform.vol_measure.book_of r;
        v:.qpipe.transform.vol_measure.values[names;w;.qf.mkt.vol_bars[w;bw];k`sym;k`venue;fits];
        .qpipe.transform.vol_measure.rows[k`sym;k`venue;win;as_of;`book;names;v 0;v 1]}[rows;win;as_of;fits;own,fitted;bw] each ks;
    own_rows:$[count per_key; raze per_key; .qpipe.transform.vol_measure.empty[]];
    own_rows,.qpipe.transform.vol_measure.cross_rows[rows;win;as_of;names]}

/ The measures that read several series, over one window, published under venue `all`: one function, so a series set and its label
/ are the only difference between a sym's venues, the window's syms and a sym against the reference.
/ @param sym the row's sym
/ @param win the window length
/ @param as_of the instant it ends at
/ @param names the measures to run on it
/ @param w the window, with a venue column naming each series
/ @return rows of vol_measure, less time
/ @private
.qpipe.transform.vol_measure.across:{[sym;win;as_of;names;w]
    all_:.qpipe.transform.vol_measure.all;
    v:.qpipe.transform.vol_measure.values[names;w;0#w;sym;all_;.qpipe.transform.vol_measure.fits_at as_of];
    .qpipe.transform.vol_measure.rows[sym;all_;win;as_of;`book;names;v 0;v 1]}

/ The measures that read several series of one window: over a sym's venues, and over the window's syms.
/ @param rows the inside rows of this window length
/ @param win the window length
/ @param as_of the instant it ends at
/ @param names the book feed's measures
/ @return rows of vol_measure, less time
/ @private
.qpipe.transform.vol_measure.cross_rows:{[rows;win;as_of;names]
    cross_names:names where `cross=(.qpipe.transform.vol_measure.field[`input;names]);
    if[0=count cross_names; :.qpipe.transform.vol_measure.empty[]];
    over_venues:cross_names where cross_names in `venue_dispersion`venue_crossing;
    venues:{[rows;win;as_of;names;s]
        r:`source_time xasc select from rows where sym=s;
        w:update venue:r`venue from .qpipe.transform.vol_measure.book_of r;
        .qpipe.transform.vol_measure.across[s;win;as_of;names;w]}[rows;win;as_of;over_venues] each distinct rows`sym;
    out:$[count venues; raze venues; .qpipe.transform.vol_measure.empty[]];
    out,.qpipe.transform.vol_measure.sym_rows[rows;win;as_of;cross_names]}

/ The measures over the window's syms: one series per sym - the venue with the most rows, the first by name on a tie - labelled by the
/ sym, in the one window the cross measures read.
/ @param rows the inside rows of this window length
/ @param win the window length
/ @param as_of the instant it ends at
/ @param cross_names the cross measures
/ @return rows of vol_measure, less time
/ @private
.qpipe.transform.vol_measure.sym_rows:{[rows;win;as_of;cross_names]
    all_:.qpipe.transform.vol_measure.all;
    ref:.qpipe.transform.vol_measure.reference;
    c:0!select n:count i by sym, venue from rows;
    c:0!select venue:first venue by sym from `sym xasc `n xdesc `venue xasc c;
    if[2>count c; :.qpipe.transform.vol_measure.empty[]];
    pick:(c`sym)!c`venue;
    keep:`source_time xasc rows where (rows`venue)=pick rows`sym;
    w:update venue:keep`sym from .qpipe.transform.vol_measure.book_of keep;
    out:.qpipe.transform.vol_measure.across[all_;win;as_of;cross_names where cross_names=`basket_vol;w];
    if[(null ref) or not `beta_residual in cross_names; :out];
    if[not ref in c`sym; :out];
    against:{[w;win;as_of;ref;sym]
        .qpipe.transform.vol_measure.across[sym;win;as_of;enlist `beta_residual;select from w where venue in (ref;sym)]}[w;win;as_of;ref] each (c`sym) except ref;
    out,raze against}

/ ------------------------------------------------------------------ trade feed

/ The window a key's trades make, in the standard vocabulary.
/ @param rows crypto_public_trades rows: source_time, price, size and side
/ @return the trade window, ordered by time
/ @private
.qpipe.transform.vol_measure.trade_of:{[rows]
    r:`source_time xasc rows;
    ([] time:r`source_time; price:r`price; size:r`size; side:r`side)}

/ The trade feed's measures of one window length, per (sym; venue). A print
/ repeating the (venue; sym; trade_id) of an earlier one in the window is the
/ same trade delivered again and counts once (#3199); another symbol's print
/ with the same id is not, as a venue numbers its trades per symbol (#3312). A
/ print with an empty trade_id, or rows without the column, have no identity
/ and are all kept.
/ @param rows the inside rows of this window length
/ @param win the window length
/ @param as_of the instant it ends at
/ @return rows of vol_measure, less time
/ @private
.qpipe.transform.vol_measure.trade_window:{[rows;win;as_of]
    names:.qpipe.transform.vol_measure.measures `trade;
    if[`trade_id in cols rows; rows:rows where not .qf.port.redelivered[rows;`venue`sym`trade_id]];
    ks:0!select n:count i by sym, venue from rows;
    per_key:{[rows;win;as_of;names;k]
        r:select from rows where sym=k`sym, venue=k`venue;
        w:.qpipe.transform.vol_measure.trade_of r;
        v:.qpipe.transform.vol_measure.values[names;w;0#w;k`sym;k`venue;()];
        .qpipe.transform.vol_measure.rows[k`sym;k`venue;win;as_of;`trade;names;v 0;v 1]}[rows;win;as_of;names] each ks;
    $[count per_key; raze per_key; .qpipe.transform.vol_measure.empty[]]}

/ ------------------------------------------------------------- the two statistics

/ The measures of the book feed, for every window length the rolling kind offers rows to, as of one instant.
/ @param rows market_data rows with window, as_of and inside (the rolling kind's transform input)
/ @return one row per (sym; venue; window; measure) that has a value: rows of vol_measure, less time
/ @eg count .qpipe.transform.vol_measure.book_stats 0#.qpipe.job.vol_measure.book_rows  ->  0
.qpipe.transform.vol_measure.book_stats:{[rows]
    if[0=count rows; :.qpipe.transform.vol_measure.empty[]];
    as_of:first rows`as_of;
    fits:.qpipe.transform.vol_measure.fits_at as_of;
    out:{[rows;as_of;fits;win]
        r:select from rows where window=win, inside;
        $[count r; .qpipe.transform.vol_measure.book_window[r;win;as_of;fits]; .qpipe.transform.vol_measure.empty[]]}[rows;as_of;fits] each distinct rows`window;
    raze out}

/ The measures of the trade feed, for every window length the rolling kind offers rows to, as of one instant.
/ @param rows crypto_public_trades rows with window, as_of and inside (the rolling kind's transform input)
/ @return one row per (sym; venue; window; measure) that has a value: rows of vol_measure, less time
/ @eg count .qpipe.transform.vol_measure.trade_stats 0#.qpipe.job.vol_measure_trades.trade_rows  ->  0
.qpipe.transform.vol_measure.trade_stats:{[rows]
    if[0=count rows; :.qpipe.transform.vol_measure.empty[]];
    as_of:first rows`as_of;
    out:{[rows;as_of;win]
        r:select from rows where window=win, inside;
        $[count r; .qpipe.transform.vol_measure.trade_window[r;win;as_of]; .qpipe.transform.vol_measure.empty[]]}[rows;as_of] each distinct rows`window;
    raze out}

\d .
