/ hdb_vol_fit_backfill.q - the daily fit of the volatility models (.qpipe.job.hdb_vol_fit_backfill, #3064).
/ .
/ A fitted measure (garch, gjr, har, kalman, hawkes: the registry rows with a `fit`) runs only the cheap recursion on parameters that were
/ fitted before. This worker fits them: for each aligned DAY, on the trailing history the hdb_vol_history source reads (the day and the days
/ before it, .qpipe.source.hdb_vol_history.days in all), for each (sym; venue) with enough mid changes, it calls the registry's own
/ `fit` function - .qf.mkt.vol_<model>_fit[history;(::)], by BFGS where the likelihood needs it - and stores the fitted dictionary as a
/ write-once snapshot of kind `vol_model` (.qetl.snapshot, as flow segmentation stores its models). One row per fit goes to `vol_fit`:
/ the key, the span fitted on, how many mid changes it held, and the snapshot's id.
/ .
/ HOW THE FITS REACH THE LIVE JOB. The live jobs (vol_measure1) read the snapshot store, a file this worker writes, and use per key the fit with
/ the NEWEST fit_to at or before the instant a window ends (.qpipe.transform.vol_measure.fits_at) - by the fit's own end, never by the order
/ the snapshots were stored in: a re-run of an older day, stored later, must not displace the newer fit. So the twin, re-deriving a past
/ window, picks the fit the live job would have had at that instant. Nothing here reaches into a running process.
/ .
/ ON A FIT THAT CANNOT BE MADE. A key with fewer mid changes than .qpipe.job.hdb_vol_fit_backfill.min_changes is not fitted: a few hundred
/ points say nothing of a model's parameters. A fit that the library refuses for its history (a history that does not move, a likelihood that does
/ not converge: refuses_history) leaves that key without a fit for the day, and is logged with the reason; anything else - lib/ml absent, a param
/ out of range - is a defect and stops the run. A key with no fit publishes no model measure - never a default standing in for one.
/ .
/ lib/ml's optimiser is what a fit needs and a release carries it only when this worker is shipped (.qetl.load.add_vendored, as flow
/ segmentation registers its clustering files); the library loads it on first use and refuses by name when it is not there.
/ .
/ A WINDOW IS ONE ALIGNED DAY (align = width). `time` is the window's start; fit_to is its end, the instant the fit may first be used.

\d .

/ The optimiser's files, and the licence and notice Apache 2.0 asks to travel with them, in a release payload.
.qpipe.job.hdb_vol_fit_backfill.shipped:(.qf.mkt.vol_ml_root,"/"),/:("LICENSE-ml";"NOTICE.md"),.qf.mkt.vol_ml_files
.qetl.load.add_vendored .qpipe.job.hdb_vol_fit_backfill.shipped;

/ How long a window is: one aligned day.
.qpipe.job.hdb_vol_fit_backfill.width:1D

/ The step the series are fitted at, and so read at live: a model is fitted on the mid as-of a grid, and a measure refuses parameters fitted
/ at another step. Ten seconds - three days at one second is a quarter of a million returns for an optimiser to loop over, and the models'
/ persistence lives in minutes, not in the second. A measure with no step (hawkes reads event times) is fitted without one.
.qpipe.job.hdb_vol_fit_backfill.step:0D00:00:10

/ The fewest mid changes a (sym; venue) needs in its history to be fitted.
.qpipe.job.hdb_vol_fit_backfill.min_changes:200

/ The fits made in this process, by snapshot id, SERIALISED: a dictionary of dictionaries is not one q keeps. The content is the key, the span, the
/ count and the fitted dictionary.
.qpipe.job.hdb_vol_fit_backfill.fitted:(`symbol$())!()

/ The measures that are fitted: the registry's rows with a fit.
/ @return measure names
/ @eg .qpipe.job.hdb_vol_fit_backfill.measures[]  ->  `garch`gjr`har`kalman`hawkes
.qpipe.job.hdb_vol_fit_backfill.measures:{[]
    r:0!.qf.mkt.vol_measures;
    (r`name) where not null r`fit}

/ One model fitted on one history, or null when the library refuses by name.
/ @param name the measure
/ @param history a window with time and mid
/ @return the fitted dictionary, or () when the library refused the history
/ @private
.qpipe.job.hdb_vol_fit_backfill.fit_one:{[name;history]
    row:.qf.mkt.vol_measures name;
    p:$[`step in key row`defaults; enlist[`step]!enlist .qpipe.job.hdb_vol_fit_backfill.step; ::];
    r:@[{(1b;x[y;z])}[value row`fit;history];p;{(0b;x)}];
    if[first r; :last r];
    / only the library's refusals OF THE HISTORY leave a key unfitted; a missing lib/ml or a bad param also starts `vol_` and is a defect
    if[not .qpipe.job.hdb_vol_fit_backfill.refuses_history last r; 'last r];
    .qetl.log.ch.warn[`transform;"a volatility model was not fitted";(enlist[`measure]!enlist name),enlist[`reason]!enlist last r];
    ()}

/ Is an error a fit's refusal of the history it was given - too short, still, singular, or a likelihood that does not converge -
/ rather than a defect (lib/ml absent or failing to load, a param out of range), which must stop the run (#3264)?
/ @param e the error, a string
/ @return a boolean
/ @eg .qpipe.job.hdb_vol_fit_backfill.refuses_history "vol_garch_fit: the history does not move, there is nothing to fit"  ->  1b
/ @eg .qpipe.job.hdb_vol_fit_backfill.refuses_history "vol_garch_fit: the fit needs lib/ml, the vendored KX ML toolkit, and optimize.q is not there"  ->  0b
.qpipe.job.hdb_vol_fit_backfill.refuses_history:{[e]
    if[not 10h=type e; :0b];
    / substrings by ss, not like: KDB-X refuses a like pattern with a prefix and a *middle* (nyi)
    (e like "vol_*") and any 0<count each e ss/: .qpipe.job.hdb_vol_fit_backfill.history_refusals}

/ What the library says, after the fit's name, when it refuses a history (src/market_data/volatility_models.q, volatility_forecast.q).
.qpipe.job.hdb_vol_fit_backfill.history_refusals:(": the history ";": the regression is singular";": the optimiser did not reach a finite estimate";": the likelihood is not finite at the estimate")

/ The snapshot content of a fit, and the id it is stored under.
/ @param sym the sym
/ @param venue the source
/ @param name the measure
/ @param history the history fitted on
/ @param fit_to the end of the day it was fitted at
/ @param params the fitted dictionary
/ @return the content dictionary
/ @private
.qpipe.job.hdb_vol_fit_backfill.content:{[sym;venue;name;history;fit_to;params]
    `sym`venue`measure`fit_from`fit_to`n_obs`params!(sym;venue;name;first history`time;fit_to;count history;params)}

/ The fits of every (sym; venue) of a window.
/ @param market_data the window's day
/ @param history_before the days before it
/ @return rows in vol_fit's columns
.qpipe.job.hdb_vol_fit_backfill.fits:{[market_data;history_before]
    / an empty day has no window to fit to (min of nothing is 0Wp): no fits, as a quiet day has none
    if[0=count market_data; :0#.qetl.plant.shape `vol_fit];
    ws:.qpipe.job.hdb_vol_fit_backfill.width xbar min market_data`source_time;
    fit_to:`timestamp$ws+.qpipe.job.hdb_vol_fit_backfill.width;
    rows:`source_time xasc (select from history_before where source_time<`timestamp$ws),select from market_data where source_time<fit_to;
    / a one-sided book (a side priced 0) has no mid: its half-price would be fitted as the market
    rows:select from rows where (bid>0f) and ask>0f;
    ks:0!select n:count i by sym, venue from rows;
    ks:select from ks where n>=.qpipe.job.hdb_vol_fit_backfill.min_changes;
    one:{[rows;fit_to;k]
        r:select from rows where sym=k`sym, venue=k`venue;
        h:([] time:r`source_time; mid:0.5*((r`bid)+r`ask));
        names:.qpipe.job.hdb_vol_fit_backfill.measures[];
        ps:.qpipe.job.hdb_vol_fit_backfill.fit_one[;h] each names;
        ok:0<count each ps;
        cs:.qpipe.job.hdb_vol_fit_backfill.content[k`sym;k`venue;;h;fit_to;]'[names where ok;ps where ok];
        ids:.qetl.snapshot.id_of[.qpipe.transform.vol_measure.model_kind;] each cs;
        `.qpipe.job.hdb_vol_fit_backfill.fitted set (.qpipe.job.hdb_vol_fit_backfill.fitted),ids!-8!/:cs;
        ([] time:(count ids)#fit_to-.qpipe.job.hdb_vol_fit_backfill.width; sym:(count ids)#k`sym; venue:(count ids)#k`venue; measure:names where ok;
            fit_from:(count ids)#first h`time; fit_to:(count ids)#fit_to; n_obs:(count ids)#count h; model_id:ids)}[rows;fit_to];
    out:one each ks;
    $[count out; raze out; 0#.qetl.plant.shape `vol_fit]}

/ Record the fits of a batch durably before rows naming them become visible: a row naming a snapshot nobody persisted is refused.
/ @param batch the rows about to be published
/ @return an empty failure table, or the failure: check, status, detail
.qpipe.job.hdb_vol_fit_backfill.check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    / unprotected (#3152): a mode that cannot be read fails the check, never defaults to a write
    dry:.qetl.job.bounded.runtime.is_dry_run[];
    r:$[dry; (1b;::); @[{[b] .qpipe.job.hdb_vol_fit_backfill.pin distinct b`model_id; .qetl.snapshot.require_pinned distinct b`model_id; (1b;::)};batch;{[e] (0b;e)}]];
    $[first r; .qetl.job.bounded.no_failures[]; ([] check:enlist `snapshot_unpinned; status:enlist `fail; detail:enlist last r)]}

/ Store the fits of these ids as write-once snapshots; refuse an id this process did not fit.
/ @param ids the snapshot ids
/ @return the ids
/ @throws error when an id was not fitted in this process
.qpipe.job.hdb_vol_fit_backfill.pin:{[ids]
    {[id]
        if[id in .qetl.snapshot.verified; :(::)];
        if[not id in key .qpipe.job.hdb_vol_fit_backfill.fitted; '"vol fit: model ",string[id]," was not fitted in this process, so it cannot be recorded"];
        .qetl.snapshot.record_as[id;.qpipe.transform.vol_measure.model_kind;-9!.qpipe.job.hdb_vol_fit_backfill.fitted id;.z.u;"volatility model fit"]} each distinct ids;
    .qetl.snapshot.choose[.qpipe.transform.vol_measure.stored[];`sym`venue`measure`fit_to;ids]}

/ What a run records about its window.
/ @param batch the transformed rows
/ @return the fits made, (sym; venue) keys fitted and measures
.qpipe.job.hdb_vol_fit_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `fits`keys`measures!(count batch;count distinct `sym`venue#batch;count distinct batch`measure)}

\d .

.qetl.transform.define[`hdb_vol_fit;`inputs`output`fn`examples!(
    `market_data`history_before!(2#enlist .qetl.plant.columns[`market_data;.qpipe.source.hdb_vol_history.columns]);
    .qetl.plant.shape `vol_fit;
    {[market_data;history_before] .qpipe.job.hdb_vol_fit_backfill.fits[market_data;history_before]};
    / A day of 100 mid changes is below min_changes (200): nothing is fitted, and the day has no rows - the case a quiet day is. (The fits of a
    / fittable history are held to the library's own, and to a snapshot round trip, in tests/q/test_vol_fit.q: a fit's parameters are digests
    / in the snapshot and no literal of them belongs here.)
    enlist `inputs`expected!(
        `market_data`history_before!(100#.qpipe.source.hdb_vol_history.fixture[]`market_data;0#.qpipe.source.hdb_vol_history.fixture[]`history_before);
        0#.qetl.plant.shape `vol_fit))];

.qetl.job.bounded.define[`hdb_vol_fit_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`align`on_conflict!
    (`hdb_vol_history;enlist `vol_fit;.qpipe.job.hdb_vol_fit_backfill.width;`hdb_vol_fit;
     .qpipe.job.hdb_vol_fit_backfill.check;.qpipe.job.hdb_vol_fit_backfill.facts;
     `hdb_vol_fit_backfill1;
     "bounded: fits the volatility models once a day on the trailing history of the HDB's market_data and stores the parameters as snapshots vol_measure1 reads";
     `sym`venue`measure`fit_to;`time;.qpipe.job.hdb_vol_fit_backfill.width;`replace)];
