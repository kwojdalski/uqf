/ test_lob_measure.q - the lob bundle: the transform, the live job and its HDB twin (.qt.qpipe.job.lob_measure, #3125).
/ .
/ The transform is held to values worked by hand on a few books, to the library called directly on each window's own cut (the transform's examples),
/ and to the live job: the live job tick by tick through its own kind and the worker over an aligned hour must publish the same rows, row for row.
/ A time budget holds one publication over a realistic hour of books to a stated limit.

.qt.qpipe.job.lob_measure.t0:2026.09.17D10:00:00
.qt.qpipe.job.lob_measure.clock:.qt.qpipe.job.lob_measure.t0
.qt.qpipe.job.lob_measure.sent:()
.qt.qpipe.job.lob_measure.saved:()
.qt.qpipe.job.lob_measure.scn:()
.qt.qpipe.job.lob_measure.orig:()
.qt.qpipe.job.lob_measure.dir:"build/test-status-lob-twin"

.qt.qpipe.job.lob_measure.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

/ ------------------------------------------------------------------------------------------------------------------------- the specs

.qt.qpipe.job.lob_measure.test_the_specs_are_a_default_set_of_forty_five_triples_covering_every_feature:{[t]
    sp:.qpipe.transform.lob_measure.specs;
    .qunit.assertEquals[count sp;45;"about 45 triples"];
    .qunit.assertEquals[count distinct flip sp`measure`variant`agg;45;"a triple is declared once"];
    .qunit.assertEquals[asc distinct sp`measure;asc (key .qf.mkt.lob_measures)`name;"every one of the registry's features is published at least once"];
    .qunit.assertEquals[count .qf.mkt.lob_measures;30;"thirty features"]};

.qt.qpipe.job.lob_measure.test_a_variant_is_null_exactly_when_its_params_are_the_defaults:{[t]
    sp:.qpipe.transform.lob_measure.specs;
    .qunit.assertEquals[null sp`variant;0=count each sp`params;"a label for every non-default param set, none for the defaults"];
    pairs:distinct flip sp`measure`variant;
    .qunit.assertTrue[all 1={[sp;p] count distinct (sp`params) where ((sp`measure)=p 0) and (sp`variant)=p 1}[sp] each pairs;"one params dictionary per (measure; variant)"]};

.qt.qpipe.job.lob_measure.test_a_state_feature_is_reduced_by_an_agg_it_allows_and_any_other_has_none:{[t]
    sp:.qpipe.transform.lob_measure.specs;
    r:0!.qf.mkt.lob_measures;
    i:(r`name)?sp`measure;
    kind:(r`kind) i;
    aggs:(r`aggs) i;
    ok:{[k;a;ag] $[k=`state; a in ag; a=`none]}'[kind;sp`agg;aggs];
    .qunit.assertTrue[all ok;"the agg is one of the feature's aggs, or none"]};

.qt.qpipe.job.lob_measure.test_the_hour_is_due_only_every_five_minutes:{[t]
    w:.qpipe.transform.lob_measure.windows;
    .qunit.assertEquals[.qpipe.transform.lob_measure.due[2026.09.17D10:05:00;w];w;"all three on a five minute point"];
    .qunit.assertEquals[.qpipe.transform.lob_measure.due[2026.09.17D10:05:30;w];2#w;"the hour waits for the next five minute point"];
    .qunit.assertEquals[.qpipe.transform.lob_measure.due[2026.09.17D10:00:30;w];2#w;"and at the half minute after the hour too"];
    .qunit.assertEquals[.qpipe.transform.lob_measure.due[2026.09.17D11:00:00;w];w;"the hour's own point"]};

/ ------------------------------------------------------------------------------------------------------------------ the transform

/ Seven one-level books of X on UQFDEPTH, 5 seconds apart from 09:59:58, 1m a side: the spread alternates 2 and 4 basis points around a mid of 100.
.qt.qpipe.job.lob_measure.hand_books:{[]
    t:2026.09.17D09:59:58+(0D00:00:05*til 7);
    odd:(til 7) mod 2;
    h:0.01f*(1+odd);
    ([] source_time:t; sym:7#`X; venue:7#`UQFDEPTH; market:7#`fx;
        bid_prices:enlist each 100f-h; bid_sizes:7#enlist enlist 1e6; ask_prices:enlist each 100f+h; ask_sizes:7#enlist enlist 1e6)}

.qt.qpipe.job.lob_measure.hand:{[]
    .qpipe.transform.lob_measure.book_stats .qpipe.transform.lob_measure.offered[.qt.qpipe.job.lob_measure.hand_books[];2026.09.17D10:00:30]}

.qt.qpipe.job.lob_measure.pick:{[r;win;m;v;a] first exec val from r where window=win, measure=m, variant=v, agg=a}

/ The books: A 09:59:58 (spread 2bp, in force 3s from the window's start, then max_age ends it), B 10:00:03, C 10:00:08, D 10:00:13, E 10:00:18, F 10:00:23
/ and G 10:00:28 (spread 2, 4, 2, 4, 2, 4, 2): in force 3, 5, 5, 5, 5, 5 and 2 seconds of the 30. Spread twa = (3*2+5*4+5*2+5*4+5*2+5*4+2*2)/30 = 90/30 = 3.
.qt.qpipe.job.lob_measure.test_the_thirty_second_window_has_the_time_weighted_values_worked_by_hand:{[t]
    r:.qt.qpipe.job.lob_measure.hand[];
    w:0D00:00:30;
    p:.qt.qpipe.job.lob_measure.pick[r;w];
    .qt.support.assertApprox[p[`spread_bps;`;`twa];3f;1e-9;"time-weighted spread: 90 bp-seconds over 30 seconds"];
    .qt.support.assertApprox[p[`spread_bps;`;`last];2f;1e-9;"the last book's spread"];
    .qt.support.assertApprox[p[`spread_bps;`;`p95];4f;1e-9;"nearest rank 7 of 2 2 2 2 4 4 4"];
    .qt.support.assertApprox[p[`depth_size;`;`twa];2e6;1e-6;"1m a side, one level"];
    .qt.support.assertApprox[p[`mid_last;`;`last];100f;1e-9;"the mid is 100"];
    .qt.support.assertApprox[p[`top_change_rate;`;`none];0.2;1e-12;"six changes of the touch in 30 seconds"];
    .qt.support.assertApprox[p[`two_sided_coverage;`;`none];1f;1e-12;"two-sided throughout"];
    .qunit.assertEquals[exec first cover from r where window=w;1f;"every second of the window had a fresh book"];
    .qunit.assertEquals[exec first n_books from r where window=w;7;"the opening book and six more"]};

.qt.qpipe.job.lob_measure.test_the_five_minute_window_is_thin_so_a_state_feature_has_no_row_but_the_quality_ones_do:{[t]
    r:.qt.qpipe.job.lob_measure.hand[];
    w:0D00:05;
    .qunit.assertEquals[count select from r where window=w, measure=`spread_bps;0;"30 seconds of books in 5 minutes: below the feature's cover, so no row"];
    .qt.support.assertApprox[.qt.qpipe.job.lob_measure.pick[r;w;`two_sided_coverage;`;`none];32%300;1e-12;"32 seconds of a fresh book (the first 5 of A, the rest to the window's end) in 300"];
    .qunit.assertEquals[distinct exec window from r;0D00:00:30 0D00:05:00;"the hour is not due at 10:00:30"];
    .qunit.assertFalse[any null r`val;"a value with no support has no row, never a null"]};

.qt.qpipe.job.lob_measure.test_an_undeclared_source_loses_its_own_books_only_and_is_said_once:{[t]
    `.qpipe.transform.lob_measure.undeclared set `symbol$();
    good:.qt.qpipe.job.lob_measure.hand_books[];
    f:{[b] .qpipe.transform.lob_measure.book_stats .qpipe.transform.lob_measure.offered[b;2026.09.17D10:00:30]};
    both:good,update venue:`LP_NOBODY_DECLARED from good;
    said:.qt.support.captured_log[0b] {[f;b;u] `.qt.qpipe.job.lob_measure.sent set f each (b;b)}[f;both];
    .qunit.assertEquals[.qt.qpipe.job.lob_measure.sent;2#enlist f good;"the declared source of the same sym is published as if the other were not there"];
    .qunit.assertEquals[count where {((x 0)=`WARNING) and (x 2) like "book dropped*"} each said;1;"two publications, one line"];
    .qunit.assertEquals[.qpipe.transform.lob_measure.undeclared;enlist `LP_NOBODY_DECLARED;"naming the undeclared source"];
    .qunit.assertEquals[count f update venue:`LP_NOBODY_DECLARED from good;0;"alone it publishes nothing, never taken for an additive ladder"]};

/ A row's own max_age against the job's 5 seconds: books 5 seconds apart, so at 1 second each is in force 1 second in 5 (one 2 seconds before the start not at all).
.qt.qpipe.job.lob_measure.test_a_specs_own_max_age_wins_over_the_jobs:{[t]
    saved:.qpipe.transform.lob_measure.specs;
    a:enlist[`max_age]!enlist 0D00:00:01;
    `.qpipe.transform.lob_measure.specs set saved,([] measure:`two_sided_coverage`depth_size; variant:`age1`age1; params:(a;a); agg:`none`last);
    r:@[.qt.qpipe.job.lob_measure.hand;::;{x}];
    `.qpipe.transform.lob_measure.specs set saved;
    w:0D00:00:30;
    p:.qt.qpipe.job.lob_measure.pick[r;w];
    .qt.support.assertApprox[p[`two_sided_coverage;`age1;`none];0.2;1e-12;"six books of a second each in thirty"];
    .qt.support.assertApprox[p[`two_sided_coverage;`;`none];1f;1e-12;"and the row at the job's max_age is what it was"];
    .qunit.assertEquals[count select from r where window=w, measure=`depth_size, variant=`age1;0;"a state feature too: a fifth of cover is below its support, and the last book is 2 seconds old"];
    .qt.support.assertApprox[first exec cover from r where window=w, measure=`two_sided_coverage, variant=`age1;0.2;1e-12;"the cover beside it is at its own max_age"];
    long_:update params:(2#enlist enlist[`max_age]!enlist 0D00:01) from 2#saved;
    .qunit.assertThrows[.qpipe.transform.lob_measure.require_max_age;long_;"lob_measure: the max_age of spread_bps is longer than the job's own*";"a longer one is refused: the books before a window are not kept that far"]};

.qt.qpipe.job.lob_measure.test_a_full_amount_source_is_priced_by_its_own_rule:{[t]
    saved:.qetl.venue.ladder_sources;
    `.qetl.venue.ladder_sources set saved,enlist[`LP_FULL]!enlist `full_amount;
    b:update venue:`LP_FULL from .qt.qpipe.job.lob_measure.hand_books[];
    a:.qpipe.transform.lob_measure.book_stats .qpipe.transform.lob_measure.offered[b;2026.09.17D10:00:30];
    c:.qpipe.transform.lob_measure.book_stats .qpipe.transform.lob_measure.offered[.qt.qpipe.job.lob_measure.hand_books[];2026.09.17D10:00:30];
    `.qetl.venue.ladder_sources set saved;
    .qunit.assertTrue[0<count a;"a declared full-amount source is accepted"];
    .qunit.assertEquals[exec val from a where measure=`spread_bps;exec val from c where measure=`spread_bps;"one level a side: the same spread either way"]};

.qt.qpipe.job.lob_measure.test_the_examples_of_the_transforms_hold:{[t]
    v:.qetl.transform.verify `lob_measure;
    .qunit.assertTrue[all v`passed;"each window cut on its own and every spec called through the library gives the transform's rows"];
    w:.qetl.transform.verify `hdb_lob_measure;
    .qunit.assertTrue[all w`passed;"the twin's series is the live statistic"]};

/ ------------------------------------------------------------------------------------------------------------------ the declarations

.qt.qpipe.job.lob_measure.test_the_live_job_is_rolling_on_market_data_with_a_lookback_and_on_demand:{[t]
    d:.qetl.job.stream.rolling.def `lob_measure;
    .qunit.assertEquals[(d`events;d`event_time;d`windows;d`lateness;d`period);(`market_data;`source_time;0D00:00:30 0D00:05:00 0D01:00:00;0D00:00:10;0D00:00:30);"the books on the venue's stamp"];
    .qunit.assertEquals[d`lookback;.qf.mkt.reference_max_age;"the opening book of a window is the one still in force"];
    .qunit.assertEquals[.qetl.job.stream.rolling.history_span `lob_measure;0D01:00:05;"the twin reads this far back"];
    j:.qetl.job.stream.def `lob_measure;
    .qunit.assertEquals[j`procname;`lob_measure1;"its process"]};

.qt.qpipe.job.hdb_lob_measure_backfill.test_the_twin_is_declared_as_the_live_jobs_table_on_an_aligned_hour:{[t]
    d:.qetl.job.bounded.def `hdb_lob_measure_backfill;
    .qunit.assertEquals[(d`dataset;d`width;d`align;d`window_column);(`lob_measure;0D01;0D01;`as_of);"the live table, one aligned hour, cleared on as_of"];
    .qunit.assertEquals[d`target_key;`sym`venue`window`as_of`measure`variant`agg;"the live key"];
    .qunit.assertEquals[d`twin_of;`lob_measure;"the live job it repairs"];
    .qunit.assertEquals[.qpipe.source.hdb_lob_book.reach[];.qetl.job.stream.rolling.history_span `lob_measure;"the source reads the live job's history"]};

.qt.qpipe.job.hdb_lob_measure_backfill.test_the_quality_check_refuses_rows_a_book_twin_cannot_have_made:{[t]
    ok:([] sym:enlist `X; venue:enlist `UQFDEPTH; window:enlist 0D00:05; as_of:enlist 2026.09.17D10:00:30; measure:enlist `spread_bps; variant:enlist `; agg:enlist `twa; val:enlist 1f; cover:enlist 0.9; n_books:enlist 5);
    f:{[ok] first (.qpipe.job.hdb_lob_measure_backfill.quality_check ok)`check};
    .qunit.assertEquals[count .qpipe.job.hdb_lob_measure_backfill.quality_check ok;0;"a supported row is fine"];
    .qunit.assertEquals[f update val:0n from ok;`consistent_rows;"a null value is not"];
    .qunit.assertEquals[f update cover:1.5 from ok;`consistent_rows;"nor a cover above one"];
    .qunit.assertEquals[f update n_books:0 from ok;`consistent_rows;"nor no book"]};

.qt.qpipe.job.hdb_lob_measure_backfill.test_the_facts_count_the_grid_points_syms_and_measures:{[t]
    f:.qpipe.job.hdb_lob_measure_backfill.facts ([] as_of:2#2026.09.17D10:00:30; sym:`X`Y; measure:`a`a);
    .qunit.assertEquals[f;`as_ofs`syms`measures!1 2 1j;"counted as longs"]};

/ The source against the HDB's market_data, held in memory with its `date` (a handle that evaluates locally).
.qt.qpipe.job.hdb_lob_measure_backfill.test_the_source_reads_the_window_and_the_history_before_it_from_the_hdb:{[t]
    f:.qpipe.source.hdb_lob_book.fixture[];
    b:(f`books_before),f`market_data;
    later:update source_time:source_time+0D02 from -1#b;
    `market_data set update date:`date$source_time from b,later;
    lo:2026.09.17D10:00:00;
    hi:2026.09.17D10:00:50;
    q:.qpipe.source.hdb_lob_book.query[{value x};lo;hi];
    .qunit.assertEquals[key q;`market_data`books_before;"the window and the history before it"];
    .qunit.assertEquals[cols q`market_data;.qpipe.source.hdb_lob_book.columns;"the declared columns, without the partition's date"];
    .qunit.assertEquals[q`market_data;select from f`market_data where source_time<hi;"the window's books, half-open"];
    .qunit.assertEquals[q`books_before;f`books_before;"the book before the window"];
    delete market_data from `.;
    .qunit.assertEquals[.qpipe.source.hdb_lob_book.complete_through[{2026.09.17D10:00:25}];2026.09.17D10:00:25;"the newest book the HDB holds"]};

.qt.qpipe.job.hdb_lob_measure_backfill.test_a_window_with_no_books_is_offered_the_book_in_force:{[t]
    lo:2026.09.17D12:00:00;
    / the fixture's prior book is at 09:59:58: move it to 2s before lo, and then to 10 minutes before it
    f:.qpipe.source.hdb_lob_book.fixture[];
    near:update source_time:lo-0D00:00:02, time:lo-0D00:00:02 from f`books_before;
    old:update source_time:lo-0D00:10, time:lo-0D00:10 from f`books_before;
    q:{[b;lo] `market_data set update date:`date$source_time from b; r:.qpipe.source.hdb_lob_book.query[{value x};lo;lo+0D01]; delete market_data from `.; r};
    r:q[near;lo];
    .qunit.assertEquals[r`market_data;near;"the book 2s before the start is the window's primary input, with its own source_time (#3543)"];
    .qunit.assertEquals[r`books_before;near;"and still the history"];
    .qunit.assertEquals[count (q[old;lo])`market_data;0;"a book older than max_age is stale and not carried"];
    .qunit.assertEquals[count (q[0#near;lo])`market_data;0;"the first hour, with no prior book, has nothing"];
    .qunit.assertEquals[(q[near,f`market_data;2026.09.17D10:00:00])`market_data;select from f`market_data;"a window with books of its own is unchanged"]};

.qt.qpipe.job.hdb_lob_measure_backfill.test_a_carried_book_gives_the_hour_start_rows_in_its_hours_window:{[t]
    f:.qpipe.source.hdb_lob_book.fixture[];
    ser:.qpipe.job.hdb_lob_measure_backfill.series;
    out:ser[f`books_before;f`books_before];
    .qunit.assertTrue[0<count out;"a carried book yields rows"];
    .qunit.assertEquals[min out`as_of;2026.09.17D10:00:00;"from the hour start, the first grid point (#3543)"];
    .qunit.assertEquals[count ser[0#f`books_before;f`books_before];0;"no book and nothing before it: nothing"]};

/ ------------------------------------------------------------------------------------------------------------- live and twin, row for row

/ n one-level-to-three-level books of one sym on one source, `step` apart from `from_ts`, with the mid on the library tests' walk shifted by `lag`.
.qt.qpipe.job.lob_measure.books:{[sym;venue;mkt;from_ts;step;n;lag]
    mid:100f+(0.25f*(lag rotate 0 1 2 1 0 -1 0 1 3 2 4 3 3 2 0 -2) (til n) mod 16);
    k:til n;
    ([] source_time:from_ts+(step*k); sym:n#sym; venue:n#venue; market:n#mkt;
        bid_prices:{[m;i] m-(0.05 0.1 0.2+(0.01*i mod 3))}'[mid;k]; bid_sizes:{[i] 1e6*(1 2 3f+i mod 4)}each k;
        ask_prices:{[m;i] m+(0.05 0.1 0.2+(0.01*i mod 2))}'[mid;k]; ask_sizes:{[i] 2e6*(1 3 2f+i mod 3)}each k;
        time:from_ts+(step*k)+.qt.qpipe.job.lob_measure.lag)}

/ How long after its stamp the plant receives a book (its `time`); a test sets it to give the books a recorder latency.
.qt.qpipe.job.lob_measure.lag:0D

/ An hour of X on two sources and Y on one, books every 5 seconds (a few quiet stretches), and a book before the hour for the opening book of the first windows.
.qt.qpipe.job.lob_measure.scenario:{[]
    f:.qt.qpipe.job.lob_measure.t0;
    a:.qt.qpipe.job.lob_measure.books[`X;`UQFDEPTH;`fx;f;0D00:00:05;720;0];
    b:.qt.qpipe.job.lob_measure.books[`X;`UQFFX;`fx;f+0D00:00:01;0D00:00:07;500;3];
    c:.qt.qpipe.job.lob_measure.books[`Y;`XNAS;`equity;f+0D00:00:02;0D00:00:04;900;5];
    s:`source_time xasc a,b,c;
    s where not (s`source_time) within (f+0D00:20:00;f+0D00:21:00)}

.qt.qpipe.job.lob_measure.before:{[]
    update source_time:2026.09.17D09:59:57, time:2026.09.17D09:59:57 from 1#.qt.qpipe.job.lob_measure.books[`X;`UQFDEPTH;`fx;2026.09.17D10:00:00;0D00:00:01;1;0]}

/ The books after lo and up to a, fed, and then the grid point a evaluated.
.qt.qpipe.job.lob_measure.tick_to:{[o;lo;a]
    rows:select from o where time>lo, time<=a;
    if[count rows; .qpipe.job.lob_measure.on_batch[`market_data;rows]];
    `.qt.qpipe.job.lob_measure.clock set a;
    .qpipe.job.lob_measure.evaluate a}

/ The live job over the books, ticked on its own grid from from_ts to to_ts; every row it published inside [from_ts; to_ts). The job's clock and zone are moved and put back.
.qt.qpipe.job.lob_measure.live:{[o;from_ts;to_ts]
    p:.qpipe.transform.lob_measure.period;
    `.qt.qpipe.job.lob_measure.saved set (.qpipe.job.lob_measure.now;.qetl.job.stream.rolling.zone_offset);
    .qetl.job.stream.reset `lob_measure;
    `.qpipe.job.lob_measure.now set {[] .qt.qpipe.job.lob_measure.clock};
    `.qetl.job.stream.rolling.zone_offset set {[] 0D};
    `.qt.qpipe.job.lob_measure.sent set ();
    .qetl.job.stream.wire[`lob_measure;{[t;x] .qt.qpipe.job.lob_measure.sent,:enlist x; count x}];
    pts:from_ts+(p*til `long$(to_ts-from_ts)%p);
    {[o;pts;i] .qt.qpipe.job.lob_measure.tick_to[o;$[i=0;-0Wp;pts i-1];pts i]}[o;pts] each til count pts;
    out:raze .qt.qpipe.job.lob_measure.sent;
    `.qpipe.job.lob_measure.now set .qt.qpipe.job.lob_measure.saved 0;
    `.qetl.job.stream.rolling.zone_offset set .qt.qpipe.job.lob_measure.saved 1;
    .qetl.job.stream.reset `lob_measure;
    select from out where as_of>=from_ts, as_of<to_ts}

.qt.qpipe.job.lob_measure.fixture_fn:{[] `market_data`books_before!(.qt.qpipe.job.lob_measure.scn;.qt.qpipe.job.lob_measure.before[])}

.qt.qpipe.job.hdb_lob_measure_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.lob_measure.dir];
    system"mkdir -p ",.qt.qpipe.job.lob_measure.dir;
    }

.qt.qpipe.job.hdb_lob_measure_backfill.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.lob_measure.dir];
    `.qt.qpipe.job.lob_measure.lag set 0D;
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_LOB_BOOK;""];
    .qetl.job.bounded.state.release_lock `hdb_lob_measure_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_lob_measure_backfill;
    `lob_measure set 0#.qetl.plant.shape `lob_measure;
    `.qt.qpipe.job.lob_measure.scn set .qt.qpipe.job.lob_measure.scenario[];
    `.qt.qpipe.job.lob_measure.orig set (.qetl.source.def `hdb_lob_book)`fixture;
    .qt.support.set_field[`.qetl.source.sources;`hdb_lob_book;`fixture;.qt.qpipe.job.lob_measure.fixture_fn];
    }

.qt.qpipe.job.hdb_lob_measure_backfill.tearDown_release:{[]
    .qt.support.set_field[`.qetl.source.sources;`hdb_lob_book;`fixture;.qt.qpipe.job.lob_measure.orig];
    .qpipe.job.hdb_lob_measure_backfill.cleanup[];
    }

/ The worker over [from_ts; to_ts) of the scenario, and what it wrote.
.qt.qpipe.job.lob_measure.twin:{[from_ts;to_ts]
    .qpipe.job.hdb_lob_measure_backfill.init[.qt.qpipe.job.lob_measure.spec_for[`v1;from_ts;to_ts]];
    r:.qpipe.job.hdb_lob_measure_backfill.run[];
    (r;select from (get `lob_measure) where as_of>=from_ts, as_of<to_ts)}

/ The series, comparable: the same columns, in a total order, without the receipt `time`.
.qt.qpipe.job.lob_measure.norm:{[t] `as_of`sym`venue`window`measure`variant`agg xasc select as_of, sym, venue, window, measure, variant, agg, val, cover, n_books from t}

.qt.qpipe.job.hdb_lob_measure_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    from_ts:.qt.qpipe.job.lob_measure.t0;
    to_ts:from_ts+0D01;
    o:.qt.qpipe.job.lob_measure.before[],.qt.qpipe.job.lob_measure.scn;
    lv:.qt.qpipe.job.lob_measure.norm[.qt.qpipe.job.lob_measure.live[o;from_ts;to_ts]];
    tw:.qt.qpipe.job.lob_measure.twin[from_ts;to_ts];
    .qunit.assertEquals[(tw 0)`state;`completed;"the worker ran"];
    .qunit.assertTrue[(count lv)>3000;"a real series: an hour of grid points, three windows, the keys and about 45 features"];
    .qunit.assertEquals[count distinct lv`venue;3;"all three sources"];
    .qunit.assertEquals[distinct exec window from lv where as_of=from_ts+0D00:05:30;0D00:00:30 0D00:05;"the hour is not due at half past five"];
    .qunit.assertEquals[distinct exec window from lv where as_of=from_ts+0D00:10:30;0D00:00:30 0D00:05;"nor at ten and a half past"];
    .qunit.assertTrue[0D01 in exec window from lv where as_of=from_ts+0D00:10;"but it is at ten past"];
    .qunit.assertTrue[(`spread_bps in lv`measure) and `ofi_beta in lv`measure;"state, flow and window features alike"];
    .qunit.assertEquals[count .qt.qpipe.job.lob_measure.norm tw 1;count lv;"as many rows"];
    .qunit.assertEquals[.qt.qpipe.job.lob_measure.norm[tw 1];lv;"the same series, row for row, to the last digit"]};

.qt.qpipe.job.hdb_lob_measure_backfill.test_the_twin_cuts_each_grid_point_on_the_receipt_as_the_live_job_does:{[t]
    / every book reaches the plant 30ms after its stamp: a book stamped just before a grid point is received after it
    `.qt.qpipe.job.lob_measure.lag set 0D00:00:00.030;
    `.qt.qpipe.job.lob_measure.scn set .qt.qpipe.job.lob_measure.scenario[];
    from_ts:.qt.qpipe.job.lob_measure.t0;
    to_ts:from_ts+0D01;
    o:.qt.qpipe.job.lob_measure.before[],.qt.qpipe.job.lob_measure.scn;
    lv:.qt.qpipe.job.lob_measure.norm[.qt.qpipe.job.lob_measure.live[o;from_ts;to_ts]];
    tw:.qt.qpipe.job.lob_measure.twin[from_ts;to_ts];
    `.qt.qpipe.job.lob_measure.lag set 0D;
    .qunit.assertEquals[.qt.qpipe.job.lob_measure.norm[tw 1];lv;"the same series with a receipt latency"]};

.qt.qpipe.job.hdb_lob_measure_backfill.test_rerunning_a_window_replaces_its_rows_and_clears_a_stale_one:{[t]
    f:.qt.qpipe.job.lob_measure.t0;
    stale:([] time:enlist f+0D00:00:30; sym:enlist `Q; venue:enlist `LP_Z; window:enlist 0D00:05; as_of:enlist f+0D00:00:30; measure:enlist `spread_bps; variant:enlist `; agg:enlist `twa; val:enlist 9f; cover:enlist 1f; n_books:enlist 3);
    `lob_measure set (get `lob_measure),stale;
    .qt.qpipe.job.lob_measure.twin[f;f+0D01];
    n:count get `lob_measure;
    .qt.qpipe.job.lob_measure.twin[f;f+0D01];
    .qunit.assertEquals[count get `lob_measure;n;"same count after a second run"];
    .qunit.assertEquals[count distinct `sym`venue`window`as_of`measure`variant`agg#get `lob_measure;n;"and the key is unique"];
    .qunit.assertEquals[count select from (get `lob_measure) where sym=`Q;0;"a row the re-derivation no longer makes is gone"]};

/ An hour with no book of its own runs no transform, so a replace would clear the live job's rows for it (its 1h windows keep running after the
/ last book) and write nothing: the worker spares a window it read nothing for, and the quiet hour keeps them.
.qt.qpipe.job.hdb_lob_measure_backfill.test_a_quiet_hour_leaves_the_live_rows_it_cannot_replace:{[t]
    .qetl.cfg.set_layers[()!();()!();()!()];    / the worker's own on_conflict, not the suite's
    q:.qt.qpipe.job.lob_measure.t0+0D05;
    live:([] time:enlist q+0D00:10; sym:enlist `X; venue:enlist `UQFDEPTH; window:enlist 0D01; as_of:enlist q+0D00:10; measure:enlist `spread_bps; variant:enlist `; agg:enlist `twa; val:enlist 1f; cover:enlist 1f; n_books:enlist 5);
    `lob_measure set (get `lob_measure),live;
    r:.qt.qpipe.job.lob_measure.twin[q;q+0D01];
    .qunit.assertEquals[(r 0)`state;`completed;"the run completes"];
    .qunit.assertEquals[count select from (get `lob_measure) where as_of within (q;q+0D01);1;"and the live job's row for the quiet hour is still there"];
    .qunit.assertEquals[(.qetl.job.bounded.def `hdb_lob_measure_backfill)`on_conflict`spare_unread;(`replace;`sym`venue`measure`variant`agg);"declared a replace that spares it"]};

/ A stored row of a source the run read no book of, and of a grid point it made nothing at, are not its to delete: the books may be missing.
.qt.qpipe.job.hdb_lob_measure_backfill.test_a_rebuild_leaves_the_rows_it_cannot_make_again:{[t]
    f:.qt.qpipe.job.lob_measure.t0;
    .qt.qpipe.job.lob_measure.twin[f;f+0D01];
    .qetl.cfg.set_layers[()!();()!();()!()];
    one:1#get `lob_measure;
    `lob_measure set (get `lob_measure),(update venue:`LP_GONE from one),update as_of:f+0D00:59:59 from one;
    n:count get `lob_measure;
    .qt.support.reset_coverage_ledger[];
    .qt.qpipe.job.lob_measure.twin[f;f+0D01];
    .qunit.assertEquals[count get `lob_measure;n;"both are still there"]};

/ The live job drops an undeclared source's books; the backfill refuses the window, or it would be covered without that source's rows for good.
.qt.qpipe.job.hdb_lob_measure_backfill.test_an_undeclared_source_refuses_the_window_and_the_rerun_after_declaring_it_fills_it:{[t]
    f:.qt.qpipe.job.lob_measure.t0;
    saved:.qetl.venue.ladder_sources;
    `.qt.qpipe.job.lob_measure.scn set `source_time xasc .qt.qpipe.job.lob_measure.scn,.qt.qpipe.job.lob_measure.books[`X;`LP_NEW;`fx;f+0D00:00:03;0D00:00:05;60;0];
    before:.qt.qpipe.job.lob_measure.twin[f;f+0D01];
    `.qetl.venue.ladder_sources set saved,enlist[`LP_NEW]!enlist `full_amount;
    after:.qt.qpipe.job.lob_measure.twin[f;f+0D01];
    `.qetl.venue.ladder_sources set saved;
    .qunit.assertEquals[((before 0)`windows_completed;count before 1);(0;0);"nothing written and nothing completed"];
    .qunit.assertEquals[(after 0)`windows_completed;1;"so the same command runs the window"];
    .qunit.assertEquals[asc distinct (after 1)`venue;`LP_NEW`UQFDEPTH`UQFFX`XNAS;"with every source's rows"];
    old:update venue:`LP_NEW from .qt.qpipe.job.lob_measure.before[];
    .qunit.assertThrows[.qpipe.job.hdb_lob_measure_backfill.series[.qt.qpipe.job.lob_measure.books[`X;`UQFDEPTH;`fx;f;0D00:00:05;2;0];];old;"venue: no ladder kind declared for venue LP_NEW - declare it*";"a source in the history alone too: its hour windows reach into this one"]};

.qt.qpipe.job.hdb_lob_measure_backfill.test_an_unaligned_range_is_refused_because_the_window_is_derived_from_the_hour:{[t]
    .qunit.assertThrows[{.qpipe.job.hdb_lob_measure_backfill.init x};.qt.qpipe.job.lob_measure.spec_for[`v1;.qt.qpipe.job.lob_measure.t0+0D00:00:30;.qt.qpipe.job.lob_measure.t0+0D01:00:30];"*multiples of*";"a run not on the hour is refused"]};

/ ------------------------------------------------------------------------------------------------------------------- the time budget

/ n books of X on UQFDEPTH `step` apart: `levels` levels a side, the mid on a slow sine, the spread and the sizes cycling. Built from arithmetic, so it is the same every run.
.qt.qpipe.job.lob_measure.hour_books:{[from_ts;step;n;levels]
    i:til n;
    mid:100f+(0.5f*sin 0.001f*i);
    half:0.01f*(1+i mod 3);
    lv:0.01f*til levels;
    ([] source_time:from_ts+(step*i); sym:n#`X; venue:n#`UQFDEPTH; market:n#`fx;
        bid_prices:{[m;h;lv] m-(h+lv)}[;;lv]'[mid;half];
        bid_sizes:{[lv;k] 1e6*(1f+(k+til count lv) mod 5)}[lv] each i;
        ask_prices:{[m;h;lv] m+(h+lv)}[;;lv]'[mid;half];
        ask_sizes:{[lv;k] 1e6*(1f+(k+2+til count lv) mod 4)}[lv] each i)}

/ A limit on one publication, in milliseconds, over a realistic hour: a book every 100 ms of 10 levels a side, one sym on one source (36,050 books: the
/ hour and the look-back). The grid is 30 seconds, so a publication must be far inside it; the hour's, every 5 minutes, computes the state features
/ over the whole hour once. Measured on a laptop: about 1.8 s at a five minute point and 0.15 s at a half minute point.
.qt.qpipe.job.lob_measure.budget_hour_ms:6000
.qt.qpipe.job.lob_measure.budget_half_ms:1500

.qt.qpipe.job.lob_measure.test_one_publication_over_an_hour_of_books_is_inside_its_time_budget:{[t]
    a:2026.09.17D10:00:00;
    b:.qt.qpipe.job.lob_measure.hour_books[a-0D01:00:05;0D00:00:00.100;36050;10];
    s:.z.p;
    r:.qetl.job.stream.rolling.compute[`lob_measure;b;a;0Np];
    ms:`long$(.z.p-s)%1000000;
    -1 "  lob_measure: the hour's publication over ",string[count b]," books took ",string[ms]," ms";
    .qunit.assertEquals[distinct r`window;.qpipe.transform.lob_measure.windows;"all three window lengths were published"];
    .qunit.assertTrue[(count r)>=120;"and the features of each"];
    / The budgets are a production interpreter's: PeachQ computes the same rows (held equal by the twin test)
    / more slowly, and by a varying margin, so a timing is no known gap there - it is measured on KDB-X (#3377)
    if[.qetl.io.on_peachq; :.qunit.assertTrue[1b;"PeachQ's speed is not KDB-X's: the budget is measured on KDB-X"]];
    .qunit.assertTrue[ms<.qt.qpipe.job.lob_measure.budget_hour_ms;"the five minute point (all three windows) is inside ",string[.qt.qpipe.job.lob_measure.budget_hour_ms]," ms"];
    b2:b,.qt.qpipe.job.lob_measure.hour_books[a+0D00:00:00.100;0D00:00:00.100;300;10];
    s:.z.p;
    r2:.qetl.job.stream.rolling.compute[`lob_measure;b2;a+0D00:00:30;0Np];
    ms2:`long$(.z.p-s)%1000000;
    -1 "  lob_measure: the half minute's publication took ",string[ms2]," ms";
    .qunit.assertEquals[distinct r2`window;2#.qpipe.transform.lob_measure.windows;"the hour is not published at the half minute"];
    .qunit.assertTrue[ms2<.qt.qpipe.job.lob_measure.budget_half_ms;"the half minute point is inside ",string[.qt.qpipe.job.lob_measure.budget_half_ms]," ms"]};

/ ------------------------------------------------------------------------------------------ what the tree's suites ask of a job

/ What test_job_output_contracts.q drives the live job with: a batch of books, so it publishes its rows.
.qt.qpipe.job.lob_measure.contract_driver:{[]
    saved:.qpipe.job.lob_measure.now;
    .qetl.job.stream.reset `lob_measure;
    `.qpipe.job.lob_measure.now set {[] 2026.09.17D10:01:00};
    rows:.qt.qpipe.job.lob_measure.hour_books[2026.09.17D10:00:00;0D00:00:01;60;3];
    .qpipe.job.lob_measure.on_batch[`market_data;update time:source_time from rows];
    .qpipe.job.lob_measure.evaluate 2026.09.17D10:01:00;
    `.qpipe.job.lob_measure.now set saved;
    .qetl.job.stream.reset `lob_measure}

/ test_twins.q lists every stream job with a backfill twin, with how its transform's inputs are renamed for the twin's. The twin's transform
/ (hdb_lob_measure) wraps the live one over two inputs, so `agrees` cannot feed it the stream's examples: none, and the twin is held by its own test.
.qt.qpipe.job.lob_measure.twin_renames:()!()

/ The twin's equivalence is a live run, not an example.
.qt.qpipe.job.lob_measure.twin_test:"tests/q/test_lob_measure.q: the live job and the worker over one hour, row for row"

/ test_replay_equivalence.q scripts the replaying jobs of the tree.
.qt.qpipe.job.lob_measure.replay_excluded:"a rolling job: its replay is the kind's (tests/q/test_rolling.q holds a restart to the uninterrupted series), and the series itself is held to the HDB twin's by test_the_twin_gives_the_live_series_over_an_hour_row_for_row"
