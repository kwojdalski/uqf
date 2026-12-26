/ hdb_exec_benchmark_fit_backfill.q - the daily fit of the pre-trade cost model (.qpipe.job.hdb_exec_benchmark_fit_backfill, #3067).
/ .
/ pretrade_cost (.qf.exec.bench_pretrade_cost) is a model FITTED on our own fills, and refuses to run on defaults. This worker fits it: for each aligned DAY, on the
/ trailing history the hdb_exec_benchmark_history source reads (the day and the days before it, .qpipe.source.hdb_exec_benchmark_history.days in all), for each sym
/ with a declared sigma and volume (.qpipe.transform.exec_benchmark.sigmas and .volumes, which the source returns as its `declared` input) and enough fills with
/ a placement time, it calls the library's own fit -
/ .qf.exec.bench_pretrade_cost_fit, ordinary least squares - and stores the coefficients as a write-once snapshot of kind `exec_cost_model` (.qetl.snapshot, as the
/ volatility models and flow segmentation store theirs). One row per fit goes to `exec_benchmark_fit`: the sym, the span fitted on, how many fills it held, how
/ well it explains them, and the snapshot's id.
/ .
/ HOW THE FITS REACH THE JOBS. A judge of fills (the twin, and a live job once a feed of placements exists) reads the snapshot store, a file this worker writes, and
/ uses per fill the fit with the NEWEST fit_to at or before the fill's own time (.qpipe.transform.exec_benchmark.fit_for) - by the fit's own end, never by the order the
/ snapshots were stored in: a re-run of an older day, stored later, must not displace the newer fit. So a re-judged window picks the fit the live job would have had.
/ .
/ ON A FIT THAT CANNOT BE MADE. A sym with fewer fills carrying a placement time than the library's minimum, or whose features do not vary, is not fitted; the library
/ refuses those by name (refuses_history), the key is left without a fit for the day and the reason is logged; anything else - a param missing or not
/ finite - is a defect and stops the run. A key with no fit publishes no pretrade_cost - never a default standing in for one. A flow whose HDB holds no `fill_orders` has no placements and so no fit.
/ .
/ A SYM NOT DECLARED is not fitted, and a site need not declare every sym it trades, so a day is covered without it: the syms left out are
/ logged. The write is an `upsert by (sym; fit_to), so a run that does not fit a sym - fewer declarations loaded, a history too thin now - leaves
/ the fit an earlier run stored. To fill the days already covered after declaring a sym, run them under a new source version: every declared sym is
/ fitted again and the others' rows stay.
/ .
/ A WINDOW IS ONE ALIGNED DAY (align = width). `time` is the window's start; fit_to is its end, the instant the fit may first be used.

\d .

/ How long a window is: one aligned day.
.qpipe.job.hdb_exec_benchmark_fit_backfill.width:1D

/ The fits made in this process, by snapshot id, SERIALISED: a dictionary of dictionaries is not one q keeps. The content is the sym, the span, the count, the fit
/ and the sigma and volume it was fitted with (a snapshot stored before hunt 1220 has no sigma or volume: the judges run it with the declared ones).
.qpipe.job.hdb_exec_benchmark_fit_backfill.fitted:(`symbol$())!()

/ One model fitted on one sym's fills, or () when the library refuses by name.
/ @param t the sym's fills (the library's vocabulary, level fill, with a placement time)
/ @param m the market: book
/ @param p sigma and volume
/ @return the dictionary the library's fit returned, or () when it refused the history
/ @private
.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_one:{[t;m;p]
    r:@[{(1b;.qf.exec.bench_pretrade_cost_fit[x;y;z])}[t;m];p;{(0b;x)}];
    if[first r; :last r];
    / only the fit's refusals OF THE HISTORY leave a sym unfitted; a bad param is also named `bench_pretrade_cost_fit: ...` and is a defect (#3264)
    if[not .qpipe.job.hdb_exec_benchmark_fit_backfill.refuses_history last r; 'last r];
    .qetl.log.ch.warn[`transform;"the pre-trade cost model was not fitted";(enlist[`sym]!enlist first t`sym),enlist[`reason]!enlist last r];
    ()}

/ Is an error the fit's refusal of the history it was given - too few usable fills, or features that do not vary - rather than a defect
/ (a param missing or not finite), which must stop the run?
/ @param e the error, a string
/ @return a boolean
/ @eg .qpipe.job.hdb_exec_benchmark_fit_backfill.refuses_history "bench_pretrade_cost_fit: needs at least 20 usable fills (a placement time and a book at it), got 2"  ->  1b
/ @eg .qpipe.job.hdb_exec_benchmark_fit_backfill.refuses_history "bench_pretrade_cost_fit: param params must be finite numbers"  ->  0b
.qpipe.job.hdb_exec_benchmark_fit_backfill.refuses_history:{[e]
    if[not 10h=type e; :0b];
    / substrings by ss, not like: KDB-X refuses a like pattern with a prefix and a *middle* (nyi)
    (e like "bench_pretrade_cost_fit:*") and any 0<count each e ss/: (": needs at least ";": the features are collinear")}

/ The snapshot content of a fit, and the id it is stored under.
/ @param sym the sym
/ @param t the fills fitted on
/ @param fit_to the end of the day it was fitted at
/ @param params the library's fit
/ @param scaling the sigma and volume it was fitted with: the estimate must run with the same, whatever is declared later
/ @return the content dictionary
/ @private
.qpipe.job.hdb_exec_benchmark_fit_backfill.content:{[sym;t;fit_to;params;scaling]
    `sym`fit_from`fit_to`n_obs`params`sigma`volume!(sym;min t`time;fit_to;params`nobs;params;"f"$scaling`sigma;"f"$scaling`volume)}

/ The fits of every sym of a window.
/ @param executions the window's day
/ @param history_before the days before it
/ @param fill_orders the orders of all of those fills
/ @param market_data the books at their placements
/ @param declared the sigma and volume declared per sym: sym, sigma, volume
/ @return rows in exec_benchmark_fit's columns
.qpipe.job.hdb_exec_benchmark_fit_backfill.fits:{[executions;history_before;fill_orders;market_data;declared]
    if[0=count executions; :0#.qetl.plant.shape `exec_benchmark_fit];
    ws:.qpipe.job.hdb_exec_benchmark_fit_backfill.width xbar min executions`source_time;
    fit_to:`timestamp$ws+.qpipe.job.hdb_exec_benchmark_fit_backfill.width;
    rows:(select from history_before where source_time<`timestamp$ws),select from executions where source_time<fit_to;
    decl:(declared`sym)!flip `sigma`volume#flip declared;
    syms:distinct (rows`sym) where (rows`sym) in key decl;
    left_out:asc (distinct rows`sym) except syms;
    / with nothing declared at all the source's ready refuses the window by name
    if[(count left_out) and count decl;
        .qetl.log.ch.warn[`transform;"syms traded and not fitted: no sigma and volume declared (.qpipe.transform.exec_benchmark.sigmas, volumes) - declare them and run the day under a new source version to fit them";`day`syms!(`date$ws;left_out)]];
    m:enlist[`book]!enlist .qpipe.transform.exec_benchmark.book_of market_data;
    one:{[rows;fill_orders;m;fit_to;ws;decl;s]
        r:select from rows where sym=s;
        p:.qpipe.transform.exec_benchmark.fills_of[r;fill_orders;0#.qpipe.transform.exec_benchmark.parent_orders_in];
        pp:decl s;
        f:.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_one[p`t;m;pp];
        if[0=count f; :0#.qetl.plant.shape `exec_benchmark_fit];
        c:.qpipe.job.hdb_exec_benchmark_fit_backfill.content[s;p`t;fit_to;f;pp];
        id:.qetl.snapshot.id_of[.qpipe.transform.exec_benchmark.model_kind;c];
        `.qpipe.job.hdb_exec_benchmark_fit_backfill.fitted set (.qpipe.job.hdb_exec_benchmark_fit_backfill.fitted),(enlist id)!enlist -8!c;
        ([] time:enlist `timestamp$ws; sym:enlist s; fit_from:enlist c`fit_from; fit_to:enlist fit_to; n_obs:enlist `long$f`nobs; rmse:enlist f`rmse; r2:enlist f`r2; model_id:enlist id)}[rows;fill_orders;m;fit_to;ws;decl];
    out:one each syms;
    $[count out; raze out; 0#.qetl.plant.shape `exec_benchmark_fit]}

/ Record the fits of a batch durably before rows naming them become visible: a row naming a snapshot nobody persisted is refused.
/ @param batch the rows about to be published
/ @return an empty failure table, or the failure: check, status, detail
/ @eg count .qpipe.job.hdb_exec_benchmark_fit_backfill.check[0#.qetl.plant.shape `exec_benchmark_fit]  ->  0
.qpipe.job.hdb_exec_benchmark_fit_backfill.check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    / unprotected (#3152): a mode that cannot be read fails the check, never defaults to a write
    dry:.qetl.job.bounded.runtime.is_dry_run[];
    r:$[dry; (1b;::); @[{[b] .qpipe.job.hdb_exec_benchmark_fit_backfill.pin distinct b`model_id; .qetl.snapshot.require_pinned distinct b`model_id; (1b;::)};batch;{[e] (0b;e)}]];
    $[first r; .qetl.job.bounded.no_failures[]; ([] check:enlist `snapshot_unpinned; status:enlist `fail; detail:enlist last r)]}

/ Store the fits of these ids as write-once snapshots; refuse an id this process did not fit.
/ @param ids the snapshot ids
/ @return the ids
/ @throws error when an id was not fitted in this process
.qpipe.job.hdb_exec_benchmark_fit_backfill.pin:{[ids]
    {[id]
        if[id in .qetl.snapshot.verified; :(::)];
        if[not id in key .qpipe.job.hdb_exec_benchmark_fit_backfill.fitted; '"exec benchmark fit: model ",string[id]," was not fitted in this process, so it cannot be recorded"];
        .qetl.snapshot.record_as[id;.qpipe.transform.exec_benchmark.model_kind;-9!.qpipe.job.hdb_exec_benchmark_fit_backfill.fitted id;.z.u;"pre-trade cost model fit"]} each distinct ids;
    .qetl.snapshot.choose[.qpipe.transform.exec_benchmark.stored[];`sym`fit_to;ids]}

/ What a run records about its window.
/ @param batch the transformed rows
/ @return the fits made and the fills they held
/ @eg .qpipe.job.hdb_exec_benchmark_fit_backfill.facts[0#.qetl.plant.shape `exec_benchmark_fit]  ->  (enlist `span)!enlist "empty window"
.qpipe.job.hdb_exec_benchmark_fit_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `fits`syms`fills!(count batch;count distinct batch`sym;sum batch`n_obs)}

\d .

/ A day of the fixture's fills with NO declaration: the model's inputs are a declaration, and without one a day has no rows, which the example holds (with X
/ declared, as the source's fixture declares it, a fit's coefficients are digests in the snapshot and no literal of them belongs here:
/ tests/q/test_hdb_exec_benchmark_fit_backfill.q holds the fit to the library's, and to a snapshot round trip).
.qetl.transform.define[`hdb_exec_benchmark_fit;`inputs`output`fn`examples!(
    `executions`history_before`fill_orders`market_data`declared!(.qetl.plant.columns[`executions;.qpipe.source.hdb_exec_benchmark_history.columns];.qetl.plant.columns[`executions;.qpipe.source.hdb_exec_benchmark_history.columns];.qpipe.transform.exec_benchmark.fill_orders_in;.qpipe.transform.exec_benchmark.books_in;.qpipe.source.hdb_exec_benchmark_history.supporting`declared);
    .qetl.plant.shape `exec_benchmark_fit;
    {[executions;history_before;fill_orders;market_data;declared] .qpipe.job.hdb_exec_benchmark_fit_backfill.fits[executions;history_before;fill_orders;market_data;declared]};
    enlist `inputs`expected!(
        @[.qpipe.source.hdb_exec_benchmark_history.fixture[];`declared;0#];
        0#.qetl.plant.shape `exec_benchmark_fit))];

.qetl.job.bounded.define[`hdb_exec_benchmark_fit_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`align`on_conflict!
    (`hdb_exec_benchmark_history;enlist `exec_benchmark_fit;.qpipe.job.hdb_exec_benchmark_fit_backfill.width;`hdb_exec_benchmark_fit;
     .qpipe.job.hdb_exec_benchmark_fit_backfill.check;.qpipe.job.hdb_exec_benchmark_fit_backfill.facts;
     `hdb_exec_benchmark_fit_backfill1;
     "bounded: fits the pre-trade cost model once a day on the trailing history of the HDB's own fills and stores the coefficients as snapshots the benchmark jobs read";
     `sym`fit_to;`time;.qpipe.job.hdb_exec_benchmark_fit_backfill.width;`upsert)];
