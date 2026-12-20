/ test_vol_measure.q - the live volatility measures of the book feed (.qt.qpipe.job.vol_measure, #3064).
/ .
/ The job adds no arithmetic: every published value is .qf.mkt.vol_measure on a window cut to the library's vocabulary, so the tests hold the ASSEMBLY -
/ what is published, for which key and window, under which declaration, with which fit - and hold values to the library through the dispatcher and to
/ a few worked by hand. The library's own values are tests/q/test_volatility*.q's.

/ A twin's input is named after the table it reads: the live job's `books` is the twin's `market_data`.
.qt.qpipe.job.vol_measure.twin_renames:enlist[`books]!enlist `market_data

/ Why tests/q/test_replay_equivalence.q does not script it: the job is a rolling job and adds no time rule of its own - its restart and replay rules
/ are the rolling kind's, scripted there through order_quality - and the measure set and the fits are read, not remembered.
/ Where tests/q/test_twins.q finds its equivalence held: the live job and the worker over one hour, in the twin's own test file.
.qt.qpipe.job.vol_measure.twin_test:"tests/q/test_hdb_vol_measure_backfill.q: the live job and the worker over one hour, row for row"

.qt.qpipe.job.vol_measure.replay_excluded:"a rolling job: its replay rules are the rolling kind's, scripted there through order_quality; it adds no time rule of its own"

.qt.qpipe.job.vol_measure.dir:"build/test-status-vol"

.qt.qpipe.job.vol_measure.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.vol_measure.dir];
    system"mkdir -p ",.qt.qpipe.job.vol_measure.dir;
    }

.qt.qpipe.job.vol_measure.setUp_fresh:{[]
    .qt.support.reset_snapshots[];
    .qpipe.transform.vol_measure.reload[];
    `.qpipe.transform.vol_measure.ticks set (`symbol$())!`float$();
    `.qpipe.transform.vol_measure.reference set `;
    }

.qt.qpipe.job.vol_measure.tearDown_restore:{[]
    `.qpipe.transform.vol_measure.ticks set (`symbol$())!`float$();
    `.qpipe.transform.vol_measure.reference set `;
    .qt.support.reset_snapshots[];
    .qpipe.transform.vol_measure.reload[];
    }

/ The window the example's rows make, as the library reads it.
.qt.qpipe.job.vol_measure.window_of:{[rows] .qf.mkt.vol_book[rows;`source_time]}

/ Books of one sym on one source: n one-level books `step` apart from 10:00:00, the mid walking the library tests' steps from `base`.
.qt.qpipe.job.vol_measure.books:{[sym;venue;base;n;step]
    mid:base+0.25f*n#0 1 2 1 0 -1 0 1 3 2;
    ([] source_time:2026.09.17D10:00:00.000000000+step*til n; sym:n#sym; venue:n#venue;
        bid_prices:enlist each mid-0.05; bid_sizes:enlist each n#1e6; ask_prices:enlist each mid+0.05; ask_sizes:enlist each n#2e6)}

/ Rows through the live job and what it published at as_of: the rows are received as they are stamped, the job's clock is as_of. The job is reset
/ before and after, its publication wired to a capture.
.qt.qpipe.job.vol_measure.published:{[rows;as_of]
    `.qt.qpipe.job.vol_measure.got set ();
    `.qt.qpipe.job.vol_measure.saved set .qpipe.job.vol_measure.now;
    .qetl.job.stream.reset `vol_measure;
    `.qpipe.job.vol_measure.now set {[] .qt.qpipe.job.vol_measure.clock};
    `.qt.qpipe.job.vol_measure.clock set as_of;
    .qetl.job.stream.wire[`vol_measure;{[t;x] .qt.qpipe.job.vol_measure.got,:enlist x; count x}];
    if[count rows; .qpipe.job.vol_measure.on_batch[`market_data;update time:source_time from rows]];
    .qpipe.job.vol_measure.evaluate as_of;
    out:$[count .qt.qpipe.job.vol_measure.got; raze .qt.qpipe.job.vol_measure.got; 0#.qetl.plant.published `vol_measure];
    `.qpipe.job.vol_measure.now set .qt.qpipe.job.vol_measure.saved;
    .qetl.job.stream.reset `vol_measure;
    out}

/ A fit snapshot of a model for a key, stored: what hdb_vol_fit_backfill records.
.qt.qpipe.job.vol_measure.store_fit:{[sym;venue;measure;fit_to;params]
    c:`sym`venue`measure`fit_from`fit_to`n_obs`params!(sym;venue;measure;fit_to-2D;fit_to;1000;params);
    .qetl.snapshot.record_as[.qetl.snapshot.id_of[`vol_model;c];`vol_model;c;`test;"a fit"]}

/ What tests/q/test_job_output_contracts.q drives: books in, a grid point evaluated, and what the job publishes is held to the plant's vol_measure.
/ The suite has wired the job to its recorder; only the buffer and the clock are ours, put back after.
.qt.qpipe.job.vol_measure.contract_driver:{[]
    saved:.qpipe.job.vol_measure.now;
    .qetl.job.stream.reset `vol_measure;
    `.qpipe.job.vol_measure.now set {[] 2026.09.17D10:01:00};
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    .qpipe.job.vol_measure.on_batch[`market_data;update time:source_time from rows];
    .qpipe.job.vol_measure.evaluate 2026.09.17D10:01:00;
    `.qpipe.job.vol_measure.now set saved;
    .qetl.job.stream.reset `vol_measure}

/ ---------------------------------------------------------------- DECLARATION

.qt.qpipe.job.vol_measure.test_the_job_is_a_rolling_job_over_the_books_that_is_on_demand:{[t]
    d:.qetl.job.stream.rolling.def `vol_measure;
    .qunit.assertEquals[(d`events;d`outputs;d`transform);(`market_data;enlist `vol_measure;`vol_measure);"market_data in, vol_measure out"];
    .qunit.assertEquals[d`windows;0D00:00:30 0D00:05:00 0D01:00:00;"30 seconds, 5 minutes, an hour"];
    .qunit.assertEquals[(d`period;d`event_time;d`by);(0D00:00:30;`source_time;enlist `sym);"a 30 second grid on the venue's stamp, by sym"];
    j:.qetl.job.stream.def `vol_measure;
    .qunit.assertEquals[(j`procname;j`start_with_all);(`vol_measure1;0b);"on demand, never with the stack"];
    .qunit.assertEquals[first .qetl.uptime.twins `vol_measure;`hdb_vol_measure_backfill;"its twin, and only its own"]};

.qt.qpipe.job.vol_measure.test_every_registry_measure_is_in_exactly_one_feed_so_a_new_measure_needs_no_edit:{[t]
    all_:(0!.qf.mkt.vol_measures)`name;
    b:.qpipe.transform.vol_measure.measures `book;
    r:.qpipe.transform.vol_measure.measures `trade;
    .qunit.assertEquals[asc b,r;asc all_;"the two feeds together are the registry"];
    .qunit.assertEquals[b inter r;`symbol$();"and share nothing"];
    .qunit.assertEquals[asc r;asc `trade_rate`roll_spread`kyle_lambda`amihud`volume_rv;"the trade measures are those whose input is trades"];
    .qunit.assertEquals[(-5#b);`garch`gjr`har`kalman`hawkes;"the fitted models come last"]};

/ ----------------------------------------------------------------- ASSEMBLY

.qt.qpipe.job.vol_measure.test_every_value_is_the_librarys_through_the_dispatcher_on_the_window_it_names:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    out:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    five:select from out where window=0D00:05;
    .qunit.assertTrue[(count five)>20;"most of the registry has a value on 40 books"];
    .qunit.assertEquals[distinct five`feed;enlist `book;"from the book feed"];
    .qunit.assertEquals[distinct five`as_of;enlist 2026.09.17D10:01:00;"as of the grid point"];
    .qunit.assertEquals[distinct five`model_id;enlist `;"no model without a fit"];
    w:.qt.qpipe.job.vol_measure.window_of rows;
    bars:.qf.mkt.vol_bars[w;0D00:00:30];
    direct:{[w;bars;n] .qf.mkt.vol_measure[n;$[`bars=(.qf.mkt.vol_measures n)`input;bars;w];::]}[w;bars] each five`measure;
    .qunit.assertEquals[five`val;direct;"each is the dispatcher's, called on the window and the bars, with no arithmetic of the job's"];
    .qunit.assertTrue[not any null five`val;"nothing is published as a null"]};

.qt.qpipe.job.vol_measure.test_a_few_values_are_worked_by_hand:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    out:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    five:select from out where window=0D00:05;
    v:{[five;m] first exec val from five where measure=m}[five];
    / one level a side, bid 0.05 below and ask 0.05 above the mid: the quoted spread is 0.1 over the mid, in bps, averaged over the books
    mids:100f+0.25f*40#0 1 2 1 0 -1 0 1 3 2;
    .qt.support.assertApprox[v `quoted_spread;avg 1e4*0.1%mids;1e-9;"0.1 over each mid, in bps, averaged"];
    / tick_intensity is the changes of mid per second of the span (39 seconds)
    moves:sum 0<>1_deltas mids;
    .qt.support.assertApprox[v `tick_intensity;moves%39f;1e-12;"the changes of mid per second of the window's span"];
    / rv is the root of the sum of squared one second log returns
    .qt.support.assertApprox[v `rv;sqrt sum r*r:1_deltas log mids;1e-12;"the root sum of squared returns"]};

.qt.qpipe.job.vol_measure.test_a_window_shorter_than_a_measures_minimum_publishes_no_row_for_it:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;3;0D00:00:01];
    out:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:00:30];
    five:select from out where window=0D00:05;
    .qunit.assertTrue[`rv in five`measure;"three books give a realised vol"];
    .qunit.assertFalse[`abs_autocorr in five`measure;"but not an autocorrelation, which wants five"];
    .qunit.assertFalse[any null out`val;"and nothing is a null"]};

.qt.qpipe.job.vol_measure.test_the_windows_are_cut_half_open_on_the_left:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    out:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:00:30];
    / the books at 10:00:00 .. 10:00:30 are in the window ending 10:00:30; one exactly 30s old (10:00:00) is OUT of the 30s window
    thirty:select from out where window=0D00:00:30, measure=`trade_rate;
    two:select from out where window=0D00:00:30, measure=`tick_intensity;
    .qunit.assertEquals[count thirty;0;"books have no trade rate"];
    n:first exec val from two;
    mids:100f+0.25f*1_31#0 1 2 1 0 -1 0 1 3 2;
    .qunit.assertEquals[count mids;30;"the window ending 10:00:30 holds 30 books: not the one at 10:00:00, exactly 30s old"];
    .qt.support.assertApprox[enlist n;enlist (sum 0<>1_deltas mids)%29f;1e-12;"over their 29 seconds of span"]};

.qt.qpipe.job.vol_measure.test_each_key_is_its_own_and_a_sym_across_venues_is_published_under_all:{[t]
    a:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    b:.qt.qpipe.job.vol_measure.books[`X;`LP_B;100.2;40;0D00:00:01];
    out:.qt.qpipe.job.vol_measure.published[a,b;2026.09.17D10:01:00];
    five:select from out where window=0D00:05;
    .qunit.assertEquals[asc distinct five`venue;asc `LP_A`LP_B`all;"two venues and the pair"];
    .qunit.assertEquals[exec measure from five where venue=`all, sym=`X;`venue_dispersion`venue_crossing;"the cross-venue measures, only under all"];
    .qunit.assertEquals[(select from five where venue=`LP_A, measure=`rv)`val;(select from out where window=0D00:05, venue=`LP_A, measure=`rv)`val;"a venue's rows are its own"];
    w:.qt.qpipe.job.vol_measure.window_of a;
    .qt.support.assertApprox[(select from five where venue=`LP_A, measure=`rv)`val;enlist .qf.mkt.vol_measure[`rv;w;::];1e-15;"LP_A's rv is its books' alone"]};

.qt.qpipe.job.vol_measure.test_a_measure_that_needs_a_declaration_publishes_only_for_the_syms_that_made_one:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    off:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    .qunit.assertFalse[`tick_move in off`measure;"no tick declared, no tick_move"];
    `.qpipe.transform.vol_measure.ticks set enlist[`X]!enlist 0.25;
    on:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    .qunit.assertTrue[`tick_move in on`measure;"declared, it is published"];
    w:.qt.qpipe.job.vol_measure.window_of rows;
    .qt.support.assertApprox[exec val from on where window=0D00:05, measure=`tick_move;enlist .qf.mkt.vol_measure[`tick_move;w;enlist[`tick]!enlist 0.25];1e-12;"in the library's own ticks"] ;
    .qunit.assertEquals[(select from on where measure=`tick_move)`sym;(count select from on where measure=`tick_move)#`X;"for X only"]};

.qt.qpipe.job.vol_measure.test_beta_residual_needs_the_reference_and_basket_vol_spans_the_syms:{[t]
    x:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    y:.qt.qpipe.job.vol_measure.books[`Y;`LP_A;50f;40;0D00:00:01];
    out:.qt.qpipe.job.vol_measure.published[x,y;2026.09.17D10:01:00];
    five:select from out where window=0D00:05, venue=`all;
    .qunit.assertEquals[exec measure from five;enlist `basket_vol;"two syms: a basket across them, and no beta without a reference"];
    .qunit.assertEquals[exec sym from five;enlist `all;"under sym all"];
    `.qpipe.transform.vol_measure.reference set `X;
    out2:.qt.qpipe.job.vol_measure.published[x,y;2026.09.17D10:01:00];
    b:select from out2 where window=0D00:05, measure=`beta_residual;
    .qunit.assertEquals[b`sym;enlist `Y;"Y's residual vol against the reference X"]};

/ ------------------------------------------------------------------- FITS

.qt.qpipe.job.vol_measure.fitted:{[] `omega`alpha`beta`step!(1e-8;0.1;0.8;0D00:00:01)}

.qt.qpipe.job.vol_measure.test_a_model_measure_is_published_only_once_a_fit_exists_and_names_it:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    none:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    .qunit.assertFalse[`garch in none`measure;"no fit, no garch"];
    id:.qt.qpipe.job.vol_measure.store_fit[`X;`LP_A;`garch;2026.09.17D00:00:00;.qt.qpipe.job.vol_measure.fitted[]];
    .qpipe.transform.vol_measure.reload[];
    out:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    g:select from out where window=0D00:05, measure=`garch;
    .qunit.assertEquals[g`model_id;enlist id;"the row names the snapshot it ran under"];
    w:.qt.qpipe.job.vol_measure.window_of rows;
    .qt.support.assertApprox[g`val;enlist .qf.mkt.vol_measure[`garch;w;enlist[`params]!enlist .qt.qpipe.job.vol_measure.fitted[]];1e-15;"the library's garch with the stored parameters"];
    .qunit.assertFalse[`gjr in out`measure;"and only the model that was fitted"]};

.qt.qpipe.job.vol_measure.test_the_newest_fit_by_its_end_wins_not_the_last_stored:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    newer:.qt.qpipe.job.vol_measure.store_fit[`X;`LP_A;`garch;2026.09.17D00:00:00;`omega`alpha`beta`step!(1e-8;0.2;0.7;0D00:00:01)];
    older:.qt.qpipe.job.vol_measure.store_fit[`X;`LP_A;`garch;2026.09.16D00:00:00;.qt.qpipe.job.vol_measure.fitted[]];
    .qpipe.transform.vol_measure.reload[];
    out:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    .qunit.assertEquals[(select from out where window=0D00:05, measure=`garch)`model_id;enlist newer;"the fit that ended 09.17 although the 09.16 one was stored after it"];
    .qunit.assertTrue[not newer=older;"two snapshots"]};

.qt.qpipe.job.vol_measure.test_a_fit_ending_after_the_window_is_never_used:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    .qt.qpipe.job.vol_measure.store_fit[`X;`LP_A;`garch;2026.09.18D00:00:00;.qt.qpipe.job.vol_measure.fitted[]];
    .qpipe.transform.vol_measure.reload[];
    out:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    .qunit.assertFalse[`garch in out`measure;"a fit made tomorrow cannot value today: the window would see the future"]};

.qt.qpipe.job.vol_measure.test_a_fit_for_another_key_is_not_used:{[t]
    rows:.qt.qpipe.job.vol_measure.books[`X;`LP_A;100f;40;0D00:00:01];
    .qt.qpipe.job.vol_measure.store_fit[`X;`LP_B;`garch;2026.09.17D00:00:00;.qt.qpipe.job.vol_measure.fitted[]];
    .qt.qpipe.job.vol_measure.store_fit[`Z;`LP_A;`garch;2026.09.17D00:00:00;.qt.qpipe.job.vol_measure.fitted[]];
    .qpipe.transform.vol_measure.reload[];
    out:.qt.qpipe.job.vol_measure.published[rows;2026.09.17D10:01:00];
    .qunit.assertFalse[`garch in out`measure;"a fit belongs to its sym and venue"]};

/ ------------------------------------------------------------ THE TRANSFORM

.qt.qpipe.job.vol_measure.test_the_transforms_example_holds_and_an_empty_input_publishes_nothing:{[t]
    r:.qetl.transform.verify `vol_measure;
    .qunit.assertTrue[all r`passed;"the declared examples hold"];
    .qunit.assertEquals[count .qpipe.transform.vol_measure.book_stats 0#.qpipe.job.vol_measure.book_rows;0;"no rows, no measures"]};

.qt.qpipe.job.vol_measure.test_the_skip_list_takes_a_measure_out_of_the_set:{[t]
    `.qpipe.transform.vol_measure.skip set `rv`kernel;
    b:.qpipe.transform.vol_measure.measures `book;
    `.qpipe.transform.vol_measure.skip set `symbol$();
    .qunit.assertFalse[any b in `rv`kernel;"skipped"];
    .qunit.assertTrue[`bipower in b;"the rest stay"]};

/ ------------------------------------------------------------------ THE GUIDE

.qt.qpipe.job.vol_measure.test_the_guide_names_every_measure_of_the_registry_and_no_other:{[t]
    lines:read0 `:docs/guides/volatility.md;
    / the table between the heading of the measures and the next heading
    from_i:first where {$[8<count x; ("## The "~7#x) and x[7] in "0123456789"; 0b]} each lines;
    upto:from_i+1+first where {"## "~3#x} each (from_i+1)_lines;
    section:lines from_i+til upto-from_i;
    rows:section where {"  | `"~5#x} each section;
    named:{`$first "`" vs 5_x} each rows;
    .qunit.assertEquals[asc named;asc (0!.qf.mkt.vol_measures)`name;"the guide's table is the registry, row for row"]};

/ The declared example's two halves, called rather than read from the declaration: the book transform on the example's books is its rows.
.qt.qpipe.job.vol_measure.test_the_book_transform_on_the_example_books_is_the_example:{[t]
    want:.qpipe.job.vol_measure.example_expected[];
    .qunit.assertTrue[0<count want;"the example has rows"];
    .qunit.assertEquals[.qpipe.transform.vol_measure.book_stats .qpipe.job.vol_measure.example_rows[];want;"the transform gives them"]};

/ A fitted model's params carry the sampling keys it was fitted with; a fit that itself holds a `params` key is nested whole, not appended
/ twice - KDB-X threw 'mismatch and PeachQ built a table (#3064).
.qt.qpipe.job.vol_measure.test_a_models_params_carry_its_sampling_keys_and_nest_the_fit_whole:{[t]
    fit:`step`omega!(0D00:00:01;1e-6);
    .qunit.assertEquals[.qpipe.transform.vol_measure.model_params[`garch;fit];`step`params!(0D00:00:01;fit);"the step it shares, and the fit under params"];
    odd:`step`params!(0D00:00:01;1f);
    .qunit.assertEquals[.qpipe.transform.vol_measure.model_params[`garch;odd];`step`params!(0D00:00:01;odd);"a fit holding params is nested, not merged"]};

/ --- an output table shared with another job (#3153) ------------------------

/ #3153 STREAM-2: vol_measure and vol_measure_trades publish onto one table, and
/ each read the other's rows - echoed by the plant - as its own publication: the
/ other's grid point advanced its last_as_of, so it skipped that point entirely.
/ Each reads back only the rows its `owns` names (feed `book or `trade).
.qt.qpipe.job.vol_measure.test_a_row_of_a_job_sharing_the_output_does_not_spend_this_ones_grid_point:{[t]
    .qetl.job.stream.reset `vol_measure;
    at:2026.09.17D10:00:30;
    row:{[at;f] ([] time:enlist at; sym:`BTCUSD; venue:`xsim; window:0D00:00:30; as_of:at; measure:`rv; val:1f; model_id:`; feed:f)}[at];
    .qpipe.job.vol_measure.on_batch[`vol_measure;row `trade];
    other:.qpipe.job.vol_measure.last_as_of;
    .qpipe.job.vol_measure.on_batch[`vol_measure;row `book];
    own:.qpipe.job.vol_measure.last_as_of;
    .qetl.job.stream.reset `vol_measure;
    .qunit.assertTrue[null other;"the trades job's row leaves the grid point unspent"];
    .qunit.assertEquals[own;at;"its own row spends it"]};

/ A snapshot is write-once, so a fit is read from the store once, not per value published (hunt 1220 bars #4).
.qt.qpipe.job.vol_measure.test_a_fit_is_read_from_the_store_once:{[t]
    id:.qt.qpipe.job.vol_measure.store_fit[`X;`LP_A;`garch;2026.09.17D00:00;`omega`alpha`beta!(1e-6;0.05;0.9)];
    first_read:.qpipe.transform.vol_measure.fitted_of id;
    saved:.qetl.snapshot.content_of;
    .qetl.snapshot.content_of:{[id] '"read the store again"};
    r:@[{(1b;.qpipe.transform.vol_measure.fitted_of x)};id;{(0b;x)}];
    .qetl.snapshot.content_of:saved;
    .qunit.assertEquals[r;(1b;first_read);"the second read is the first one's fit, without the store"]};
