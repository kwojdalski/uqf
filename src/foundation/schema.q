/ schema.q - the one refusal for a table that lacks the columns a function
/ reads (.qf.util).
/ .
/ Why a foundation module for one function: the check was hand-written at
/ fourteen sites and worded five ways - "is missing required column(s)",
/ "is missing column(s)", "no such column(s)", "the book has no column(s)",
/ "missing columns" - so no grep found them all and no caller could match on
/ one shape. Only two helpers existed and both were tied to one table:
/ .qf.util.require_depth_quotes and .qf.mkt.require_tape. #418.
/ .
/ It lives in foundation because every layer above loads foundation first
/ (src/init.q), the ETL tree included - src/etl/init.q assumes src/init.q has
/ already run. A check this ordinary should not be a reason for one module to
/ depend on another.
/ .
/ WHY THE FUNCTION NAME IS A PARAMETER. The message names the function the
/ caller actually called, not this one, because that is the name a reader has
/ in front of them when the error lands. q gives a lambda no way to ask its
/ own name, so the caller passes it.
/ .
/ The param_ checks below are the one set every measure family shares (the
/ volatility measures, the execution benchmarks): each reads one param of a
/ merged parameter dictionary and refuses it as `<family>_<name>: param <k>
/ ...`, the name of the function the caller called. They were written once per
/ family before (#3125).

\d .

/ Private: refuse a bucket_size that cannot floor time: not a timespan, or zero or negative (0D put every request in
/ one null-time bucket, a negative one labeled requests with a later time). A null disables bucketing.
/ @param who the public caller's name, for the refusal
/ @param bucket_size a timespan, or 0Nn for no time bucketing
/ @return generic null when bucket_size is usable
/ @throws error when bucket_size is not a timespan, or is zero or negative
/ @private
.qf.util.require_bucket_size:{[who;bucket_size]
    if[not -16h=type bucket_size; '(string who),": bucket_size must be a timespan, e.g. 0D01:00:00, or 0Nn for no bucketing"];
    if[not null[bucket_size] or bucket_size>0D00:00:00; '(string who),": bucket_size must be positive"]};

/ Refuse a table that lacks any of the columns a function reads.
/ .
/ Checks membership only - a column of the wrong TYPE passes here, because
/ the sites this replaced checked membership only and widening the contract
/ silently is how a refusal starts firing on data that used to work.
/ @param fn_name symbol naming the CALLING function, for the message
/ @param table_name symbol naming the table's role in that call, e.g. `trades
/ @param tbl the table to check
/ @param req symbol vector (or one symbol) of the columns the caller reads
/ @return generic null when every required column is present
/ @throws error naming the caller, the table and every missing column
/ @eg .qf.util.require_cols[`markout;`trades;([] sym:enlist `EURUSD);enlist `sym]  -> ::
/ @eg .qf.util.require_cols[`markout;`trades;([] sym:enlist `EURUSD);`sym`time]  -> throws
.qf.util.require_cols:{[fn_name;table_name;tbl;req]
    r:(),req;
    missing:r where not r in cols tbl;
    if[count missing;
        '(string fn_name),": ",(string table_name)," is missing required column(s) ",", " sv string missing];
    }
/ Refuse a fill table that still spells its price the old way. A fill's price is
/ `price`, as in the plant `executions` tape; `trade_price` was the old spelling
/ of `trades` and the crypto fills (#3088). A table carrying only the old one is
/ named as such, rather than refused as a null price or a generic missing
/ column; a table with `price` passes whatever else it has.
/ @param fn_name the caller, for the message
/ @param tbl the fill table
/ @param want the column the caller reads, `price
/ @return tbl
/ @throws error naming fn_name, the spelling tbl has and the one it needs
/ @eg cols .qf.util.require_price_spelling[`apply_fills;([] price:enlist 1.1);`price]  -> enlist `price
.qf.util.require_price_spelling:{[fn_name;tbl;want]
    other:`trade_price;
    if[(not want in cols tbl) and other in cols tbl;
        '(string fn_name),": the fills carry ",(string other)," but not ",(string want),
            " - a fill's price is spelled price; rename the column where the table is built"];
    tbl}

/ Option keys that were renamed, old -> new: an unknown key found here is
/ refused with a migration message instead of the generic one (#2119). Add a
/ row when an option is renamed; there is no alias, the old key still fails.
.qf.util.renamed_opts:(enlist `asof)!enlist `as_of
/ Resolve an options dictionary against its defaults, refusing a key the
/ function does not know. The one refusal for every `opts` parameter in the
/ library (#2113): a misspelt option used to be dropped in pricing and
/ gave a plausible number computed with the default - `bump_pip for
/ `bump_pips made a PV01 five times too small, with no error.
/ .
/ opts holds only what has a default. A value the caller must state (a pip
/ factor, an as_of, horizons) is a positional argument of the function.
/ @param fn_name symbol naming the CALLING function, for the message
/ @param opts (::) for the defaults, or a dictionary of any of defaults' keys
/ @param defaults dict of every option the function takes -> its default
/ @return defaults with opts laid over them
/ @throws error naming every unknown key, or a non-dictionary opts
/ @eg .qf.util.resolve_opts[`f;enlist[`b]!enlist 2;`a`b!1 1]  -> `a`b!1 2
/ @eg .qf.util.resolve_opts[`f;enlist[`c]!enlist 2;`a`b!1 1]  -> throws
.qf.util.resolve_opts:{[fn_name;opts;defaults]
    if[(::)~opts; :defaults];
    known:", " sv string key defaults;
    if[not 99h=type opts;
        '(string fn_name),": opts must be (::) for the defaults, or a dictionary of ",known];
    unknown:(key opts) except key defaults;
    moved:unknown inter key .qf.util.renamed_opts;
    if[count moved;
        '(string fn_name),": ",(", " sv {"`",string[x]," is now `",string .qf.util.renamed_opts x} each moved),
            " - options keys are renamed, not aliased"];
    if[count unknown;
        '(string fn_name),": unknown option(s) ",(", " sv string unknown)," - known: ",known];
    defaults,opts}
/ Refuse a depth-quotes table that lacks a column a depth function reads:
/ time, sym and the four level vectors. The one shape every function that
/ prices from a depth book takes - synthetic cross pricing (.qf.mkt), cross
/ markouts (.qf.exec), microstructure and the data-quality checks - so it lives
/ here rather than in any of them (#626).
/ @param fn_name symbol naming the CALLING function, for the message
/ @param quotes the depth-quotes table
/ @return generic null when every column is present
/ @throws error naming the caller and every missing column
/ @eg .qf.util.require_depth_quotes[`f;([] time:`timestamp$(); sym:`symbol$())]  -> throws
.qf.util.depth_quote_cols:`time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes
.qf.util.require_depth_quotes:{[fn_name;quotes] .qf.util.require_cols[fn_name;`quotes;quotes;.qf.util.depth_quote_cols]}

/ Refuse a trade side other than 1 or -1 (null too): side 2 doubled every pip
/ and side 0 priced a 0-pip markout (#2542). The one refusal for a side, in
/ the scalar formulas (markout, slippage, eff_spread, pnl) and the table and
/ book functions alike, so a bad side reads the same wherever it lands.
/ @param fn_name symbol naming the CALLING function, for the message
/ @param sides a side atom or a vector of sides
/ @return generic null when every side is 1 or -1
/ @throws error naming the caller and how many sides are bad
/ @eg .qf.util.require_sides[`markout;1 -1 1]  -> ::
/ @eg .qf.util.require_sides[`markout;2]  -> throws
.qf.util.require_sides:{[fn_name;sides]
    if[n_bad:sum not $[(abs type sides) in 5 6 7 8 9h; (sides=1) or sides=-1; (count sides)#0b];
        '(string fn_name),": side must be 1 or -1, got ",string[n_bad]," other"]}

/ Private: refuse a group column that would collide with a column the result
/ carries, which gave the result two columns of one name (fill_probability_by
/ refuses the same way, by name).
/ @param fn_name symbol naming the CALLING function, for the message
/ @param group_cols the caller's group columns
/ @param outputs the result column names a group column may not take
/ @return generic null when none collides
/ @throws error naming the caller and the clashing column(s)
/ @private
.qf.util.require_group_clash:{[fn_name;group_cols;outputs]
    clash:distinct (),group_cols where (),group_cols in outputs;
    if[count clash;
        '(string fn_name),": group column(s) ",(", " sv string clash)," would collide with an output column of the same name"]}

/ Private: refuse a null or infinite time. A null stamp sorts below every real
/ one, so a fill or print carrying it was folded or matched FIRST, ahead of its
/ true place in time (the null-size/side/price refusals already cover the rest of a fill).
/ @param fn_name symbol naming the CALLING function, for the message
/ @param times a timestamp atom or vector
/ @return generic null when every time is finite
/ @throws error naming the caller and how many times are null or infinite
/ @private
.qf.util.require_times:{[fn_name;times]
    if[n_bad:sum (null times) or 0W=abs "j"$times;
        '(string fn_name),": ",string[n_bad]," row(s) with a null or infinite time - it sorts out of place and reads as the earliest or latest event"]}

/ Refuse a negative year fraction (null passes through to a null result).
/ The one refusal for a `t` parameter, so a negative t reads the same
/ wherever it lands: options.q's d1_d2 used to be the only check, and the
/ forwards, discount factors and parametric VaR priced a negative t silently.
/ @param fn_name symbol naming the CALLING function, for the message
/ @param t a year fraction, atom or vector
/ @return generic null when no t is negative
/ @throws error naming the caller when any t is negative
/ @eg .qf.util.require_year_fraction[`df_simple;0.5 1f]  -> ::
/ @eg .qf.util.require_year_fraction[`df_simple;-0.5]  -> throws
.qf.util.require_year_fraction:{[fn_name;t]
    if[any (t<0)&not null t; '(string fn_name),": t must be >= 0"]}

/ Does a supplied param have the type its declared default has? A numeric default takes any numeric atom; a symbol,
/ timespan or timestamp default takes only that type; a default that is not an atom (a general list, a dictionary)
/ takes anything, so its own measure refuses it in its own words. The rule of a family whose params are scalars (the
/ volatility measures); the benchmark family keeps its own, because its params may be one value per trade.
/ @param declared the declared default
/ @param supplied the supplied value
/ @return 1b when it fits
/ @eg .qf.util.param_type_ok[0n;5]  -> 1b
/ @eg .qf.util.param_type_ok[0D00:00:01;1f]  -> 0b
.qf.util.param_type_ok:{[declared;supplied]
    t:type declared;
    $[t>=0; 1b;
      (abs t) in 5 6 7 8 9h; (type supplied) in -5 -6 -7 -8 -9h;
      t=type supplied]};

/ Private: refuse an infinite number param by name (#3201). The param_* checks below compare, and an infinity passes a
/ comparison: param_positive took 0w as a positive number, and param_whole took 0W as a whole one while refusing 0w.
/ A measure handed one either computed a nonsense or failed inside with an error that named nothing ('limit).
/ @param family the family prefix
/ @param name the measure, without the family prefix
/ @param k the param
/ @param v its value, a numeric atom
/ @return generic null when v is finite
/ @throws error when v is an infinity of any numeric type
/ @private
.qf.util.param_finite:{[family;name;k;v]
    t:abs type v;
    inf:$[t in 8 9h; 0w; t=7h; 0W; t=6h; 0Wi; t=5h; 0Wh; ::];
    if[$[(::)~inf; 0b; inf=abs v]; '(string[family],"_",string[name],": param ",string[k]," must be finite")]};

/ A positive number param, refused by name when unstated (null), not a number or not positive.
/ @param family the family prefix, e.g. `vol or `bench
/ @param name the measure, without the family prefix
/ @param q its merged params
/ @param k the param
/ @return the value as a float
/ @throws error when the param is null, not a number, not positive or infinite
/ @eg .qf.util.param_positive[`vol;`ewma;enlist[`halflife]!enlist 30;`halflife]  -> 30f
/ @eg .qf.util.param_positive[`vol;`ewma;enlist[`halflife]!enlist 0n;`halflife]  -> throws
/ @eg .qf.util.param_positive[`vol;`ewma;enlist[`halflife]!enlist 0w;`halflife]  -> throws
.qf.util.param_positive:{[family;name;q;k]
    v:q k;
    ok:$[(type v) in -5 -6 -7 -8 -9h; v>0f; 0b];
    if[not ok; '(string[family],"_",string[name],": param ",string[k]," must be a positive number (a null is refused)")];
    .qf.util.param_finite[family;name;k;v];
    `float$v};

/ A number param of at least `least`, refused by name when null, not a number or below it.
/ @param family the family prefix
/ @param name the measure, without the family prefix
/ @param q its merged params
/ @param k the param
/ @param least the smallest value allowed
/ @return the value
/ @throws error when the param is null, not a number, below least or infinite
/ @eg .qf.util.param_at_least[`vol;`kernel;enlist[`bandwidth]!enlist 3;`bandwidth;1]  -> 3
.qf.util.param_at_least:{[family;name;q;k;least]
    v:q k;
    ok:$[(type v) in -5 -6 -7 -8 -9h; v>=least; 0b];
    if[not ok; '(string[family],"_",string[name],": param ",string[k]," must be at least ",string least)];
    .qf.util.param_finite[family;name;k;v];
    v};

/ Is v a whole number of at least `least`: a finite numeric atom equal to its floor, so an integral float (3f) counts.
/ The ONE whole-number rule: param_whole and the market-data checks (require_levels, require_window, vpin, a stream's
/ window) all ask it, where two rules had drifted and refused 3f through one door that the other took (#3430).
/ @param v the value
/ @param least the smallest value allowed
/ @return 1b when v is one
/ @eg .qf.util.is_whole[3f;1]  -> 1b
/ @eg .qf.util.is_whole[2.5;1]  -> 0b
/ @eg .qf.util.is_whole[0W;1]  -> 0b
.qf.util.is_whole:{[v;least]
    t:abs type v;
    if[not (type v) in -5 -6 -7 -8 -9h; :0b];
    inf:$[t in 8 9h; 0w; t=7h; 0W; t=6h; 0Wi; 0Wh];
    (not inf=abs v) and (v>=least) and v=floor v};

/ A param that must be a whole number of at least `least` (an integral float counts: is_whole's rule).
/ @param family the family prefix
/ @param name the measure, without the family prefix
/ @param q its merged params
/ @param k the param
/ @param least the smallest value allowed
/ @return the value
/ @throws error when the param is not a whole number of at least least, or is infinite
/ @eg .qf.util.param_whole[`vol;`ewma;enlist[`horizon]!enlist 5;`horizon;1]  -> 5
.qf.util.param_whole:{[family;name;q;k;least]
    v:q k;
    / before the whole-number test, which 0W passes and 0w fails
    if[(type v) in -5 -6 -7 -8 -9h; .qf.util.param_finite[family;name;k;v]];
    if[not .qf.util.is_whole[v;least]; '(string[family],"_",string[name],": param ",string[k]," must be a whole number, at least ",string least)];
    v};

/ A param that must be a positive timespan, finite unless it is max_age, or a benchmark's window or open_within (0Wn: no limit).
/ @param family the family prefix
/ @param name the measure, without the family prefix
/ @param q its merged params
/ @param k the param
/ @return the value
/ @throws error when the param is not a positive timespan, or is 0Wn where that is not no limit
/ @eg .qf.util.param_span[`vol;`volvol;enlist[`sub]!enlist 0D00:00:10;`sub]  -> 0D00:00:10.000000000
.qf.util.param_span:{[family;name;q;k]
    v:q k;
    ok:$[-16h=type v; v>0D; 0b];
    if[not ok; '(string[family],"_",string[name],": param ",string[k]," must be a positive timespan")];
    / an infinite step or horizon reads as no data, not as a refusal; max_age takes 0Wn, for no limit, and so do a
    / benchmark's window and open_within (a peer flow over the whole tape, an open however late)
    if[(v=0Wn) and not (k=`max_age) or (family=`bench) and k in `window`open_within; '(string[family],"_",string[name],": param ",string[k]," must be finite")];
    v};

/ A param that must be one symbol of a closed list.
/ @param family the family prefix
/ @param name the measure, without the family prefix
/ @param q its merged params
/ @param k the param
/ @param allowed the symbols it may be
/ @return the value
/ @throws error naming the param and the allowed values
/ @eg .qf.util.param_choice[`vol;`ewma;enlist[`scale]!enlist `window;`scale;`forecast`window]  -> `window
.qf.util.param_choice:{[family;name;q;k;allowed]
    v:q k;
    ok:$[-11h=type v; v in allowed; 0b];
    if[not ok; '(string[family],"_",string[name],": param ",string[k]," must be one of ",", " sv string allowed)];
    v};

\d .
