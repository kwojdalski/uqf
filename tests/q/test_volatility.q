// test_volatility.q - tests for src/market_data/volatility.q: the registry, the dispatcher and the shared
// building blocks every volatility measure uses (#3064). The measures' own values are in
// test_volatility_realised.q, test_volatility_range.q and test_volatility_ticks.q.

/ A book window of mids one second apart from 10:00:00.
.qt.qf.mkt.volatility.book:{[mids]
    ([] time:2026.09.17D10:00:00.000000000+1000000000*til count mids; mid:`float$mids)}

/ A richer window every measure can run on: 40 books a second apart, the mid walking 100, 100.25, 100.5, 100.25, ...
.qt.qf.mkt.volatility.rich_book:{[]
    steps:0 1 2 1 0 -1 0 1 3 2;
    .qt.qf.mkt.volatility.book 100f+0.25f*(40#steps)}

/ Trades a second apart.
.qt.qf.mkt.volatility.rich_trades:{[]
    px:100f+0.25f*40#0 1 2 1 0 -1 0 1 3 2;
    ([] time:2026.09.17D10:00:00.000000000+1000000000*til 40; price:px; size:40#1f; side:40#1 -1)}

/ Bars a minute apart.
.qt.qf.mkt.volatility.rich_bars:{[]
    ([] bar_start:2026.09.17D10:00:00.000000000+60000000000*til 4;
        open:100 100.5 101.5 101f; high:101 102 102.5 102f; low:99 100 100.8 100.2; close:100.5 101 102 101.4)}

/ The window and params that make a measure run on its input, by name.
/ The fixtures of the measures whose input this file does not build (a ladder book, venues): every suite namespace
/ .qt.qf.mkt.volatility_<group> may hold a function `fixtures`, [] -> a dictionary name -> (window;params).
.qt.qf.mkt.volatility.extra_fixtures:{[]
    ks:key `.qt.qf.mkt;
    owners:ks where (string each ks) like "volatility_*";
    has:owners where {`fixtures in key `$".qt.qf.mkt.",string x} each owners;
    {x,(value `$".qt.qf.mkt.",string[y],".fixtures")[]}/[()!();has]}

.qt.qf.mkt.volatility.fixture:{[name]
    extra:.qt.qf.mkt.volatility.extra_fixtures[];
    if[name in key extra; :extra name];
    row:.qf.mkt.vol_measures name;
    w:$[`bars=row`input; .qt.qf.mkt.volatility.rich_bars[]; `trade=row`input; .qt.qf.mkt.volatility.rich_trades[]; .qt.qf.mkt.volatility.rich_book[]];
    p:$[name=`tick_move; enlist[`tick]!enlist 0.25; name=`volume_rv; enlist[`bucket]!enlist 2f; (::)];
    (w;p)}

/ ---- the registry ----

.qt.qf.mkt.volatility.test_the_registry_holds_the_declared_columns_and_measures_1_to_27:{[t]
    .qunit.assertEquals[cols .qf.mkt.vol_measures;`name`input`needs`defaults`min_obs`unit`kind`fn`fit;"the declared columns"];
    want:`rv`signature`bipower`minrv`medrv`jump`semivar_up`semivar_down`kernel`tsrv`preavg`quarticity`tick_rv`volume_rv,
         `parkinson`garman_klass`rogers_satchell`yang_zhang`atr`hl_range_bps,
         `tick_balance`tick_reversal`tick_intensity`tick_move`tick_levels`tick_run`trade_rate;
    .qunit.assertEquals[27;count want;"the list names 27 measures"];
    .qunit.assertEquals[`symbol$();want except (key .qf.mkt.vol_measures)`name;"every one of measures 1-27 (later files register more)"]};

.qt.qf.mkt.volatility.test_every_registry_row_is_consistent:{[t]
    names:(key .qf.mkt.vol_measures)`name;
    problems:names!.qf.mkt.vol_problems each names;
    .qunit.assertEquals[where 0<count each problems;`symbol$();"no row has a missing fn, a need outside the vocabulary, a bad unit/input or a fit/kind disagreement"];
    reg:0!.qf.mkt.vol_measures;
    fns:reg`fn;
    .qunit.assertEquals[fns;`$".qf.mkt.vol_",/:string names;"the fn of a measure is .qf.mkt.vol_<name>"];
    .qunit.assertTrue[all (reg`unit) in .qf.mkt.vol_units;"every unit is allowed"];
    .qunit.assertTrue[all (reg`min_obs)>=1;"every minimum is at least one row"];
    .qunit.assertTrue[all {(11h=type key x) or 0=count x} each reg`defaults;"every defaults dictionary is keyed by symbols"]};

.qt.qf.mkt.volatility.test_every_measure_returns_one_float_through_the_dispatcher_and_directly:{[t]
    names:(key .qf.mkt.vol_measures)`name;
    fx:.qt.qf.mkt.volatility.fixture each names;
    via:{[n;f] .qf.mkt.vol_measure[n;f 0;f 1]}'[names;fx];
    direct:{[n;f] value[(.qf.mkt.vol_measures n)`fn][f 0;f 1]}'[names;fx];
    .qunit.assertEquals[distinct type each via;enlist -9h;"one float atom each, through the dispatcher"];
    .qunit.assertEquals[via;direct;"the dispatcher and a direct call agree"];
    .qunit.assertEquals[names where null via;`symbol$();"none is null on a window that supports it"]};

.qt.qf.mkt.volatility.test_below_min_obs_every_measure_is_null:{[t]
    names:(key .qf.mkt.vol_measures)`name;
    short:{[n]
        f:.qt.qf.mkt.volatility.fixture n;
        k:((.qf.mkt.vol_measures n)`min_obs)-1;
        .qf.mkt.vol_measure[n;k#f 0;f 1]} each names;
    .qunit.assertEquals[where not null short;`long$();"every measure is null one row below its declared minimum"]};

.qt.qf.mkt.volatility.test_a_measure_with_a_fit_is_accepted_by_the_registry_shape:{[t]
    saved:.qf.mkt.vol_measures;
    spec:`name`input`needs`defaults`min_obs`unit`kind`fit!(`model_eg;`book;`time`mid;enlist[`omega]!enlist 0.1;30;`var;`model;`.qf.mkt.vol_eg_fit);
    r:@[{[s] .qf.mkt.vol_register s};spec;{(`error;x)}];
    row:.qf.mkt.vol_measures`model_eg;
    `.qf.mkt.vol_measures set saved;
    .qunit.assertEquals[r;`model_eg;"a model with a fit registers"];
    .qunit.assertEquals[row`fit;`.qf.mkt.vol_eg_fit;"the fit is held in the row"];
    .qunit.assertEquals[row`kind;`model;"as a model"];
    .qunit.assertFalse[`model_eg in (key .qf.mkt.vol_measures)`name;"and the registry is restored"]};

.qt.qf.mkt.volatility.test_the_registry_refuses_a_row_of_the_wrong_shape:{[t]
    / each case is the one valid spec with one field replaced; the argument is the (field; value) pair
    bad:{[kv]
        ok:`name`input`needs`defaults`min_obs`unit`kind!(`shape_eg;`book;`time`mid;()!();1;`vol;`estimator);
        .qf.mkt.vol_register ok,enlist[kv 0]!enlist kv 1};
    .qunit.assertThrows[bad;(`input;`tape);"vol_register: shape_eg: input must be one of*";"an unknown input"];
    .qunit.assertThrows[bad;(`kind;`oracle);"vol_register: shape_eg: kind must be one of*";"an unknown kind"];
    .qunit.assertThrows[bad;(`unit;`pips);"vol_register: shape_eg: unit must be one of*";"an unknown unit"];
    .qunit.assertThrows[bad;(`needs;`time`mid`vwap);"vol_register: shape_eg: needs outside the vocabulary: vwap";"a column outside the vocabulary"];
    .qunit.assertThrows[bad;(`kind;`model);"vol_register: shape_eg: a model needs a fit function";"a model without a fit"];
    .qunit.assertThrows[bad;(`fit;`.qf.mkt.vol_eg_fit);"vol_register: shape_eg: only a model has a fit function";"a fit on an estimator"];
    .qunit.assertThrows[bad;(`min_obs;-1);"vol_register: shape_eg: min_obs must be a non-negative long";"a negative minimum"];
    .qunit.assertThrows[bad;(`defaults;`a`b);"vol_register: shape_eg: defaults must be a dictionary";"defaults that are not a dictionary"];
    .qunit.assertThrows[{.qf.mkt.vol_register enlist[`name]!enlist `x};();"vol_register: spec lacks*";"a spec with fields missing"];
    .qunit.assertFalse[`shape_eg in (key .qf.mkt.vol_measures)`name;"nothing refused was added"]};

/ ---- the dispatcher ----

.qt.qf.mkt.volatility.test_the_dispatcher_refuses_an_unknown_measure_by_name:{[t]
    .qunit.assertThrows[{.qf.mkt.vol_measure[`nope;.qt.qf.mkt.volatility.book 100 101f;::]};();"vol_measure: unknown measure `nope*";"an unknown measure"]};

.qt.qf.mkt.volatility.test_the_dispatcher_refuses_a_window_lacking_a_column_by_name:{[t]
    .qunit.assertThrows[{.qf.mkt.vol_measure[`rv;([] time:enlist 2026.09.17D10:00:00.000000000);::]};();"vol_rv: w is missing required column(s) mid";"no mid"];
    .qunit.assertThrows[{.qf.mkt.vol_measure[`parkinson;.qt.qf.mkt.volatility.book 100 101f;::]};();"vol_parkinson: w is missing required column(s) bar_start, open, high, low, close";"a book where bars are needed"];
    .qunit.assertThrows[{.qf.mkt.vol_measure[`volume_rv;.qt.qf.mkt.volatility.book 100 101f;::]};();"vol_volume_rv: w is missing required column(s) price, size";"a book where trades are needed"];
    .qunit.assertThrows[{.qf.mkt.vol_measure[`rv;1 2 3;::]};();"vol_rv: w must be a table";"not a table"]};

.qt.qf.mkt.volatility.test_the_dispatcher_refuses_an_unknown_or_ill_typed_param_by_name:{[t]
    w:.qt.qf.mkt.volatility.book 100 101 100f;
    .qunit.assertThrows[{[w] .qf.mkt.vol_measure[`rv;w;enlist[`stepp]!enlist 0D00:00:01]};w;"vol_rv: unknown option(s) stepp*";"a misspelt param"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_measure[`rv;w;enlist[`step]!enlist 1f]};w;"vol_rv: param step has the wrong type*";"a step that is not a timespan"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_measure[`kernel;w;enlist[`bandwidth]!enlist 0D00:00:01]};w;"vol_kernel: param bandwidth has the wrong type*";"a bandwidth that is not a number"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_measure[`rv;w;5]};w;"vol_rv: opts must be (::) for the defaults, or a dictionary of*";"params that are not a dictionary"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_rv[w;enlist[`bandwidth]!enlist 3]};w;"vol_rv: unknown option(s) bandwidth*";"a direct call is held to it too"]};

.qt.qf.mkt.volatility.test_defaults_are_laid_under_the_callers_params_and_any_numeric_fits_a_numeric_default:{[t]
    w:.qt.qf.mkt.volatility.book 100 101 100 101 100f;
    .qt.support.assertApprox[enlist .qf.mkt.vol_measure[`rv;w;::];enlist .qf.mkt.vol_measure[`rv;w;()!()];1e-15;"(::) and an empty dictionary are the defaults"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_measure[`kernel;w;enlist[`bandwidth]!enlist 1i];enlist .qf.mkt.vol_measure[`kernel;w;enlist[`bandwidth]!enlist 1];1e-15;"an int is a long's equal"];
    .qunit.assertTrue[null .qf.mkt.vol_measure[`rv;w;enlist[`step]!enlist 0D00:01];"a step of a minute leaves one grid instant: nothing to measure, null"]};

/ ---- vol_annualise ----

.qt.qf.mkt.volatility.test_annualise_scales_a_window_vol_by_the_root_of_the_windows_in_a_year:{[t]
    / 15 minutes in a 365 day year: 365*24*4 = 35040 windows, sqrt 35040 = 187.1898..., times 0.001
    .qt.support.assertApprox[enlist .qf.mkt.vol_annualise[0.001;0D00:15;365D];enlist 0.001*sqrt 35040f;1e-12;"x*sqrt(year/window)"];
    .qt.support.assertApprox[.qf.mkt.vol_annualise[0.001 0.002;0D00:15;365D];0.001 0.002*sqrt 35040f;1e-12;"a vector"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_annualise[1f;365D;365D];enlist 1f;1e-15;"a window of a year is a year"];
    .qunit.assertThrows[{.qf.mkt.vol_annualise[1f;0D;365D]};();"vol_annualise: window and year must be positive timespans";"a zero window"]};


/ vol_returns and vol_grid never checked order or nulls: an unsorted or null-time window read as no returns at all.
/ A keyed window, vol_bars and vol_book were a bare 'type.
.qt.qf.mkt.volatility.test_the_public_helpers_refuse_an_unordered_null_or_keyed_window:{[t]
    p:enlist[`step]!enlist 0D00:00:01;
    .qunit.assertThrows[{[p] .qf.mkt.vol_returns[([] time:2026.09.17D10:00:02 2026.09.17D10:00:00;mid:100 101f);p]};p;"vol_returns: column time must be ascending*";"unsorted"];
    .qunit.assertThrows[{[p] .qf.mkt.vol_returns[([] time:2026.09.17D10:00:00 2026.09.17D10:00:02,0Np;mid:100 101 150f);p]};p;"vol_returns: column time must not hold a null*";"a null time"];
    k:`time xkey ([] time:2026.09.17D10:00:00 2026.09.17D10:00:02;mid:100 101f);
    .qunit.assertThrows[{[a] .qf.mkt.vol_returns[a 0;a 1]};(k;p);"vol_returns: w must be an unkeyed table, not a keyed one (0! w)";"keyed returns"];
    .qunit.assertThrows[{[k] .qf.mkt.vol_grid[k;0D00:00:01]};k;"vol_grid: w must be an unkeyed table*";"keyed grid"];
    .qunit.assertThrows[{[k] .qf.mkt.vol_bars[k;0D00:01]};k;"vol_bars: w must be an unkeyed table*";"keyed bars"];
    .qunit.assertThrows[{[k] .qf.mkt.vol_book[k;`t]};`t xkey ([] t:enlist 2026.09.17D10:00:00; bid_prices:enlist 1.1 1.09; bid_sizes:enlist 2e6 1e6; ask_prices:enlist 1.2 1.21; ask_sizes:enlist 3e6 1e6);"vol_book: x must be an unkeyed table*";"keyed book"]};
/ ---- vol_grid ----

/ A 0Wp or -0Wp instant built a grid of about 1e10 points, and the call never returned on either engine.
.qt.qf.mkt.volatility.test_a_grid_over_an_infinite_instant_is_refused:{[t]
    w:([] time:2026.09.17D10:00:01.000000000,0Wp;mid:100 101f);
    .qunit.assertThrows[{[w] .qf.mkt.vol_grid[w;0D00:00:01]};w;"vol_grid: column time must not hold an infinite instant*";"a window ending at 0Wp"];
    / the measures' own window check reads the same row (a 0Wp row built a ~1e13 grid before it was refused)
    .qunit.assertThrows[{[w] .qf.mkt.vol_ewma[w;enlist[`halflife]!enlist 1f]};w;"vol_ewma: column time must not hold an infinite instant*";"a measure"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_grid_span[w;-0Wp;0Np;0D00:00:01]};([] time:2026.09.17D10:00:01 2026.09.17D10:00:03;mid:100 101f);"vol_grid: the grid's first and last instant must be finite*";"a start of -0Wp"]};

.qt.qf.mkt.volatility.test_the_grid_is_the_as_of_mid_and_null_before_the_first_book:{[t]
    / books at 10:00:01 (100) and 10:00:03 (101); the grid from 10:00:00 to 10:00:04 on 1s reads null 100 100 101 101
    w:([] time:2026.09.17D10:00:01.000000000 2026.09.17D10:00:03.000000000;mid:100 101f);
    g:.qf.mkt.vol_grid_span[w;2026.09.17D10:00:00.000000000;2026.09.17D10:00:04.000000000;0D00:00:01];
    .qunit.assertEquals[g`mid;0n 100 100 101 101f;"the book in force at each instant"];
    .qunit.assertEquals[count .qf.mkt.vol_grid[w;0D00:00:01];3;"by default the grid spans the window's own first and last book"];
    .qunit.assertEquals[(.qf.mkt.vol_grid[w;0D00:00:01])`mid;100 100 101f;"the grid of the window itself"];
    .qunit.assertEquals[count .qf.mkt.vol_grid[0#w;0D00:00:01];0;"an empty window has an empty grid"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_grid[w;0D]};w;"vol_grid: param step must be a positive timespan";"a zero step"]};

/ ---- vol_returns ----

/ #3401 PEACHQ3-5: PeachQ's deltas of an empty float vector is (), so a window
/ with no usable price gave an untyped list where a float vector is documented.
.qt.qf.mkt.volatility.test_vol_returns_with_no_usable_price_is_a_typed_empty_float_vector:{[t]
    w:([] time:2026.09.17D10:00:00 2026.09.17D10:00:01; mid:0n 0n);
    .qunit.assertEquals[.qf.mkt.vol_returns[w;::];`float$();"the calendar clock"];
    .qunit.assertEquals[.qf.mkt.vol_returns[w;enlist[`clock]!enlist `tick];`float$();"the tick clock"];
    tr:.qf.mkt.vol_timed_returns[w;.qf.util.resolve_opts[`vol_returns;::;.qf.mkt.vol_clock_defaults]];
    .qunit.assertEquals[exec t from meta tr;"pf";"the timed returns keep a float r"]};

.qt.qf.mkt.volatility.test_calendar_returns_are_log_returns_between_the_grids_instants_that_have_a_mid:{[t]
    / ported from the realised_vol tests (#3051): mids 100 from 09:59:50, 101 from 10:00:10, 100.5 from 10:00:20; the window
    / 10:00:00 to 10:00:30 on a 5s grid reads 100 100 101 101 100.5 100.5 100.5, with two moves
    w:([] time:2026.09.17D09:59:50.000000000 2026.09.17D10:00:10.000000000 2026.09.17D10:00:20.000000000;mid:100 101 100.5);
    p:`step`start`end!(0D00:00:05;2026.09.17D10:00:00.000000000;2026.09.17D10:00:30.000000000);
    r:.qf.mkt.vol_returns[w;p];
    .qt.support.assertApprox[r;(0f;log 101%100;0f;log 100.5%101;0f;0f);1e-15;"six returns, two of them moves"];
    / a null or non-positive mid is left out and the return spans it: grid 100 null 101 101
    w2:([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:01.000000000 2026.09.17D10:00:02.000000000;mid:100 0n 101f);
    .qt.support.assertApprox[.qf.mkt.vol_returns[w2;`step`end!(0D00:00:01;2026.09.17D10:00:03.000000000)];(log 101%100),0f;1e-15;"the return spans the instant without a mid"];
    .qunit.assertEquals[count .qf.mkt.vol_returns[0#w;(::)];0;"no book, no return"]};

.qt.qf.mkt.volatility.test_a_grid_never_reads_a_book_after_its_end:{[t]
    w:([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:10.000000000 2026.09.17D10:00:40.000000000;mid:100 100 500f);
    p:`step`end!(0D00:00:01;2026.09.17D10:00:30.000000000);
    .qunit.assertEquals[sum abs .qf.mkt.vol_returns[w;p];0f;"the 500 at 10:00:40 is after the grid"];
    .qunit.assertEquals[.qf.mkt.vol_returns[w;p];.qf.mkt.vol_returns[2#w;p];"the same answer without the later book"]};

.qt.qf.mkt.volatility.test_tick_returns_sample_every_nth_row_and_skip_a_bad_price:{[t]
    / rows at irregular times with mids 100 101 0n 102 103: the null is dropped, leaving 100 101 102 103
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*0 5 6 20 21;mid:100 101 0n 102 103f);
    .qt.support.assertApprox[.qf.mkt.vol_returns[w;enlist[`clock]!enlist `tick];log 101 102 103f%100 101 102f;1e-15;"every row"];
    .qt.support.assertApprox[.qf.mkt.vol_returns[w;`clock`every!(`tick;2)];enlist log 102%100;1e-15;"every second row: 100, 102"];
    .qt.support.assertApprox[.qf.mkt.vol_returns[w;`clock`start`end!(`tick;2026.09.17D10:00:05.000000000;2026.09.17D10:00:20.000000000)];enlist log 102%101;1e-15;"only the rows inside [start, end]"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_returns[w;`clock`every!(`tick;0)]};w;"vol_returns: param every must be a whole number, at least 1";"every of zero"]};

.qt.qf.mkt.volatility.test_volume_returns_sample_the_price_where_each_complete_bucket_closes:{[t]
    / sizes 1 1 3 1 1 against a bucket of 2: running size 1 2 5 6 7; buckets close at 2 (row 1, price 101), 4 and 6 (first
    / rows with size >= 4 and >= 6: rows 2 and 3, prices 100 and 102); the 7th unit is a partial bucket and is dropped;
    / the first trade, 100, opens the first bucket, so three buckets are three returns (#3388)
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 5;price:100 101 100 102 103f;size:1 1 3 1 1f);
    .qt.support.assertApprox[.qf.mkt.vol_returns[w;`clock`bucket!(`volume;2f)];log 101 100 102f%100 101 100f;1e-15;"opens at 100, closes at rows 1, 2 and 3: 101 100 102"];
    .qunit.assertEquals[count .qf.mkt.vol_returns[w;`clock`bucket!(`volume;100f)];0;"no complete bucket, no return"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_returns[w;`clock`bucket!(`volume;-1f)]};w;"vol_returns: param bucket must be a positive number*";"a negative bucket"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_returns[w;enlist[`clock]!enlist `volume]};w;"vol_returns: param bucket must be a positive number*";"a null bucket"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_returns[w;enlist[`clock]!enlist `lunar]};w;"vol_returns: param clock must be one of calendar, tick, volume";"an unknown clock"]};

/ ---- vol_bars ----

.qt.qf.mkt.volatility.test_bars_are_the_open_high_low_close_of_each_width:{[t]
    / mids 100, 101, 99 inside the first minute and 100.5 inside the second: bar 1 = O100 H101 L99 C99; bar 2 opens on
    / the 99 in force at 10:01 (#3340), so O99 H100.5 L99 C100.5
    w:([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:20.000000000 2026.09.17D10:00:40.000000000 2026.09.17D10:01:10.000000000;mid:100 101 99 100.5);
    b:.qf.mkt.vol_bars[w;0D00:01];
    .qunit.assertEquals[cols b;`bar_start`open`high`low`close;"the bars' columns"];
    .qunit.assertEquals[b`bar_start;2026.09.17D10:00:00.000000000 2026.09.17D10:01:00.000000000;"starts on the width"];
    .qunit.assertEquals[(b`open;b`high;b`low;b`close);(100 99f;101 100.5;99 99f;99 100.5);"O H L C"];
    .qunit.assertEquals[count .qf.mkt.vol_bars[([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:05:00.000000000;price:100 101f);0D00:01];2;"trades are barred by their price, an empty minute makes no bar"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_bars[w;0D]};w;"vol_bars: param width must be a positive timespan";"a zero width"]};

/ ---- the contract every measure obeys: every param is checked before the null, and a refusal names the measure ----

/ The (measure; param; invalid value) triples of the registry: every positive number or timespan default, once at zero
/ and once negative. Read from the registry, so a measure added tomorrow is held to the contract without a new line here.
.qt.qf.mkt.volatility.bad_param_cases:{[]
    one:{[name]
        d:(.qf.mkt.vol_measures name)`defaults;
        positive:{[v] $[(type v) in -5 -6 -7 -8 -9h; v>0f; (type v)=-16h; v>0D; 0b]} each value d;
        ks:(key d) where positive;
        raze {[name;d;k] ((name;k;0*d k);(name;k;neg d k))}[name;d] each ks};
    raze one each (key .qf.mkt.vol_measures)`name}

/ The window of a measure's fixture with no rows: shorter than every min_obs, with every column of the right type.
.qt.qf.mkt.volatility.short_window:{[name] 0#(.qt.qf.mkt.volatility.fixture name) 0}

/ The fixture's params with one more laid over them.
.qt.qf.mkt.volatility.params_with:{[name;k;v]
    base:(.qt.qf.mkt.volatility.fixture name) 1;
    $[99h=type base; base; ()!()],enlist[k]!enlist v}

.qt.qf.mkt.volatility.test_a_nonpositive_param_throws_by_measure_name_even_on_a_window_too_short_for_the_null:{[t]
    cases:.qt.qf.mkt.volatility.bad_param_cases[];
    .qunit.assertTrue[(count cases)>=70;"the registry holds enough positive defaults for the test to mean something"];
    {[c]
        name:c 0;
        w:.qt.qf.mkt.volatility.short_window name;
        p:.qt.qf.mkt.volatility.params_with[name;c 1;c 2];
        .qunit.assertTrue[(count w)<(.qf.mkt.vol_measures name)`min_obs;string[name]," is called on a window below its min_obs"];
        .qunit.assertThrows[{[a] .qf.mkt.vol_measure[a 0;a 1;a 2]};(name;w;p);"vol_",string[name],": param ",string[c 1]," *";string[name]," param ",string[c 1]," = ",.Q.s1 c 2]} each cases};

.qt.qf.mkt.volatility.test_the_clock_params_are_checked_by_the_measure_that_reads_them:{[t]
    w:.qt.qf.mkt.volatility.short_window `tick_rv;
    .qunit.assertThrows[{[w] .qf.mkt.vol_tick_rv[w;enlist[`every]!enlist 0]};w;"vol_tick_rv: param every must be a whole number, at least 1";"tick clock, short window"];
    v:.qt.qf.mkt.volatility.short_window `volume_rv;
    .qunit.assertThrows[{[w] .qf.mkt.vol_volume_rv[w;::]};v;"vol_volume_rv: param bucket must be a positive number (a null is refused)";"the volume clock's null bucket, short window"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_volume_rv[w;enlist[`bucket]!enlist -1f]};v;"vol_volume_rv: param bucket must be a positive number*";"a negative bucket, short window"];
    b:.qt.qf.mkt.volatility.short_window `rv;
    .qunit.assertThrows[{[w] .qf.mkt.vol_rv[w;enlist[`step]!enlist 0D]};b;"vol_rv: param step must be a positive timespan";"calendar step, short window"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_medrv[w;enlist[`step]!enlist -0D00:00:01]};b;"vol_medrv: param step must be a positive timespan";"named after medrv, not vol_grid"];
    .qunit.assertEquals[.qf.mkt.vol_clock_params[`rv;enlist[`step]!enlist 0D00:00:01;`calendar];(::);"a valid clock is accepted"]};

.qt.qf.mkt.volatility.test_finish_returns_one_float_atom_and_refuses_anything_else:{[t]
    .qunit.assertEquals[.qf.mkt.vol_finish[`m;3];3f;"a long is cast to float"];
    .qunit.assertEquals[type .qf.mkt.vol_finish[`m;0n];-9h;"a null stays a float atom"];
    .qunit.assertThrows[{.qf.mkt.vol_finish[`m;1 2f]};();"vol_m: returned a non-atom or non-numeric value - a measure returns one float";"a list"];
    .qunit.assertThrows[{.qf.mkt.vol_finish[`m;`a]};();"vol_m: returned a non-atom or non-numeric value*";"a symbol"];
    .qunit.assertThrows[{.qf.mkt.vol_finish[`m;()]};();"vol_m: returned a non-atom or non-numeric value*";"an empty list"]};

.qt.qf.mkt.volatility.test_vol_problems_checks_the_kind_against_the_allowed_kinds:{[t]
    old:(enlist[`name]!enlist `rv),.qf.mkt.vol_measures`rv;
    `.qf.mkt.vol_measures upsert enlist @[old;`kind;:;`oracle];
    found:.qf.mkt.vol_problems `rv;
    `.qf.mkt.vol_measures upsert enlist old;
    .qunit.assertEquals[found;enlist "kind not allowed";"an unknown kind is a problem"];
    .qunit.assertEquals[.qf.mkt.vol_problems `rv;();"and the registry is restored"]};

.qt.qf.mkt.volatility.test_a_window_out_of_time_order_or_with_a_null_time_is_refused:{[t]
    / #3265: an unsorted window gave a plausible wrong volatility (the grid reads by bin, the tick clock by row), and one null time
    / nulled the measure. Both are structural mistakes, refused by the measure's name.
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 6; mid:100 101 100.5 102 101 101.5);
    u:w 0 3 1 4 2 5;
    .qunit.assertThrows[{[w] .qf.mkt.vol_rv[w;::]};u;"vol_rv: column time must be ascending - a window is ordered by time";"rv"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_tick_balance[w;::]};u;"vol_tick_balance: column time must be ascending*";"tick_balance"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_rv[w;::]};update time:0Np from w where i=0;"vol_rv: column time must not hold a null*";"a null time"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_garch_fit[w;::]};u;"vol_garch_fit: column time must be ascending*";"a fit names itself"];
    .qunit.assertTrue[not null .qf.mkt.vol_rv[w;::];"the sorted window measures"];
    / a cross window interleaves its series: the order that matters is within each venue
    x:([] time:4#2026.09.17D10:00:00.000000000+1000000000*0 1; mid:99 99 101 101f; venue:`A`A`B`B);
    .qunit.assertTrue[not null .qf.mkt.vol_venue_dispersion[x;::];"times 0 1 0 1, ascending within each venue"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_venue_dispersion[w;::]};x 1 0 2 3;"vol_venue_dispersion: column time must be ascending within each venue*";"one venue backwards"]};

.qt.qf.mkt.volatility.test_vol_annualise_refuses_a_window_or_year_that_is_not_a_timespan:{[t]
    / #3265: a minute (00:15) or a long compared with 0D, passed, and was read as nanoseconds - 245000 times the factor.
    .qunit.assertThrows[{[x] .qf.mkt.vol_annualise[0.001;x;365D]};00:15;"vol_annualise: window and year must be positive timespans";"a minute window"];
    .qunit.assertThrows[{[x] .qf.mkt.vol_annualise[0.001;x;365D]};15;"vol_annualise: window and year must be positive timespans";"a long window"];
    .qunit.assertThrows[{[x] .qf.mkt.vol_annualise[0.001;0D00:15;x]};365;"vol_annualise: window and year must be positive timespans";"a long year"];
    .qunit.assertThrows[{[x] .qf.mkt.vol_annualise[0.001;x;365D]};0Wn;"vol_annualise: window and year must be positive timespans";"an infinite window scaled to nothing"];
    .qunit.assertThrows[{[x] .qf.mkt.vol_measure[`rv;([] time:2026.09.17D10:00:00.000000000+0D00:00:01*til 5;mid:100 101 100 101 100f);enlist[`step]!enlist x]};0Wn;"vol_rv: param step must be finite";"an infinite step is refused by name"];
    .qt.support.assertApprox[.qf.mkt.vol_annualise[0.001;0D00:15;365D];0.1871897;1e-6;"a timespan pair as before"]};

.qt.qf.mkt.volatility.test_the_volume_clock_counts_a_bucket_float_rounding_would_drop:{[t]
    / #3265: six trades of 0.1 sum to 0.5999999999999999, which a plain floor read as five buckets of 0.1 - one return fewer than six
    / trades of 1 in buckets of 1. microstructure_tape.q's rule, with its slack, counts six.
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 6; price:100 101 100 101 100 101f; size:6#0.1);
    r:.qf.mkt.vol_returns[w;`clock`bucket!(`volume;0.1)];
    .qunit.assertEquals[count r;6;"six buckets, six returns - the first trade opens the first (#3388)"];
    .qunit.assertEquals[r;.qf.mkt.vol_returns[update size:1f from w;`clock`bucket!(`volume;1f)];"the same returns as the scaled tape"]};

.qt.qf.mkt.volatility.test_vol_is_price_is_the_one_price_rule:{[t]
    / #3265: the rule was written out in six places; null, zero, negative and infinite are not prices.
    .qunit.assertEquals[.qf.mkt.vol_is_price 100 0 0n 0w -1 1.1;100001b;"only the finite positive values"];
    .qunit.assertEquals[.qf.mkt.vol_is_price 100 0 5;101b;"a long vector too"]};

.qt.qf.mkt.volatility.test_a_window_with_its_bounds_the_wrong_way_round_or_keyed_is_refused_by_name:{[t]
    t0:2026.09.17D10:00:00.000000000;
    w:([] time:t0+0D00:00:01*til 20; mid:100+0.01*sums 20#1 -1 1);
    .qunit.assertThrows[{[w] .qf.mkt.vol_rv[w;`start`end!(2026.09.17D10:00:10.000000000;2026.09.17D10:00:05.000000000)]};w;"vol_rv: param end must not be before start";"end before start is a refusal, not a null"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_rv[`time xkey w;::]};w;"vol_rv: w must be an unkeyed table, not a keyed one (0! w)";"a keyed window"];
    .qunit.assertTrue[0.<.qf.mkt.vol_rv[w;`start`end!(t0;t0+0D00:00:19)];"ordered bounds still measure"]};
