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

\d .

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

\d .
