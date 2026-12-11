/ benchmarks.q - the API every execution benchmark obeys: the registry, the dispatcher, the cost function and the
/ shared building blocks (.qf.exec, #3067). The benchmarks themselves are benchmarks_market.q (the price benchmarks
/ read off the public tape and book), benchmarks_venues.q (across venues and similar flow) and benchmarks_cost.q (the
/ benchmarks that are already a cost, a ratio or a sigma), then the own-fill level (benchmarks_fill.q) and the parent
/ level (benchmarks_parent.q: the reference prices of a parent order; benchmarks_shortfall.q: its costs).
/ .
/ ONE CONTRACT. Every benchmark is .qf.exec.bench_<name>[t;m;p], and
/ .
/   t  the trades being judged, a table in the standard trade vocabulary (.qf.exec.bench_inputs`t): the floor every
/      benchmark reads is `time sym venue price size side` (side 1 for a buy, -1 for a sell: the side that traded, the
/      aggressor of a public print), and a row may carry `level`, `fill_id`, `order_id` and, for what its information
/      supports (below), `placed_time` and `liquidity` (a fill: when its order was placed, passive or aggressive) and
/      `parent_id` (a child of a parent order). A column of a higher level is required only of a t that has rows at
/      that level. Any other column is ignored and never altered.
/   m  the market around the trades: (::) or a dictionary of tables, any of `book`trades`segments`parents. book is a
/      stream of books, `time sym mid bid ask bid_size ask_size` (+ `venue` for one book per venue and the four depth
/      ladders), trades the public tape, `time sym venue price size side` (+ `fill_id`), segments the flow-segment
/      rows (`time sym venue fill_id segment`), parents the parent orders (`parent_id side decision_time start_time
/      end_time total_qty limit_price`, one row per parent_id). Every market table is keyed by `sym`, so one m serves
/      every instrument of t; a parent is found by the parent_id of a row of t.
/      A benchmark reads the inputs its registry row `needs` and no others; a table it is given is held to the columns it
/      needs, and an input it is NOT given is absent data, not an error.
/   p  a parameter dictionary, or (::). The benchmark's declared defaults are laid under it, and a key it does not
/      declare is refused by name (.qf.util.resolve_opts); a value of the wrong type is refused too.
/   returns ONE FLOAT PER ROW OF t, a vector aligned to t, in the unit its registry row declares. Trades are judged
/      one by one, so a benchmark is a per-trade quantity and never a summary of the batch: the same trade gets the
/      same value whatever else is in t. Null for a row whose inputs are absent - no book at its time, nothing in its
/      window, a book older than max_age, fewer peers than min_peers, a level it does not carry - never a guess.
/ .
/ ONE RULE FOR A PARENT ORDER. A parent-level benchmark is a quantity of the PARENT, and every child row of t carries its
/ parent's value (the rows of one parent_id read the same number). One that reads only the parent and the market (the
/ arrival mid, the interval VWAP, the end mid) does not depend on t beyond the parent_id of the row. One that reads the
/ parent's fills (the shortfall and its parts, the impact, the trajectory gap, the missed fill) takes them to be the
/ rows of t that carry the parent_id, so t must hold ALL the parent's fills for them to be the parent's value; a batch
/ with some of its children values the part that is in it, and the filled quantity says so. A row with no parent_id,
/ or whose parent is not in m.parents, is null for every one of them and is judged at the level its own information
/ supports; a market trade never carries one.
/ .
/ A STRUCTURAL mistake is never a null: a t or m table that lacks a needed column, a param of the wrong type, an
/ unknown name or a side that is not 1 or -1 throws, so a malformed table cannot pass for "no data yet".
/ .
/ INFORMATION LEVELS (.qf.exec.bench_levels). What a benchmark can be judged against depends on what the trade is:
/   market  a public print (time, venue, sym, price, size, aggressor) and the market around it
/   fill    our own fill (+ order id, placement time, liquidity flag)
/   parent  a parent order (decision time, start, end, quantity, side, limit) and its child fills
/ Each registry row declares the level it needs; each row of t has a level (its `level` column, `market` when it has
/ none), and a benchmark whose level is above the row's is null for that row (.qf.exec.bench_judged_at says at which
/ level each row was judged). A market benchmark is computable at every level, since a fill or a parent order is also
/ a trade in the market.
/ .
/ ONE SIGN CONVENTION. A cost is positive when it went against the trader, whichever side. A benchmark of kind `price`
/ returns a price, and .qf.exec.bench_cost (bench_cost_vs for a registered benchmark) turns a price into a cost in
/ bps - in that one function, never inside a price benchmark. A benchmark of kind `cost` returns the cost itself, signed
/ the same way (a spread capture of 1 is a trade that paid the whole quoted spread; a reversion cost is positive when
/ the market afterwards stood below a buyer's price or above a seller's, so the price paid was given back).
/ .
/ UNITS, one convention (.qf.exec.bench_units): `price` a price; `bps` basis points of the benchmark price; `ratio`
/ a ratio of two quantities; `sigma` a cost in units of the instrument's volatility over the stated horizon.
/ .
/ THE REGISTRY, .qf.exec.bench_measures, one row per benchmark: name, level (market/fill/parent), needs (qualified
/ columns, `book.mid`, `trades.price`, `t.fill_id`), defaults (the param dictionary), unit, kind (price/cost) and fn
/ (the function's name). .qf.exec.bench_measure[name;t;m;p] is the one dispatcher: a job, a notebook and the tests call a
/ benchmark through it. A row is added by bench_register, next to the benchmark it describes, after its definition.
/ .
/ Placement: these read markouts, books and the tape - execution quality - and so are .qf.exec; the volatility a
/ model benchmark scales by is a parameter of it (sigma), taken from a caller or, when the volatility library lands
/ (#3064), from one of its measures.

\d .

/ The levels of information a trade can carry, lowest first.
.qf.exec.bench_levels:`market`fill`parent

/ How much each level knows: a benchmark applies to a row whose level ranks at least as high as its own.
.qf.exec.bench_level_rank:`market`fill`parent!0 1 2

/ The allowed registry values: what a benchmark returns and in what unit.
.qf.exec.bench_kinds:`price`cost
.qf.exec.bench_units:`price`bps`ratio`sigma

/ The columns a benchmark may need, by input: t the trades judged, book, trades and segments the market tables of m.
.qf.exec.bench_inputs:`t`book`trades`segments`parents!(`time`sym`venue`price`size`side`level`fill_id`order_id`parent_id`placed_time`liquidity;`time`sym`venue`mid`bid`ask`bid_size`ask_size`bid_prices`bid_sizes`ask_prices`ask_sizes;`time`sym`venue`price`size`side`fill_id;`time`sym`venue`fill_id`segment;`parent_id`side`decision_time`start_time`end_time`total_qty`limit_price)

/ The values of a fill's liquidity flag: the order rested and was hit (passive) or crossed the spread (aggressive).
.qf.exec.bench_liquidity:`passive`aggressive

/ The columns every benchmark requires of t, whatever else its row needs.
.qf.exec.bench_trade_floor:`time`sym`venue`price`size`side

/ The vocabulary of a registry row's needs: every input column, qualified by its input (`book.mid`).
.qf.exec.bench_columns:raze {[input;cs] `$(string input),/:".",/:string cs}'[key .qf.exec.bench_inputs;value .qf.exec.bench_inputs]

/ The registry: one row per benchmark, keyed by name. Rows are added by bench_register, next to each benchmark.
.qf.exec.bench_measures:([name:`symbol$()] level:`symbol$(); needs:(); defaults:(); unit:`symbol$(); kind:`symbol$(); fn:`symbol$())

/ Register a benchmark: refuse a row whose shape is wrong, then add it (replacing a row of the same name, so a
/ reload is idempotent). The shape is the whole of what the dispatcher, the job and the docs read.
/ @param spec a dictionary of name, level, needs, defaults, unit, kind, and optionally fn (default `.qf.exec.bench_<name>)
/ @return the name
/ @throws error naming the field that is wrong
/ @eg .qf.exec.bench_register enlist[`name]!enlist `x  -> throws
.qf.exec.bench_register:{[spec]
    if[not 99h=type spec; '"bench_register: spec must be a dictionary"];
    absent:`name`level`needs`defaults`unit`kind except key spec;
    if[count absent; '"bench_register: spec lacks ",", " sv string absent];
    name:spec`name;
    fn:$[`fn in key spec; spec`fn; `$".qf.exec.bench_",string name];
    needs:(),spec`needs;
    if[not -11h=type name; '"bench_register: name must be a symbol"];
    if[not (spec`level) in .qf.exec.bench_levels; '"bench_register: ",string[name],": level must be one of ",", " sv string .qf.exec.bench_levels];
    if[not (spec`kind) in .qf.exec.bench_kinds; '"bench_register: ",string[name],": kind must be one of ",", " sv string .qf.exec.bench_kinds];
    if[not (spec`unit) in .qf.exec.bench_units; '"bench_register: ",string[name],": unit must be one of ",", " sv string .qf.exec.bench_units];
    if[(`price=spec`kind) and not `price=spec`unit; '"bench_register: ",string[name],": a price benchmark's unit is price"];
    if[(`cost=spec`kind) and `price=spec`unit; '"bench_register: ",string[name],": a cost benchmark's unit is bps, ratio or sigma"];
    if[not all needs in .qf.exec.bench_columns; '"bench_register: ",string[name],": needs outside the vocabulary: ",", " sv string needs except .qf.exec.bench_columns];
    if[not 99h=type spec`defaults; '"bench_register: ",string[name],": defaults must be a dictionary"];
    if[not (11h=type key spec`defaults) or 0=count spec`defaults; '"bench_register: ",string[name],": defaults must be keyed by symbols"];
    `.qf.exec.bench_measures upsert (name;spec`level;needs;spec`defaults;spec`unit;spec`kind;fn);
    name};

/ The registry row of a benchmark, as a dictionary.
/ @param fn_name the caller's name, for the message
/ @param name the benchmark, without the bench_ prefix
/ @return the row
/ @throws error when the benchmark is not registered
/ @eg .qf.exec.bench_row[`bench;`prev_trade]`unit  -> `price
.qf.exec.bench_row:{[fn_name;name]
    registered:(key .qf.exec.bench_measures)`name;
    if[not name in registered;
        '(string fn_name),": unknown benchmark `",string[name]," - registered: ",", " sv string registered];
    .qf.exec.bench_measures name};

/ The columns of one input a registry row needs.
/ @param row a registry row
/ @param input t, book, trades or segments
/ @return the column names
/ @private
.qf.exec.bench_needed:{[row;input]
    needs:(),row`needs;
    if[0=count needs; :`symbol$()];
    parts:"." vs' string needs;
    (`$last each parts) where input=`$first each parts};

/ Does a supplied param have the type its default has? Any numeric stands for a numeric default (an atom or a
/ vector, so a sigma may be one number or one per trade); any other default takes only its own type.
/ @param declared the declared default
/ @param supplied the supplied value
/ @return 1b when it fits
/ @private
.qf.exec.bench_type_ok:{[declared;supplied]
    declared_type:abs type declared;
    supplied_type:abs type supplied;
    $[declared_type in 5 6 7 8 9h; supplied_type in 5 6 7 8 9h; declared_type=supplied_type]};

/ The checks of a trade table that depend on the level its rows carry: a level and a liquidity flag from the closed
/ vocabularies, and the columns of a higher level (a placement time, a parent_id) required of a t that has rows at
/ that level - a t of public prints is not asked for them.
/ @param label the benchmark's label, for the message
/ @param name the benchmark
/ @param row its registry row
/ @param t the trades
/ @return null
/ @throws error naming the level or flag outside its vocabulary, or the missing column
/ @private
.qf.exec.bench_check_levels:{[label;name;row;t]
    if[`level in cols t;
        if[n_null:sum null t`level;
            '(label,": t level is null in ",string[n_null]," row(s) - each row's level must be one of ",", " sv string .qf.exec.bench_levels)];
        bad_level:distinct (t`level) except .qf.exec.bench_levels;
        if[count bad_level; '(label,": t level must be one of ",(", " sv string .qf.exec.bench_levels),", got ",", " sv string bad_level)]];
    if[`liquidity in cols t;
        bad_flag:distinct (t`liquidity) where not (null t`liquidity) or (t`liquidity) in .qf.exec.bench_liquidity;
        if[count bad_flag; '(label,": t liquidity must be one of ",(", " sv string .qf.exec.bench_liquidity),", got ",", " sv string bad_flag)]];
    if[(`market=row`level) or any .qf.exec.bench_applies[name;t];
        .qf.util.require_cols[`$label;`t;t;.qf.exec.bench_needed[row;`t]]];
    };

/ The inputs of m a benchmark does not read under the params it was given: a benchmark with a `source` param (mid reads
/ the book, trade reads the tape) is not asked for the columns of the table it leaves unread.
/ @param q the merged params
/ @return the input names that are not read
/ @private
.qf.exec.bench_unread:{[q]
    if[not `source in key q; :`symbol$()];
    $[(q`source)=`mid; enlist `trades; (q`source)=`trade; enlist `book; `symbol$()]};

/ The start of every benchmark: refuse a bad t, m or params, and return the params with the declared defaults laid
/ under them. A param must have the type of its default (any numeric stands for a numeric default).
/ @param name the benchmark
/ @param t the trades
/ @param m the market, (::) or a dictionary of book, trades and segments tables
/ @param p the params, or (::)
/ @return the merged params
/ @throws error naming the missing column, the unknown input or param, the bad side or level, or the param of the wrong type
/ @eg .qf.exec.bench_params[`mid_at_trade;([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1f; side:enlist 1);::;::]`max_age  -> 0D00:00:05.000000000
.qf.exec.bench_params:{[name;t;m;p] .qf.exec.bench_params_as["bench_",string name;name;t;m;p]};

/ bench_params under the label of the function the caller called, for a function that is not itself a registered
/ benchmark but reads one's row (bench_pretrade_cost_fit reads bench_pretrade_cost's), so every refusal of a call reads the
/ same name. The m tables' columns are required after the params are merged, of the inputs the params leave read.
/ @param label the called function's name, with the bench_ prefix, for the message
/ @param name the registered benchmark whose row is read
/ @param t the trades
/ @param m the market, (::) or a dictionary of book, trades and segments tables
/ @param p the params, or (::)
/ @return the merged params
/ @throws error as bench_params
/ @private
.qf.exec.bench_params_as:{[label;name;t;m;p]
    row:.qf.exec.bench_row[`$label;name];
    if[not .Q.qt t; '(label,": t must be a table")];
    if[99h=type t; '(label,": t must be an unkeyed table, not a keyed one (0! t)")];
    .qf.util.require_cols[`$label;`t;t;.qf.exec.bench_trade_floor];
    .qf.util.require_sides[`$label;t`side];
    .qf.exec.bench_check_levels[label;name;row;t];
    held:$[(::)~m; ()!(); m];
    inputs:1_ key .qf.exec.bench_inputs;
    if[not 99h=type held; '(label,": m must be (::) or a dictionary of ",", " sv string inputs)];
    unknown:(key held) except inputs;
    if[count unknown; '(label,": m has unknown input(s) ",(", " sv string unknown)," - known: ",", " sv string inputs)];
    {[label;held;input]
        if[not .Q.qt held input; '(label,": m.",string[input]," must be a table")];
        if[99h=type held input; '(label,": m.",string[input]," must be an unkeyed table, not a keyed one (0! m.",string[input],")")]}[label;held] each key held;
    / A registered max_age is the one staleness policy, read now as the markouts read it - not the value
    / .qf.mkt.reference_max_age held when the benchmark was registered (#3388).
    defaults:row`defaults;
    if[`max_age in key defaults; defaults[`max_age]:.qf.mkt.reference_max_age];
    merged:.qf.util.resolve_opts[`$label;p;defaults];
    given:$[(::)~p; `symbol$(); key p];
    wrong:given where not {[d;p;k] .qf.exec.bench_type_ok[d k;p k]}[row`defaults;p] each given;
    if[count wrong; '(label,": param ",(", " sv string wrong)," has the wrong type - it must have the type of its default")];
    {[label;row;held;input]
        tbl:held input;
        .qf.util.require_cols[`$label;`$"m.",string input;tbl;.qf.exec.bench_needed[row;input]];
        if[input=`parents; .qf.exec.bench_check_parents[label;tbl]]}[label;row;held] each (key held) except .qf.exec.bench_unread merged;
    merged};

/ The level each row of t carries: its `level` column, or market when t has none.
/ @param t the trades
/ @return a symbol vector aligned to t
/ @eg .qf.exec.bench_row_level[([] price:1.1 1.2)]  -> `market`market
.qf.exec.bench_row_level:{[t] $[`level in cols t; t`level; (count t)#`market]};

/ Does each row of t carry the level a benchmark needs? A row of a higher level applies to a lower benchmark.
/ @param name the benchmark
/ @param t the trades
/ @return a boolean vector aligned to t
/ @private
.qf.exec.bench_applies:{[name;t]
    needed:.qf.exec.bench_level_rank (.qf.exec.bench_row[`bench_applies;name])`level;
    (.qf.exec.bench_level_rank .qf.exec.bench_row_level t)>=needed};

/ The level each row was judged at: the benchmark's level where it applies to the row, null where the row's own
/ level is too low for it.
/ @param name the benchmark
/ @param t the trades
/ @return a symbol vector aligned to t, null where the benchmark does not apply
/ @eg .qf.exec.bench_judged_at[`prev_trade;([] price:1.1 1.2)]  -> `market`market
.qf.exec.bench_judged_at:{[name;t]
    level:(.qf.exec.bench_row[`bench_judged_at;name])`level;
    ?[.qf.exec.bench_applies[name;t];level;`]};

/ The end of every benchmark: one float per row of t, null where the row's level is too low for the benchmark. A
/ benchmark that returns anything else than one value per trade is a defect, refused here by name.
/ @param name the benchmark
/ @param t the trades
/ @param v the benchmark's values, one per row of t
/ @return the values as floats, aligned to t
/ @throws error when v does not have one value per row of t
/ @private
.qf.exec.bench_finish:{[name;t;v]
    if[not (count t)=count v; '"bench_",string[name],": returned ",string[count v]," values for ",string[count t]," trades"];
    ?[.qf.exec.bench_applies[name;t];`float$v;0n]};

/ The dispatcher: one benchmark over the trades. Refuses an unknown benchmark, a table lacking a needed column and
/ bad params by name (each benchmark does, through bench_params, so a direct call is held to the same contract).
/ @param name the benchmark, without the bench_ prefix
/ @param t the trades
/ @param m the market, (::) or a dictionary of book, trades and segments tables
/ @param p the params, or (::)
/ @return one float per row of t in the unit the registry declares, null where the row's inputs are absent
/ @throws error naming the benchmark, the column or the param
/ @eg .qf.exec.bench_measure[`prev_trade;([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1f; side:enlist 1);enlist[`trades]!enlist ([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.0999);::]  -> ,1.0999
.qf.exec.bench_measure:{[name;t;m;p]
    row:.qf.exec.bench_row[`bench_measure;name];
    value[row`fn][t;m;p]};

/ The cost of a price against a benchmark price, in basis points of the benchmark: positive when the trader did
/ worse - a buyer who paid more than the benchmark, a seller who received less. THE ONE place a price benchmark
/ becomes a cost, so every benchmark is signed the same way. Null where the benchmark is null or not positive.
/ @param side 1 for a buy, -1 for a sell
/ @param price the price the trade got
/ @param benchmark_price the benchmark price
/ @return the cost in bps
/ @eg .qf.exec.bench_cost[1 -1;1.1002 1.0998;1.1 1.1]  -> 1.818182 1.818182
.qf.exec.bench_cost:{[side;price;benchmark_price]
    gap:price-benchmark_price;
    ?[benchmark_price>0f;side*10000f*gap%benchmark_price;0n]};

/ The cost of each trade against a registered price benchmark, in bps: the benchmark run through the dispatcher,
/ then turned into a cost by bench_cost.
/ @param name a benchmark of kind price
/ @param t the trades
/ @param m the market
/ @param p the params, or (::)
/ @return the cost in bps, one per row of t
/ @throws error when the benchmark is not of kind price
/ @eg .qf.exec.bench_cost_vs[`prev_trade;([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1f; side:enlist 1);enlist[`trades]!enlist ([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.0999);::]  -> ,0.9091736
.qf.exec.bench_cost_vs:{[name;t;m;p]
    row:.qf.exec.bench_row[`bench_cost_vs;name];
    if[not `price=row`kind; '"bench_cost_vs: ",string[name]," is not a price benchmark - its kind is ",string row`kind];
    .qf.exec.bench_cost[t`side;`float$t`price;.qf.exec.bench_measure[name;t;m;p]]};

/ Is a registered benchmark's declared shape consistent with the registry's vocabulary? One check the registry
/ test and a notebook both use: the function exists, the needs are in the vocabulary, the unit and level are allowed.
/ @param name the benchmark
/ @return the problems, a list of strings, empty when none
/ @private
.qf.exec.bench_problems:{[name]
    row:.qf.exec.bench_row[`bench_problems;name];
    out:();
    if[not 100h=type @[value;row`fn;{0b}]; out,:enlist "fn ",string[row`fn]," is not defined"];
    if[not all (row`needs) in .qf.exec.bench_columns; out,:enlist "needs outside the vocabulary"];
    if[not (row`unit) in .qf.exec.bench_units; out,:enlist "unit not allowed"];
    if[not (row`level) in .qf.exec.bench_levels; out,:enlist "level not allowed"];
    if[not (row`kind) in .qf.exec.bench_kinds; out,:enlist "kind not allowed"];
    if[(`price=row`kind)<>`price=row`unit; out,:enlist "kind and unit disagree"];
    out};

/ ------------------------------------------------------------- SHARED BLOCKS

/ A float per trade, all null: the answer when an input is absent.
/ @param t the trades
/ @return a float vector of nulls aligned to t
/ @private
.qf.exec.bench_null:{[t] (count t)#0n};

/ One input of m: its table, or an empty list when m is (::) or does not hold it, so absence is one test.
/ @param m the market, (::) or a dictionary
/ @param input book, trades or segments
/ @return the table, or an empty list
/ @private
.qf.exec.bench_input:{[m;input] $[(::)~m; (); not input in key m; (); m input]};

/ The params every benchmark that reads a book at the trade lays under its own: how far before the trade the book
/ is read (a book stamped at the trade may already hold the trade's own effect) and how old it may be. A max_age
/ default stands for .qf.mkt.reference_max_age as it is when the benchmark runs (bench_params_as reads it then).
/ @private
.qf.exec.bench_book_defaults:`lag`max_age!(0D;.qf.mkt.reference_max_age)

/ A positive param as one value per trade: an atom is the same for every trade, a vector must hold one value per
/ trade. A null or non-positive element leaves its trade null; an atom that is not positive is refused.
/ @param name the benchmark
/ @param q its merged params
/ @param k the param
/ @param n how many trades
/ @return a float vector of n values, null where a trade's value is not usable
/ @throws error when an atom is null or not positive, or a vector is not one value per trade
/ @private
.qf.exec.bench_per_trade:{[name;q;k;n]
    v:q k;
    if[0>type v; :n#.qf.util.param_positive[`bench;name;q;k]];
    if[not n=count v; '("bench_",string[name],": param ",string[k]," must be one number or one per trade (",string[n],"), got ",string count v)];
    v:`float$v;
    ?[v>0f;v;0n]};

/ The params of a benchmark that reads a book at the trade, checked: lag a non-negative timespan, max_age a positive one.
/ @param name the benchmark
/ @param q its merged params
/ @return null
/ @throws error when lag is negative or not a timespan, or max_age is not positive
/ @private
.qf.exec.bench_book_params:{[name;q]
    if[not $[-16h=type q`lag; (q`lag)>=0D; 0b]; '("bench_",string[name],": param lag must be a timespan, zero or more")];
    .qf.util.param_span[`bench;name;q;`max_age];
    };

/ The latest row of a reference table at or before an instant for each trade, no older than max_age: the shared as-of
/ rule (.qf.mkt.lookup, #1223) read as values. Null where no row prevails or the one that does is stale, so an old
/ book never stands for the market now.
/ @param t the trades, holding the key columns
/ @param refs the reference rows: the key columns, time and every column to attach
/ @param key_cols the columns of t and refs that must match
/ @param event_time the instant to read at, one per trade
/ @param attach the columns of refs to read
/ @param max_age the oldest a row may be and still count; null for no limit
/ @return a table of the attached columns (floats) aligned to t
/ @private
.qf.exec.bench_asof:{[t;refs;key_cols;event_time;attach;max_age]
    n:count t;
    absent:flip attach!(count attach)#enlist n#0n;
    if[(0=n) or 0=count refs; :absent];
    events:(((),key_cols)#t),'([] bench_event_time:event_time);
    found:.qf.mkt.lookup[refs;events;`keys`ref_time`event_time`attach`tolerance!(key_cols;`time;`bench_event_time;attach;max_age)];
    live:`ok=found`status;
    flip attach!{[found;live;a] ?[live;`float$found a;0n]}[found;live] each attach};

/ A key symbol per row from one or more columns, so a group of rows is one symbol (a/b/1 is `$"a|b|1").
/ @param parts a list of columns, aligned
/ @return a symbol vector
/ @private
.qf.exec.bench_group_key:{[parts]
    / a typed column is stringed whole - the same text per cell as stringing each cell - and the
    / columns are joined with "|" column-wise, not one row at a time (#3102 item 29)
    texts:{$[0h=type x; {$[10h=type x; x; string x]} each x; string x]} each parts;
    `$(,'/) {x,'"|"}'[-1_texts],enlist last texts};

/ The value stored under each queried key, null for a key that is not there. A dictionary index does the same on
/ KDB-X but PeachQ hands back a neighbour's value for a key it has not got, so a lookup that must be null for a
/ missing key is a find.
/ @param found_keys the keys, a vector
/ @param values the value of each, aligned
/ @param query the keys to read
/ @return a vector the length of query, of the values' type, null where the key is absent
/ @eg .qf.exec.bench_lookup[`a`b;1.5 2.5;`b`z`a]  -> 2.5 0n 1.5
.qf.exec.bench_lookup:{[found_keys;values;query]
    if[0=count found_keys; :(count query)#first 0#values];
    i:found_keys?query;
    ?[i<count found_keys;values i&(count found_keys)-1;first 0#values]};

/ The VWAP and the number of trades of one key's tape in a window before each query: the trades at times in
/ [time - window, time), found by two binary searches on running sums.
/ @param tt the key's trade times, ascending
/ @param prices the key's prices, aligned
/ @param sizes the key's sizes, aligned
/ @param q_time the instants to read at
/ @param window a positive timespan
/ @return a list of the VWAP vector (null with no trade) and the count vector
/ @private
.qf.exec.bench_peer_slice:{[tt;prices;sizes;q_time;window]
    notional:0f,sums prices*sizes;
    volume:0f,sums sizes;
    hi:tt bin q_time-1;
    lo:tt bin (q_time-window)-1;
    traded:volume[hi+1]-volume[lo+1];
    (?[hi>lo;(notional[hi+1]-notional[lo+1])%traded;0n];hi-lo)};

/ The VWAP and the number of the tape's trades in a window before each query, per key: for each query (key; time) the
/ trades of the same key at times in [time - window, time), strictly before the query so a trade never benchmarks
/ itself. A trade with a null time, price or non-positive size is not a peer.
/ @param tape_key the key of each tape trade (a symbol vector)
/ @param tape a table with time, price and size
/ @param q_key the key of each query
/ @param q_time the instant of each query
/ @param window a positive timespan
/ @return a table vwap, peers aligned to the queries; vwap is null with no peer
/ @private
.qf.exec.bench_peer_vwap:{[tape_key;tape;q_key;q_time;window]
    n:count q_key;
    vwap:n#0n;
    peers:n#0;
    if[(0=count q_key) or 0=count tape; :([] vwap:vwap; peers:peers)];
    usable:((not null tape`time) and (not null tape`price)) and (not null tape`size) and (`float$tape`size)>0f;
    order:iasc tape`time;
    order:order where usable order;
    / each key's rows found by one grouping of the tape, not one scan of it per key (#3102 item 29)
    tg:group tape_key order;
    qg:group q_key;
    ks:key qg;
    i:0;
    do[count ks;
        k:ks i;
        rows:$[k in key tg; order tg k; `long$()];
        qi:qg k;
        if[count rows;
            r:.qf.exec.bench_peer_slice[(tape`time) rows;`float$(tape`price) rows;`float$(tape`size) rows;q_time qi;window];
            vwap[qi]:r 0;
            peers[qi]:r 1];
        i+:1];
    ([] vwap:vwap; peers:peers)};

/ The VWAP of every tape trade of a key, read for each query of that key: the whole group, before and after the
/ query alike (a benchmark of the period the trade sits in). Null for a key with no usable trade. A usable trade is
/ the one rule bench_peer_vwap reads (the causal VWAPs): a price and a positive size. A zero or negative size (a
/ correction print) used to count here and not there, so the hindsight session VWAP of a tape with a -1e6 print fell
/ outside every price on it (#3200).
/ @param tape_key the key of each tape trade
/ @param tape a table with price and size
/ @param q_key the key of each query
/ @return a float vector aligned to the queries
/ @private
.qf.exec.bench_group_vwap:{[tape_key;tape;q_key]
    if[(0=count q_key) or 0=count tape; :(count q_key)#0n];
    price:`float$tape`price;
    size:`float$tape`size;
    usable:where (not null price) and (not null size) and size>0f;
    grouped:0!select group_vwap:.qf.exec.vwap[price;size] by group_key:tape_key from ([] tape_key:tape_key usable; price:price usable; size:size usable);
    .qf.exec.bench_lookup[grouped`group_key;grouped`group_vwap;q_key]};

/ The session (a date) each instant falls in, when a session starts at a time of day. A session is labelled by the
/ date it ENDS on: with a start of 0D it is the calendar date; with 0D17:00 an instant at 17:00 or later belongs to
/ the next date, the trading day that rolls at five in the evening.
/ @param times timestamps
/ @param session_start the time of day a session starts at, a timespan in [0D, 1D)
/ @return a date vector
/ @eg .qf.exec.bench_session[2026.09.17D16:59:59.000000000 2026.09.17D17:00:00.000000000;0D17:00]  -> 2026.09.17 2026.09.18
.qf.exec.bench_session:{[times;session_start]
    shift:$[session_start>0D; 1D-session_start; 0D];
    `date$times+shift};

/ The instant a session opens, from its label (the date it ends on).
/ @param session a session's date label, or a vector of them
/ @param session_start the time of day a session starts at
/ @return the opening instants
/ @eg .qf.exec.bench_session_open[2026.09.18;0D17:00]  -> 2026.09.17D17:00:00.000000000
.qf.exec.bench_session_open:{[session;session_start]
    back:$[session_start>0D; 1D; 0D];
    ((`timestamp$session)+session_start)-back};

/ The time zones a fixing or a session start may be read in (#3430). UTC, the default, reads the time of day on the UTC
/ clock as these benchmarks always have; the other two are the clocks the FX day turns on, London (the 4pm WMR fix) and
/ New York (the 5pm roll), so a fixed time of day there is an hour apart in UTC across a daylight-saving change. q has no
/ tz database and these benchmarks must not depend on one being loaded, so each zone is its standard offset and its
/ daylight rule, written out: London the EU rule (last Sunday of March to last Sunday of October, changing at 01:00 UTC),
/ in force since 1996; New York the US rule (second Sunday of March to first Sunday of November, at 02:00 local), in
/ force since 2007. A date before its zone's rule is refused rather than read under a rule that did not apply then.
.qf.exec.bench_zones:(`UTC;`$"Europe/London";`$"America/New_York")

/ Private: the first year each zone's daylight rule holds from, and its standard offset from UTC.
/ @private
.qf.exec.bench_zone_since:(`$("Europe/London";"America/New_York"))!1996 2007
.qf.exec.bench_zone_std:(`$("Europe/London";"America/New_York"))!0D -0D05:00

/ Private: the UTC instants daylight time starts and ends in a zone, for each year.
/ @param tz a zone of bench_zones other than UTC
/ @param y the years, ints
/ @return (starts;ends), timestamps aligned to y; daylight is [start, end)
/ @private
.qf.exec.bench_zone_daylight:{[tz;y]
    first_of:{[y;m] `date$2000.01m+(12*((`long$y)-2000))+m-1};
    / the first Sunday on or after a date: day number mod 7 is 1 on a Sunday (2000.01.01 was a Saturday)
    sunday_from:{[d] d+(1-(`long$d) mod 7) mod 7};
    $[tz~`$"Europe/London";
        ((`timestamp$sunday_from 24+first_of[y;3])+0D01:00;(`timestamp$sunday_from 24+first_of[y;10])+0D01:00);
        ((`timestamp$sunday_from 7+first_of[y;3])+0D07:00;(`timestamp$sunday_from first_of[y;11])+0D06:00)]};

/ Private: refuse an instant before a zone's daylight rule, by the benchmark's name.
/ @param label the benchmark's label, for the message
/ @param tz a zone of bench_zones other than UTC
/ @param times timestamps
/ @return null
/ @throws error naming the benchmark, the zone and the first instant before its rule
/ @private
.qf.exec.bench_zone_covers:{[label;tz;times]
    times:(),times;
    early:(not null times) and (`year$times)<.qf.exec.bench_zone_since tz;
    if[any early; '(label,": ",string[tz],"'s daylight rule holds only from ",string[.qf.exec.bench_zone_since tz],", got ",string first times where early)]};

/ A UTC instant on a zone's wall clock.
/ @param label the caller's label, for the refusal
/ @param tz a zone of bench_zones
/ @param times UTC timestamps
/ @return the local timestamps, aligned
/ @throws error when an instant is before the zone's daylight rule
/ @eg .qf.exec.bench_zone_local["bench_fixing";`$"Europe/London";2026.01.15D16:00 2026.07.15D15:00]  -> 2026.01.15D16:00:00.000000000 2026.07.15D16:00:00.000000000
.qf.exec.bench_zone_local:{[label;tz;times]
    if[tz=`UTC; :times];
    .qf.exec.bench_zone_covers[label;tz;times];
    w:.qf.exec.bench_zone_daylight[tz;`year$times];
    times+(.qf.exec.bench_zone_std tz)+?[(times>=w 0) and times<w 1;0D01:00;0D]};

/ A zone's wall-clock time as a UTC instant. On the two change days a time in the hour the clock skips or repeats has
/ no single instant; it is read by the rule in force at its standard-time reading (a repeated hour is read as standard
/ time). A fixing or a roll is never in that hour.
/ @param label the caller's label, for the refusal
/ @param tz a zone of bench_zones
/ @param times local timestamps
/ @return the UTC timestamps, aligned
/ @throws error when an instant is before the zone's daylight rule
/ @eg .qf.exec.bench_zone_utc["bench_fixing";`$"America/New_York";2026.01.15D17:00 2026.07.15D17:00]  -> 2026.01.15D22:00:00.000000000 2026.07.15D21:00:00.000000000
.qf.exec.bench_zone_utc:{[label;tz;times]
    if[tz=`UTC; :times];
    std:times-.qf.exec.bench_zone_std tz;
    .qf.exec.bench_zone_covers[label;tz;std];
    w:.qf.exec.bench_zone_daylight[tz;`year$std];
    std-?[(std>=w 0) and std<w 1;0D01:00;0D]};

/ The param that names a time zone, refused by name when it is not one of bench_zones.
/ @param name the benchmark
/ @param q its merged params
/ @param k the param
/ @return the zone
/ @throws error when it is not one of bench_zones
/ @private
.qf.exec.bench_zone_param:{[name;q;k] .qf.util.param_choice[`bench;name;q;k;.qf.exec.bench_zones]};

/ The params that name a session start and its zone, refused when the start is not a time of day or the zone unknown.
/ @param name the benchmark
/ @param q its merged params
/ @return a dictionary at (the time of day), tz (session_tz, the zone it is read in) and label (for a refusal)
/ @throws error when session_start is not a timespan in [0D, 1D), or session_tz is not one of bench_zones
/ @private
.qf.exec.bench_session_start:{[name;q]
    s:q`session_start;
    if[not $[-16h=type s; (s>=0D) and s<1D; 0b]; '("bench_",string[name],": param session_start must be a time of day, a timespan from 0D up to but not including 1D")];
    `at`tz`label!(s;.qf.exec.bench_zone_param[name;q;`session_tz];"bench_",string name)};

/ The session each UTC instant falls in, its session start read on its zone's clock: bench_session on local time.
/ @param times UTC timestamps
/ @param start a bench_session_start dictionary
/ @return a date vector
/ @private
.qf.exec.bench_zoned_session:{[times;start] .qf.exec.bench_session[.qf.exec.bench_zone_local[start`label;start`tz;times];start`at]};

/ The UTC instant a session opens, its start read on its zone's clock: bench_session_open, converted to UTC.
/ @param session a session's date label, or a vector of them
/ @param start a bench_session_start dictionary
/ @return the opening instants, UTC
/ @private
.qf.exec.bench_zoned_open:{[session;start] .qf.exec.bench_zone_utc[start`label;start`tz;.qf.exec.bench_session_open[session;start`at]]};

\d .
