/ volatility.q - the API every volatility measure obeys: the registry, the dispatcher and the shared
/ building blocks (.qf.mkt, #3064). The measures themselves are volatility_realised.q (realised
/ variance family), volatility_range.q (range estimators over bars), volatility_ticks.q (tick proxies),
/ volatility_micro.q (microstructure), volatility_cross.q (cross-venue and cross-series) and volatility_tails.q (tail and regime).
/ .
/ ONE CONTRACT. Every measure is .qf.mkt.vol_<name>[w;p], and
/ .
/   w  one instrument's window: a table ordered by time, holding only the standard column vocabulary
/      (.qf.mkt.vol_columns): book `time mid bid ask bid_size ask_size` (+ the four depth ladders),
/      trades `time price size side`, bars `bar_start open high low close` (built by vol_bars), and
/      `venue` for a cross-venue measure. A measure reads the columns its registry row `needs` and no others.
/   p  a parameter dictionary, or (::). The measure's declared defaults are laid under it, and a key the
/      measure does not declare is refused by name (.qf.util.resolve_opts).
/   returns ONE FLOAT, in the unit its registry row declares; null when the window cannot support it - fewer
/      rows than the row's min_obs, a derived series too short for the formula, an all-null price column.
/ .
/ A STRUCTURAL mistake is never a null: a window that lacks a needed column, a param of the wrong type, an unknown
/ name, a value out of range or a label the window does not hold throws, so a malformed call cannot pass for
/ "no data yet", whatever the window's length.
/ .
/ THE CHECK ORDER, the same in every measure and in the benchmark family (execution/benchmarks.q): (1) the window and
/ the param names and types (vol_params); (2) the value of EVERY param - its range, its closed list, the labels it
/ names in the window (.qf.util's param_positive, param_span, param_at_least, param_whole, param_choice, shared with the
/ benchmarks, and the clock's vol_clock_params);
/ (3) only then the null for a window that is too short or a series too thin, and the computation; (4) the result
/ through vol_finish, which refuses anything but one atom and casts it to float. Every refusal of a param reads
/ `vol_<measure>: param <k> <what is wrong>`, named after the measure the caller called, never a helper. A fitted
/ model's fit function is named the same way (`vol_<model>_fit: param ...`).
/ .
/ UNITS, one convention (.qf.mkt.vol_units): returns are LOG returns; `var` is a variance of the window, not
/ annualised; `vol` is the square root of the window variance (the same scale as vol_rv, so estimators of
/ one quantity compare directly); `var2` a quarticity (a variance's square); `ret` a log return or range;
/ `size2` a size squared (the OFI variance); `impact` a log return per unit of size (Kyle's lambda, Amihud);
/ `bps`, `ratio`, `count`, `ticks`, `rate_per_s` as named. Annualising is vol_annualise, never inside a measure.
/ .
/ THE REGISTRY, .qf.mkt.vol_measures, one row per measure: name, input (book/trade/bars/cross), needs (the
/ columns), defaults (the param dictionary), min_obs (the least rows of w), unit, kind (estimator/proxy/
/ model), fn (the function's name) and fit (null, except for a fitted model). .qf.mkt.vol_measure[name;w;p]
/ is the one dispatcher: the job, segmentation and a notebook call a measure through it. A fitted model has
/ a `fit` function, fit[history;p] -> a parameter dictionary, and its measure runs only the cheap recursion on
/ the parameters p carries; the registry holds the pair, and the shape is accepted today (kind `model).
/ .
/ THE SHARED BLOCKS, so two measures never sample differently: vol_grid (as-of mid on a regular grid),
/ vol_returns (log returns on the calendar grid, in tick time or in volume time per p), vol_bars (OHLC).

\d .

/ The column vocabulary a window may use and a registry row may need.
.qf.mkt.vol_columns:`time`mid`bid`ask`bid_size`ask_size`bid_prices`bid_sizes`ask_prices`ask_sizes`price`size`side`bar_start`open`high`low`close`venue

/ The allowed registry values: what a measure reads, what kind it is, the unit it returns.
.qf.mkt.vol_inputs:`book`trade`bars`cross
.qf.mkt.vol_kinds:`estimator`proxy`model
.qf.mkt.vol_units:`vol`var`var2`ret`bps`ratio`count`rate_per_s`ticks,
    `size2`impact  / volatility_micro.q: a size squared (OFI variance), a log return per unit of size (Kyle, Amihud)

/ The registry: one row per measure, keyed by name. Rows are added by vol_register, next to each measure.
.qf.mkt.vol_measures:([name:`symbol$()] input:`symbol$(); needs:(); defaults:(); min_obs:`long$(); unit:`symbol$(); kind:`symbol$(); fn:`symbol$(); fit:`symbol$())

/ Register a measure: refuse a row whose shape is wrong, then add it (replacing a row of the same name, so a
/ reload is idempotent). The shape is the whole of what the dispatcher, the job and the docs read.
/ @param spec a dictionary of name, input, needs, defaults, min_obs, unit, kind, and optionally fn (default `.qf.mkt.vol_<name>) and fit (default null; required for kind `model, refused otherwise)
/ @return the name
/ @throws error naming the field that is wrong
/ @eg .qf.mkt.vol_register enlist[`name]!enlist `x  -> throws
.qf.mkt.vol_register:{[spec]
    if[not 99h=type spec; '"vol_register: spec must be a dictionary"];
    absent:`name`input`needs`defaults`min_obs`unit`kind except key spec;
    if[count absent; '"vol_register: spec lacks ",", " sv string absent];
    name:spec`name;
    fn:$[`fn in key spec; spec`fn; `$".qf.mkt.vol_",string name];
    fit:$[`fit in key spec; spec`fit; `];
    needs:(),spec`needs;
    if[not -11h=type name; '"vol_register: name must be a symbol"];
    if[not (spec`input) in .qf.mkt.vol_inputs; '"vol_register: ",string[name],": input must be one of ",", " sv string .qf.mkt.vol_inputs];
    if[not (spec`kind) in .qf.mkt.vol_kinds; '"vol_register: ",string[name],": kind must be one of ",", " sv string .qf.mkt.vol_kinds];
    if[not (spec`unit) in .qf.mkt.vol_units; '"vol_register: ",string[name],": unit must be one of ",", " sv string .qf.mkt.vol_units];
    if[not all needs in .qf.mkt.vol_columns; '"vol_register: ",string[name],": needs outside the vocabulary: ",", " sv string needs except .qf.mkt.vol_columns];
    if[not 99h=type spec`defaults; '"vol_register: ",string[name],": defaults must be a dictionary"];
    if[not (11h=type key spec`defaults) or 0=count spec`defaults; '"vol_register: ",string[name],": defaults must be keyed by symbols"];
    if[not (-7h=type spec`min_obs) and (spec`min_obs)>=0; '"vol_register: ",string[name],": min_obs must be a non-negative long"];
    if[(`model=spec`kind) and null fit; '"vol_register: ",string[name],": a model needs a fit function"];
    if[(not `model=spec`kind) and not null fit; '"vol_register: ",string[name],": only a model has a fit function"];
    `.qf.mkt.vol_measures upsert (name;spec`input;needs;spec`defaults;spec`min_obs;spec`unit;spec`kind;fn;fit);
    name};

/ The registry row of a measure, as a dictionary.
/ @param fn_name the caller's name, for the message
/ @param name the measure, without the vol_ prefix
/ @return the row
/ @throws error when the measure is not registered
/ @eg .qf.mkt.vol_row[`vol_measure;`rv]`unit  -> `vol
.qf.mkt.vol_row:{[fn_name;name]
    registered:(key .qf.mkt.vol_measures)`name;
    if[not name in registered;
        '(string fn_name),": unknown measure `",string[name]," - registered: ",", " sv string registered];
    .qf.mkt.vol_measures name};

/ The start of every measure: refuse a bad window or params, and return the params with the declared defaults
/ laid under them. A param must have the type of its default (any numeric stands for a numeric default).
/ @param name the measure
/ @param w the window
/ @param p the params, or (::)
/ @return the merged params
/ @throws error naming the missing column, the unknown param, the param of the wrong type, or a time column that holds a null or runs backwards
/ @eg .qf.mkt.vol_params[`rv;([] time:enlist 2026.09.17D10:00:00;mid:enlist 100f);::]`step  -> 0D00:00:01.000000000
.qf.mkt.vol_params:{[name;w;p] .qf.mkt.vol_params_as["vol_",string name;name;w;p]};

/ vol_params under the label of the function the caller called, for a fit function that reads its model's row
/ (vol_kalman_fit reads vol_kalman's), so every refusal of a fit call names the fit.
/ @param label the called function's name, with the vol_ prefix
/ @param name the measure whose row is read
/ @param w the window
/ @param p the params, or (::)
/ @return the merged params
/ @throws error as vol_params
/ @private
.qf.mkt.vol_params_as:{[label;name;w;p]
    row:.qf.mkt.vol_row[`$label;name];
    if[not .Q.qt w; '(label,": w must be a table")];
    / a keyed table passes the check above, then fails every column read with a bare 'type
    if[99h=type w; '(label,": w must be an unkeyed table, not a keyed one (0! w)")];
    .qf.util.require_cols[`$label;`w;w;row`needs];
    if[any `time`bar_start in row`needs; .qf.mkt.vol_require_ordered[label;row`input;w]];
    / A max_age default is the one staleness policy, read now - not the value .qf.mkt.reference_max_age held when the measure registered (#3388)
    defaults:row`defaults;
    if[`max_age in key defaults; defaults[`max_age]:.qf.mkt.reference_max_age];
    merged:.qf.util.resolve_opts[`$label;p;defaults];
    given:$[(::)~p; `symbol$(); key p];
    if[0=count given; :merged];
    bad:given where not {[d;p;k] .qf.util.param_type_ok[d k;p k]}[row`defaults;p] each given;
    if[count bad; '(label,": param ",(", " sv string bad)," has the wrong type - it must have the type of its default")];
    / a window's bounds the wrong way round read as no data (null), where lob_params refuses them
    if[all `start`end in key merged; if[(not null merged`start) and (not null merged`end) and merged[`end]<merged`start; '(label,": param end must not be before start")]];
    merged};

/ Refuse a window whose time column holds a null or is not in time order (within each venue, for a cross window, whose
/ series are interleaved). Every measure reads its window as ordered by time - the grid by bin, the tick clock and the
/ bars by row - so an unsorted window gave a plausible wrong volatility and a null time nulled the measure (#3265). A
/ bars window is ordered by bar_start: Yang-Zhang and ATR read the previous close by row (#3401).
/ @param label the called function's name, with the vol_ prefix
/ @param input the measure's input, from its registry row
/ @param w the window
/ @return null
/ @throws error naming the measure when a time is null or infinite or the times run backwards
/ @private
.qf.mkt.vol_require_ordered:{[label;input;w]
    c:$[input=`bars; `bar_start; `time];
    t:w c;
    if[any null t; '(label,": column ",string[c]," must not hold a null - a window row has an instant")];
    / an infinite instant is no moment: it built a grid of ~1e13 points on the calendar clock
    if[any t in 0Wp,-0Wp; '(label,": column ",string[c]," must not hold an infinite instant - a window row has an instant")];
    ascending:{[t] all (1_ t)>=-1_ t};
    ok:$[input=`cross; all ascending each t group w`venue; ascending t];
    if[not ok; '(label,": column ",string[c]," must be ascending",$[input=`cross;" within each venue";""]," - a window is ordered by time")];
    };

/ Refuse a window the public helpers (vol_grid, vol_returns, vol_bars) read by time: not a table, a keyed one (a bare 'type
/ on every column read), or one vol_require_ordered refuses - a null time or an unsorted window gave no returns at all.
/ @param label the called function's name, with the vol_ prefix
/ @param w the window
/ @return null
/ @throws error naming label
/ @private
.qf.mkt.vol_require_window:{[label;w]
    if[not .Q.qt w; '(label,": w must be a table")];
    if[99h=type w; '(label,": w must be an unkeyed table, not a keyed one (0! w)")];
    .qf.util.require_cols[`$label;`w;w;enlist `time];
    .qf.mkt.vol_require_ordered[label;`window;w];
    };

/ The one param every return clock reads, checked: the calendar's step (a positive timespan), the tick clock's every
/ (a whole number, at least 1: a fraction was rounded, #3265), the volume clock's bucket (positive; a null is refused). Run by every measure right after vol_params, so a
/ bad clock param throws whatever the window's length.
/ @param name the measure, without the vol_ prefix (`returns when vol_returns is called directly)
/ @param q its merged params
/ @param clock calendar, tick or volume
/ @return null
/ @throws error naming the param that is wrong
/ @eg .qf.mkt.vol_clock_params[`rv;enlist[`step]!enlist 0D00:00:01;`calendar]
.qf.mkt.vol_clock_params:{[name;q;clock]
    if[clock=`calendar; .qf.util.param_span[`vol;name;q;`step]; :(::)];
    if[clock=`tick; .qf.util.param_whole[`vol;name;q;`every;1]; :(::)];
    .qf.util.param_positive[`vol;name;q;`bucket];
    };

/ The end of every measure: one float atom. A measure that returns anything else (a list, a table, a dictionary) is a
/ defect, refused here by name; any numeric atom is cast to float.
/ @param name the measure, without the vol_ prefix
/ @param v the measure's value
/ @return v as a float atom
/ @throws error when v is not an atom
/ @private
.qf.mkt.vol_finish:{[name;v]
    if[not (0>type v) and (abs type v) in 1 4 5 6 7 8 9h; '("vol_",string[name],": returned a non-atom or non-numeric value - a measure returns one float")];
    `float$v};

/ Is the window below the measure's minimum number of rows? Then the measure is null.
/ @param name the measure
/ @param w the window
/ @return 1b when the window is too short
/ @private
.qf.mkt.vol_thin:{[name;w] (count w)<(.qf.mkt.vol_measures name)`min_obs};

/ The dispatcher: one measure over one window. Refuses an unknown measure, a window lacking a needed column and
/ bad params by name (each measure does, through vol_params, so a direct call is held to the same contract).
/ @param name the measure, without the vol_ prefix
/ @param w the window
/ @param p the params, or (::)
/ @return one float in the unit the registry declares, null when the window cannot support it
/ @throws error naming the measure, the column or the param
/ @eg .qf.mkt.vol_measure[`rv;([] time:2026.09.17D10:00:00 2026.09.17D10:00:01;mid:100 101f);::]  -> 0.009950331
.qf.mkt.vol_measure:{[name;w;p]
    row:.qf.mkt.vol_row[`vol_measure;name];
    value[row`fn][w;p]};

/ Annualise a window volatility: scale it by the square root of the number of windows in a year. A variance
/ scales by the factor itself, so annualise the root and square it, or multiply by year%window.
/ @param x a window volatility (a vol), or a vector of them
/ @param window the window's length, a timespan
/ @param year the length of the year, a timespan (365D for calendar time)
/ @return x * sqrt(year/window)
/ @throws error when window or year is not a positive timespan atom: a minute (00:15) or a long compared with 0D and
/   passed, and was read as nanoseconds - 245000 times the annualising factor (#3265)
/ @eg .qf.mkt.vol_annualise[0.001;0D00:15;365D]  -> 0.1871897
.qf.mkt.vol_annualise:{[x;window;year]
    ok:{[s] $[-16h=type s; (s>0D) and s<0Wn; 0b]};
    if[not (ok window) and ok year; '"vol_annualise: window and year must be positive timespans"];
    scale:(`float$year)%`float$window;
    x*sqrt scale};

/ The price a window is read by: its mid when it has one, else its trade price.
/ @param w a window
/ @return the price vector
/ @private
.qf.mkt.vol_prices:{[w] $[`mid in cols w; `float$w`mid; `float$w`price]};

/ The one rule of what a price is, read by every measure that takes a mid or a trade price: not null, positive and
/ finite. A zero mid is a withdrawn book's placeholder and an infinity no price at all; each read as a price was a
/ move to it and back. The rule was written out in six places, and the one that left out the zero fed Hawkes a
/ change event at every placeholder (#3265).
/ @param px a price vector
/ @return a boolean per price
/ @eg .qf.mkt.vol_is_price 100 0 0n 0w -1 1.1  -> 100001b
.qf.mkt.vol_is_price:{[px] p:`float$px; (not null p) and (p>0f) and p<0w};

/ The log returns of a run of prices, by mid_moves' rule for whether a price moved: two prices q's tolerant = calls equal
/ return exactly 0. A mid that did not move can sit one ulp away (0.5*(bid+ask) of a symmetric widening), and log of that
/ ratio read as a return of 1e-16 gave skew, kurtosis and the ratios a number for a market that never moved (#3340).
/ @param px a float vector of prices (vol_is_price already applied)
/ @return a float vector one shorter than px
/ @private
.qf.mkt.vol_log_returns:{[px]
    / "f"$: PeachQ's deltas of an empty float vector is () (#1047, #3401)
    r:"f"$1_ deltas log px;
    @[r;where (1_ px)=-1_ px;:;0f]};

/ The mid of a window as-of a regular grid: the latest at or before each instant, so a book is in force until the
/ next arrives, and null before the first. The grid runs from `start` to `end` (a window's first and last time
/ when they are null) in steps of `step`.
/ @param w a window with time and mid (or price)
/ @param start the grid's first instant, null for the window's first time
/ @param end the grid's last instant, null for the window's last time
/ @param step the spacing, a positive timespan
/ @return a table time, mid
/ @throws error when step is not a positive timespan ("vol_grid: param step ..."), or the grid's first or last instant is infinite
/ @eg .qf.mkt.vol_grid_span[([] time:2026.09.17D10:00:00 2026.09.17D10:00:02;mid:100 101f);0Np;0Np;0D00:00:01]`mid  -> 100 100 101f
.qf.mkt.vol_grid_span:{[w;start;end;step]
    .qf.util.param_span[`vol;`grid;enlist[`step]!enlist step;`step];
    .qf.mkt.vol_require_window["vol_grid";w];
    t:w`time;
    if[0=count t; :([] time:`timestamp$(); mid:`float$())];
    a:$[null start; first t; start];
    b:$[null end; last t; end];
    if[any (a,b) in 0Wp,-0Wp; '"vol_grid: the grid's first and last instant must be finite, got ",.Q.s1 a,b];
    n:`long$floor (`float$b-a)%`float$step;
    if[n<0; :([] time:`timestamp$(); mid:`float$())];
    grid:a+(step*(til n+1));
    px:.qf.mkt.vol_prices w;
    i:t bin grid;
    ([] time:grid; mid:?[i>=0;px 0|i;0n])};

/ The as-of mid of a window on a regular grid across its whole span.
/ @param w a window with time and mid (or price)
/ @param step the spacing, a positive timespan
/ @return a table time, mid
/ @throws error when step is not a positive timespan
/ @eg .qf.mkt.vol_grid[([] time:2026.09.17D10:00:00 2026.09.17D10:00:02;mid:100 101f);0D00:00:01]`mid  -> 100 100 101f
.qf.mkt.vol_grid:{[w;step] .qf.mkt.vol_grid_span[w;0Np;0Np;step]};

/ The params of every measure read on the calendar grid: the grid's spacing and its first and last instant
/ (null: the window's own first and last time).
.qf.mkt.vol_grid_defaults:`step`start`end!(0D00:00:01;0Np;0Np)

/ The params of the return clocks, laid under whatever vol_returns is given.
.qf.mkt.vol_clock_defaults:`clock`step`start`end`every`bucket!(`calendar;0D00:00:01;0Np;0Np;1;0n)

/ The log returns of the volume clock: the price where each complete bucket of traded size closes.
/ @param w a window with size
/ @param px its price vector
/ @param keep the rows with a usable price
/ @param bucket the traded size per bucket, already checked positive by vol_clock_params
/ @return the log returns
/ @private
.qf.mkt.vol_volume_returns:{[w;px;keep;bucket]
    sz:`float$w`size;
    usable:keep and (not null sz) and sz>=0f;
    cum:sums sz where usable;
    if[0=count cum; :`float$()];
    / microstructure_tape.q's rule, with its slack: six trades of 0.1 are six buckets of 0.1, not five (#3265)
    closed:.qf.mkt.complete_buckets[last cum;`float$bucket];
    if[closed<1; :`float$()];
    closes:.qf.mkt.bucket_closes[cum;`float$bucket;closed];
    / the first usable trade opens the first bucket, as the tick clock samples the first row and the calendar
    / grid the first instant: k buckets are k returns, not k-1 (#3388)
    pu:px where usable;
    .qf.mkt.vol_log_returns (first pu),pu closes};

/ Log returns of a window's price on one of three clocks, chosen by p`clock:
/ calendar - the price as-of each instant of the regular grid (start, end, step), the grid instants without a
/   price left out, and the returns taken between the neighbouring instants that have one;
/ tick - the price of every `every`-th row inside [start, end], a return between consecutive sampled rows;
/ volume - the price at which each COMPLETE bucket of `bucket` traded size closes (required), a return from the first usable trade to the first close and
/   between consecutive closes after it; bucket j closes at the first trade taking the running size to
/   j buckets, and a trade closing several repeats its price, a zero return; a trailing partial bucket is dropped.
/ A price that is not one (vol_is_price: null, non-positive or infinite) is dropped before any clock reads it.
/ @param w a window with time and mid or price (and size for the volume clock)
/ @param p clock, step, start, end, every, bucket; a key it lacks takes its default
/ @return the log returns, a float vector, oldest first
/ @throws error for an unknown clock or a nonpositive step, every or bucket ("vol_returns: param ...")
/ @eg .qf.mkt.vol_returns[([] time:2026.09.17D10:00:00 2026.09.17D10:00:02;mid:100 101f);enlist[`step]!enlist 0D00:00:01]  -> 0 0.009950331
.qf.mkt.vol_returns:{[w;p]
    q:.qf.util.resolve_opts[`vol_returns;p;.qf.mkt.vol_clock_defaults];
    clock:.qf.util.param_choice[`vol;`returns;q;`clock;`calendar`tick`volume];
    .qf.mkt.vol_clock_params[`returns;q;clock];
    .qf.mkt.vol_require_window["vol_returns";w];
    if[clock=`calendar;
        g:.qf.mkt.vol_grid_span[w;q`start;q`end;q`step];
        px:exec mid from g where .qf.mkt.vol_is_price mid;
        :.qf.mkt.vol_log_returns px];
    t:w`time;
    px:.qf.mkt.vol_prices w;
    keep:.qf.mkt.vol_is_price px;
    if[not null q`start; keep:keep and t>=q`start];
    if[not null q`end; keep:keep and t<=q`end];
    if[clock=`tick;
        kept:px where keep;
        sampled:kept where 0=(til count kept) mod `long$q`every;
        :.qf.mkt.vol_log_returns sampled];
    .qf.mkt.vol_volume_returns[w;px;keep;q`bucket]};

/ OHLC bars of a window's price: the open, high, low and last price of each `width` of time. A bar opens on the price
/ in force at its start - the previous bar's close, unless a price arrives exactly at the start - and its high and low
/ include that open, so a bar holding one price still has the range of the move into it: built from its own prices
/ alone, a quiet sym's bars each held one price and every range estimator read 0 (#3340). The window's first bar has
/ no earlier price and opens on its own first. A bar with no price is not made, so the bars are as sparse as the
/ window; a window with fewer than two prices makes no bar, since one price has no range and every range estimator is
/ null on it, as vol_rv is (#3340).
/ @param w a window with time and mid (or price)
/ @param width the bar's width, a positive timespan
/ @return a table bar_start, open, high, low, close, ordered by bar_start
/ @throws error when width is not a positive timespan ("vol_bars: param width ...")
/ @eg exec open from .qf.mkt.vol_bars[([] time:2026.09.17D10:00:00 2026.09.17D10:00:30 2026.09.17D10:01:10;mid:100 101 99f);0D00:01]  -> 100 101f
.qf.mkt.vol_bars:{[w;width]
    .qf.util.param_span[`vol;`bars;enlist[`width]!enlist width;`width];
    .qf.mkt.vol_require_window["vol_bars";w];
    px:.qf.mkt.vol_prices w;
    ok:.qf.mkt.vol_is_price px;
    t:([] time:(w`time) where ok; px:`float$px where ok);
    if[2>count t; :([] bar_start:0#t`time; open:`float$(); high:`float$(); low:`float$(); close:`float$())];
    b:0!select first_time:first time,open:first px,high:max px,low:min px,close:last px by bar_start:width xbar time from t;
    / the price in force at a bar's start: the previous bar's close, when no price arrived at the start itself
    seed:prev b`close;
    late:(b[`first_time]>b`bar_start) and not null seed;
    op:?[late;seed;b`open];
    ([] bar_start:b`bar_start; open:op; high:op|b`high; low:op&b`low; close:b`close)};

/ The standard book window of recorded books: the vocabulary's mid, bid, ask, bid_size and ask_size from the best level of each
/ ladder (.qf.mkt.top_sides' rule: a side with no usable level is null, and so is the mid of a book with a side missing),
/ with the four ladders carried through for the measures that read depth. The one conversion from a plant table to a window, so the
/ job, a notebook and a test read a recorded book the same way.
/ @param x books with bid_prices, bid_sizes, ask_prices and ask_sizes (a ladder per row, best level first) and the clock column
/ @param tcol the column holding the instant a book is in force from, e.g. `source_time
/ @return a table time, mid, bid, ask, bid_size, ask_size, bid_prices, bid_sizes, ask_prices, ask_sizes, in the order of x
/ @throws error when x lacks a ladder or the clock column
/ @eg .qf.mkt.vol_book[([] t:enlist 2026.09.17D10:00:00; bid_prices:enlist 1.1 1.09; bid_sizes:enlist 2e6 1e6; ask_prices:enlist 1.2 1.21; ask_sizes:enlist 3e6 1e6);`t]`mid  ->  enlist 1.15
.qf.mkt.vol_book:{[x;tcol]
    if[99h=type x; '"vol_book: x must be an unkeyed table, not a keyed one (0! x)"];
    .qf.util.require_cols[`vol_book;`x;x;tcol,`bid_prices`bid_sizes`ask_prices`ask_sizes];
    ts:.qf.mkt.top_sides x;
    top:{[ok;sz] ?[ok;"f"${$[count x;"f"$first x;0n]} each sz;0n]};
    ([] time:x tcol; mid:0.5*((ts`bid)+ts`ask); bid:ts`bid; ask:ts`ask;
        bid_size:top[not null ts`bid;x`bid_sizes]; ask_size:top[not null ts`ask;x`ask_sizes];
        bid_prices:x`bid_prices; bid_sizes:x`bid_sizes; ask_prices:x`ask_prices; ask_sizes:x`ask_sizes)};

/ Is a registered measure's declared shape consistent with the registry's vocabulary? One check the registry
/ test and a notebook both use: the function exists, the needs are in the vocabulary, the unit is allowed.
/ @param name the measure
/ @return the problems, a list of strings, empty when none
/ @private
.qf.mkt.vol_problems:{[name]
    row:.qf.mkt.vol_row[`vol_problems;name];
    out:();
    if[not 100h=type @[value;row`fn;{0b}]; out,:enlist "fn ",string[row`fn]," is not defined"];
    if[not all (row`needs) in .qf.mkt.vol_columns; out,:enlist "needs outside the vocabulary"];
    if[not (row`unit) in .qf.mkt.vol_units; out,:enlist "unit not allowed"];
    if[not (row`input) in .qf.mkt.vol_inputs; out,:enlist "input not allowed"];
    if[not (row`kind) in .qf.mkt.vol_kinds; out,:enlist "kind not allowed"];
    if[(`model=row`kind)<>not null row`fit; out,:enlist "fit and kind disagree"];
    out};

/ The returns of a window on a clock, from the clock's own params found among a measure's merged params.
/ @param w the window
/ @param q the measure's merged params
/ @param clock calendar, tick or volume
/ @return the log returns
/ @private
.qf.mkt.vol_returns_for:{[w;q;clock]
    own:(key .qf.mkt.vol_clock_defaults) inter key q;
    .qf.mkt.vol_returns[w;(own#q),enlist[`clock]!enlist clock]};

/ The whole of a return-based measure, so every one validates, thins and samples the same way: check the
/ window and params, then every param's value (the clock's, and the measure's own through `check`), answer null below
/ the row minimum, read the returns on the clock, apply the estimator.
/ @param name the measure
/ @param w the window
/ @param p the params
/ @param clock the return clock
/ @param check a function of the merged params that throws when one of the measure's own params is unusable
/ @param est a function of the returns and the merged params, giving a float
/ @return one float
/ @private
.qf.mkt.vol_on_returns:{[name;w;p;clock;check;est]
    q:.qf.mkt.vol_params[name;w;p];
    .qf.mkt.vol_clock_params[name;q;clock];
    check q;
    if[.qf.mkt.vol_thin[name;w]; :0n];
    r:.qf.mkt.vol_returns_for[w;q;clock];
    .qf.mkt.vol_finish[name;est[r;q]]};

/ A return-based measure whose estimator needs only the returns, and which has no param of its own beyond the clock's:
/ vol_on_returns with the params left out.
/ @param name the measure
/ @param w the window
/ @param p the params
/ @param clock the return clock
/ @param est a function of the returns, giving a float
/ @return one float
/ @private
.qf.mkt.vol_on_series:{[name;w;p;clock;est]
    .qf.mkt.vol_on_returns[name;w;p;clock;{[q] 1b};{[est;r;q] est r}[est]]}; / noqa: QF016 vol_on_returns' fixed estimator signature

/ The square root of a variance, null stays null and a negative estimate (a bias correction can overshoot) is a zero.
/ @param v a variance estimate
/ @return its root
/ @private
.qf.mkt.vol_root:{[v] $[null v; 0n; sqrt 0f|v]};

/ Validate a measure that has no params of its own, and say whether the window is below its minimum: the front
/ of a measure that reads only its window.
/ @param name the measure
/ @param w the window
/ @param p the params
/ @return 1b when the window is too short and the measure is null
/ @private
.qf.mkt.vol_skip:{[name;w;p]
    .qf.mkt.vol_params[name;w;p];
    .qf.mkt.vol_thin[name;w]};
