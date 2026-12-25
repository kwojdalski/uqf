/ lob.q - the order-book (lob_) family's shared sweep (.qf.mkt, #3125).
/ .
/ ONE SWEEP FOR BOTH LADDER KINDS. A book's ladder is either
/ .
/   additive     an exchange book: each level is a slice, so a size Q sweeps the
/                levels best first and pays their size-weighted average; depth is
/                the sum of the sizes
/   full_amount  an FX LP ladder: each level is a price for its WHOLE size, so Q is
/                dealt at the first (best) level whose size is at least Q; depth
/                is the largest size, never a sum, which would count one
/                provider's liquidity several times
/ .
/ Which kind a market_data source is, is the source's fact, declared once in the
/ ETL (.qetl.venue.ladder_of); this file takes the kind as an argument and knows
/ nothing of sources. It is pure: no I/O, no globals read but its own vocabulary.
/ .
/ BUILT ONCE PER SIDE. lob_ladder validates and flattens one side of a column of
/ books - one ladder per book, best level first - and cumulates it once; lob_sweep
/ then prices any size against it in a handful of vector operations. So every
/ per-book feature that needs the cost of size Q, the VWAP to Q, whether Q fills,
/ or the depth reads one ladder, and two features never sweep differently.
/ .
/ WHAT IS A LEVEL. A level is usable when .qf.mkt.level_ok says so (price and size
/ both positive and finite); any other level counts as zero size. A side that is
/ not a pair of equal-length lists, or whose usable levels are not best first
/ (bids falling, asks rising; equal prices are fine), is an EMPTY side: nothing
/ fills, never an error and never a guess.

\d .

/ The ladder kinds the sweep knows.
.qf.mkt.lob_kinds:`additive`full_amount

/ Private: the index of the first flagged level of each of n books, null for a
/ book with none. rid is the ascending book id of each flattened level.
/ @param rid the book of each level, ascending
/ @param flag a boolean per level
/ @param n how many books
/ @return a long per book, an index into the flattened levels, null where none is flagged
/ @eg .qf.mkt.lob_first_flagged[0 0 1 1;0101b;3]  ->  1 3 0N
/ @private
.qf.mkt.lob_first_flagged:{[rid;flag;n] w:where flag; w (rid w)?til n}

/ Private: the usable levels of one side of a column of books, flattened as (rid;
/ p; z) - each level's book, price and size. A level that is not level_ok is
/ dropped (zero size); so is every level of a book whose side is ragged, or whose
/ usable levels are not best first.
/ @param book_side bid or ask
/ @param prices one price ladder per book
/ @param sizes one size ladder per book
/ @return (rid;p;z)
/ @eg .qf.mkt.lob_levels[`ask;(1.1 0n 1.2;1.2 1.1);(1 1 1f;1 1f)]  ->  (0 0;1.1 1.2;1 1f)
/ @private
.qf.mkt.lob_levels:{[book_side;prices;sizes]
    u:.qf.mkt.lob_usable[prices;sizes];
    keep:not u[0] in .qf.mkt.lob_unordered[book_side;u 0;u 1];
    u@\:where keep}

/ Private: the levels of one side of a column of books that are level_ok, flattened as (rid; p; z); every level of a
/ ragged side is dropped. lob_levels' first step, and market_data's publish check's.
/ @param prices one price ladder per book
/ @param sizes one size ladder per book
/ @return (rid;p;z)
/ @eg .qf.mkt.lob_usable[(1.1 0n 1.2;1.2 1.1);(1 1 1f;1 1f)]  ->  (0 0 1 1;1.1 1.2 1.2 1.1;1 1 1 1f)
/ @private
.qf.mkt.lob_usable:{[prices;sizes]
    shaped:((type each prices)>=0) and (type each sizes)>=0;
    ok:shaped and (count each prices)=count each sizes;
    cnt:?[ok;count each prices;0];
    p:"f"$raze prices where ok;
    z:"f"$raze sizes where ok;
    rid:where cnt;
    valid:.qf.mkt.level_ok[p;z];
    (rid where valid;p where valid;z where valid)}

/ Private: the books whose usable levels are not best first: a later bid above an earlier one, or a later ask below.
/ @param book_side bid or ask
/ @param rid each usable level's book, as lob_usable gives it
/ @param p each usable level's price
/ @return the distinct books
/ @eg .qf.mkt.lob_unordered[`ask;0 0 1 1;1.1 1.2 1.2 1.1]  ->  ,1
/ @private
.qf.mkt.lob_unordered:{[book_side;rid;p]
    if[2>count p; :`long$()];
    later:1_p;
    earlier:(neg 1)_p;
    same_book:(1_rid)=(neg 1)_rid;
    unordered:same_book and $[book_side=`ask; later<earlier; later>earlier];
    distinct rid 1+where unordered}

/ One side of a column of books, ready to sweep: the usable levels flattened with
/ the book each belongs to and cumulated once.
/ .
/ The dictionary holds, per book: fa (1b for a full_amount ladder), levels (how many
/ usable levels), top (the largest usable size, 0 when none) and depth (the size the
/ book shows: the sum of its usable sizes when additive, its largest when
/ full_amount); and, per flattened level: rid (its book), p, z (price and size), cum
/ and notional (the size and size*price cumulated within its book). starts is the
/ index of each book's first level.
/ @param book_side bid or ask: which way best first runs (bids fall, asks rise)
/ @param prices one price ladder per book, best level first
/ @param sizes one size ladder per book, aligned to prices
/ @param kind additive or full_amount: one for every book, or one per book
/ @return a dictionary, as described
/ @throws error when book_side is not bid or ask, prices and sizes do not hold one ladder per book, or a kind is not additive or full_amount (a null kind is a ladder nobody declared)
/ @eg (.qf.mkt.lob_ladder[`ask;(1.1001 1.1002;1.1001 1.1002);(1e6 2e6;1e6 2e6);`additive`full_amount])`depth  ->  3e6 2e6
.qf.mkt.lob_ladder:{[book_side;prices;sizes;kind]
    if[not (-11h=type book_side) and book_side in `bid`ask; '"lob_ladder: book_side must be bid or ask"];
    n:count prices;
    if[not n=count sizes; '"lob_ladder: prices and sizes must hold one ladder per book, got ",string[n]," and ",string count sizes];
    kinds:$[-11h=type kind; n#kind; kind];
    if[not (11h=type kinds) and n=count kinds; '"lob_ladder: kind must be one symbol or one per book (",string[n],")"];
    bad:distinct kinds except .qf.mkt.lob_kinds;
    if[count bad; '"lob_ladder: kind must be additive or full_amount, got ",", " sv {$[null x; "null (an undeclared ladder)"; string x]} each bad];
    fa:kinds=`full_amount;
    lv:$[n=0; (`long$();`float$();`float$()); .qf.mkt.lob_levels[book_side;prices;sizes]];
    rid:lv 0;
    p:lv 1;
    z:lv 2;
    starts:rid binr til n;
    by_book:starts cut z;
    top:0f|"f"$max each by_book;
    depth:?[fa;top;"f"$sum each by_book];
    `side`n`fa`levels`top`depth`starts`rid`p`z`cum`notional!(book_side;n;fa;"j"$count each by_book;top;depth;starts;rid;p;z;
        "f"$raze sums each by_book;"f"$raze sums each starts cut z*p)}

/ Private: an additive sweep of every book, as (avg_price; filled; full; worst;
/ levels), each a vector over the books.
/ @param ladder one side, from lob_ladder
/ @param qv the size per book
/ @return the five vectors
/ @eg first .qf.mkt.lob_sweep_additive[.qf.mkt.lob_ladder[`ask;enlist 1.1 1.2;enlist 1 1f;`additive];enlist 2f]  ->  ,1.15
/ @private
.qf.mkt.lob_sweep_additive:{[ladder;qv]
    starts:ladder`starts;
    p:ladder`p;
    cum:ladder`cum;
    before:cum-ladder`z;
    consumed:0f|(qv[ladder`rid]&cum)-before;
    filled:"f"$sum each starts cut consumed;
    spent:"f"$sum each starts cut consumed*p;
    touched:"j"$sum each starts cut consumed>.qf.mkt.sweep_residue*qv ladder`rid;
    / an additive sweep consumes a prefix of its book, so its last level is starts+touched-1
    last_touched:starts+(touched-1);
    (?[filled>0f;spent%filled;0n];filled;filled>=qv;?[touched>0;p last_touched;0n];touched)}

/ Private: a full-amount sweep of every book, as (avg_price; filled; full; worst;
/ levels): the first level that covers q, else the largest level, not full.
/ @param ladder one side, from lob_ladder
/ @param qv the size per book
/ @return the five vectors
/ @eg first .qf.mkt.lob_sweep_full[.qf.mkt.lob_ladder[`ask;enlist 1.1 1.2;enlist 1 2f;`full_amount];enlist 2f]  ->  ,1.2
/ @private
.qf.mkt.lob_sweep_full:{[ladder;qv]
    n:ladder`n;
    rid:ladder`rid;
    z:ladder`z;
    top:ladder`top;
    first_fit:.qf.mkt.lob_first_flagged[rid;z>=qv rid;n];
    fits:not null first_fit;
    biggest:.qf.mkt.lob_first_flagged[rid;z=top rid;n];
    pick:?[fits;first_fit;biggest];
    dealt:(ladder`p) pick;
    (dealt;?[fits;qv;top];fits;dealt;"j"$not null pick)}

/ What a sweep of size q gets on each book of a ladder lob_ladder built.
/ .
/   additive     the levels are consumed best first until q is filled or the book
/                runs out: avg_price is the size-weighted average of what filled,
/                worst the last level touched, levels how many were touched
/   full_amount  q is dealt at the first level whose size is at least q; when none
/                is, the best that can be had is the largest level, so avg_price is
/                its price and filled its size, and q is not full
/ .
/ price is the cost of the WHOLE q: avg_price when full, null otherwise - "VWAP to
/ Q", null when the book cannot fill it. A book with nothing usable on the side is
/ (null; null; 0; 0b; null; 0). A level whose size is exactly q, or a cumulative
/ size exactly q, fills.
/ @param ladder one side, from lob_ladder
/ @param q the size: one for every book, or one per book; each positive and finite
/ @return a table, one row per book: price, avg_price, filled, full, worst, levels
/ @throws error when q is not one size or one per book, or a size is not positive and finite
/ @eg exec price from .qf.mkt.lob_sweep[.qf.mkt.lob_ladder[`ask;enlist 1.1001 1.1002;enlist 1e6 2e6;`additive];2e6]  ->  ,1.10015
/ @eg exec price from .qf.mkt.lob_sweep[.qf.mkt.lob_ladder[`ask;enlist 1.1001 1.1002;enlist 1e6 2e6;`full_amount];2e6]  ->  ,1.1002
.qf.mkt.lob_sweep:{[ladder;q]
    n:ladder`n;
    qv:"f"$($[0>type q; n#q; q]);
    if[not n=count qv; '"lob_sweep: q must be one size or one per book (",string[n],"), got ",string count qv];
    if[not all (qv>0f) and qv<0w; '"lob_sweep: every q must be positive and finite"];
    fa:ladder`fa;
    none:(n#0n;n#0f;n#0b;n#0n;n#0);
    add:$[all fa; none; .qf.mkt.lob_sweep_additive[ladder;qv]];
    full:$[any fa; .qf.mkt.lob_sweep_full[ladder;qv]; none];
    r:{[fa;x;y] ?[fa;x;y]}[fa]'[full;add];
    ([] price:?[r 2;r 0;0n]; avg_price:r 0; filled:r 1; full:r 2; worst:r 3; levels:r 4)}

/ ---- THE FEATURE FAMILY: .qf.mkt.lob_<name>[w;p] ----
/ .
/ ONE CONTRACT, the volatility family's (volatility.q) with three differences
/ that books force. Every feature is .qf.mkt.lob_<name>[w;p]:
/ .
/   w  one instrument's books from one venue, ordered by time, in the vocabulary
/      .qf.mkt.lob_columns: lob_book's output, the touch (time mid bid ask
/      bid_size ask_size, by .qf.mkt.top_sides' rule), the four ladders and
/      `ladder`, each book's ladder kind (additive or full_amount), which the
/      caller fills because this library cannot look a source up. The first row
/      may be the OPENING book, stamped at or before `start`: the book in force
/      when the window opened.
/   p  a dictionary or (::), the registry's defaults laid under it. Every feature
/      takes start and end (the window's bounds; null is the window's first and
/      last time, but the job always passes them) and max_age (a book older than
/      this describes nothing); a state feature takes agg.
/   returns one float in the registry's unit, null when the window cannot
/      support it. A structural mistake always throws, whatever the window.
/ .
/ The differences from the volatility family, each a place copying it would be
/ wrong: (1) TIME, not rows. A state feature is a value per book, reduced over
/ [start, end] by lob_agg, and each book weighs its time in force
/ (lob_durations), bounded by the window's own start and end rather than its
/ first and last row; (2) support is COVER, the share of the window with a
/ two-sided, non-stale book (lob_thin), not a row count - one book that stood
/ all window is full support; (3) an ABSENT level is zero size, never a null,
/ before any depth or imbalance is taken (lob_marginal), and a one-sided book
/ has a null spread that the quality features count.
/ .
/ COMPUTED ONCE, REDUCED PER WINDOW. A state feature's value per book does not
/ depend on the window, so lob_series computes it once over the longest window
/ and lob_reduce reduces it under each shorter window's start: a book wholly
/ before that start weighs nothing, and the newest such book is the shorter
/ window's opening book. A flow or window feature reads its bounds, so it too
/ runs on the longest window's rows with a shorter start.

/ The column vocabulary a lob window may use and a registry row may need.
.qf.mkt.lob_columns:`time`mid`bid`ask`bid_size`ask_size`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder

/ What a feature is: a value per book reduced by an agg (state), a value of the
/ transitions between consecutive books (flow), or a statistic of the whole
/ window (window).
.qf.mkt.lob_measure_kinds:`state`flow`window

/ How a state feature's values per book become one number per window.
.qf.mkt.lob_aggs:`twa`last`mean`min`max`p95

/ The units a feature may return.
.qf.mkt.lob_units:`bps`price`size`ratio`share`count`rate_per_s`seconds`bps_per_size

/ The params every feature declares: the window's bounds and the age past which a book is stale.
.qf.mkt.lob_window_defaults:`start`end`max_age!(0Np;0Np;.qf.mkt.reference_max_age)

/ The registry: one row per feature, keyed by name. Rows are added by lob_register, next to each feature.
.qf.mkt.lob_measures:([name:`symbol$()] kind:`symbol$(); needs:(); defaults:(); agg:`symbol$(); aggs:(); min_obs:`long$(); min_cover:`float$(); unit:`symbol$(); fn:`symbol$(); series:`symbol$())

/ Private: a feature's default agg and allowed aggs, from its spec: a state
/ feature's default twa and every lob_agg unless stated; none and none for the others.
/ @param who the message prefix
/ @param spec the spec
/ @param state 1b for a state feature
/ @return (agg;aggs)
/ @throws error when the aggs are not lob_aggs or the agg is not one of them
/ @private
.qf.mkt.lob_register_aggs:{[who;spec;state]
    if[not state; :(`none;`symbol$())];
    aggs:$[`aggs in key spec; (),spec`aggs; .qf.mkt.lob_aggs];
    agg:$[`agg in key spec; spec`agg; `twa];
    if[not (11h=type aggs) and (0<count aggs) and all aggs in .qf.mkt.lob_aggs; '(who,"aggs must be a non-empty list of ",", " sv string .qf.mkt.lob_aggs)];
    if[not agg in aggs; '(who,"agg must be one of its aggs")];
    (agg;aggs)};

/ Private: refuse a spec whose defaults are not a symbol-keyed dictionary, whose
/ min_obs is not a non-negative long or whose min_cover is not a float from 0 to 1.
/ @param who the message prefix
/ @param spec the spec
/ @return null
/ @throws error naming the field
/ @private
.qf.mkt.lob_register_support:{[who;spec]
    own:spec`defaults;
    if[not 99h=type own; '(who,"defaults must be a dictionary")];
    if[not (11h=type key own) or 0=count own; '(who,"defaults must be keyed by symbols")];
    if[not (-7h=type spec`min_obs) and (spec`min_obs)>=0; '(who,"min_obs must be a non-negative long")];
    cover:spec`min_cover;
    if[not (-9h=type cover) and (cover>=0f) and cover<=1f; '(who,"min_cover must be a float from 0 to 1")];
    };

/ Register a feature: refuse a row whose shape is wrong, then add it (replacing a
/ row of the same name, so a reload is idempotent). The window's params (start,
/ end, max_age) and, for a state feature, agg are laid under its own defaults.
/ @param spec a dictionary of name, kind, needs, defaults, min_obs (the fewest books in force), min_cover (the least share of the window with a two-sided fresh book, 0 to 1), unit; optionally agg and aggs (a state feature only; default twa and every lob_agg), fn (default `.qf.mkt.lob_<name>) and series (a state feature only; default `.qf.mkt.lob_<name>_series, its value per book)
/ @return the name
/ @throws error naming the field that is wrong
/ @eg .qf.mkt.lob_register enlist[`name]!enlist `x  -> throws
.qf.mkt.lob_register:{[spec]
    if[not 99h=type spec; '"lob_register: spec must be a dictionary"];
    absent:`name`kind`needs`defaults`min_obs`min_cover`unit except key spec;
    if[count absent; '"lob_register: spec lacks ",", " sv string absent];
    name:spec`name;
    if[not -11h=type name; '"lob_register: name must be a symbol"];
    who:"lob_register: ",string[name],": ";
    kind:spec`kind;
    if[not kind in .qf.mkt.lob_measure_kinds; '(who,"kind must be one of ",", " sv string .qf.mkt.lob_measure_kinds)];
    state:kind=`state;
    if[(not state) and any `agg`aggs`series in key spec; '(who,"only a state feature has an agg, aggs or series")];
    if[not (spec`unit) in .qf.mkt.lob_units; '(who,"unit must be one of ",", " sv string .qf.mkt.lob_units)];
    needs:(),spec`needs;
    if[not all needs in .qf.mkt.lob_columns; '(who,"needs outside the vocabulary: ",", " sv string needs except .qf.mkt.lob_columns)];
    .qf.mkt.lob_register_support[who;spec];
    own:spec`defaults;
    cover:spec`min_cover;
    ag:.qf.mkt.lob_register_aggs[who;spec;state];
    agg:ag 0;
    aggs:ag 1;
    fn:$[`fn in key spec; spec`fn; `$".qf.mkt.lob_",string name];
    series:$[`series in key spec; spec`series; state; `$".qf.mkt.lob_",string[name],"_series"; `];
    defaults:.qf.mkt.lob_window_defaults,$[state; enlist[`agg]!enlist agg; ()!()],own;
    `.qf.mkt.lob_measures upsert (name;kind;needs;defaults;agg;aggs;spec`min_obs;cover;spec`unit;fn;series);
    name};

/ The registry row of a feature, as a dictionary.
/ @param fn_name the caller's name, for the message
/ @param name the feature, without the lob_ prefix
/ @return the row
/ @throws error when the feature is not registered
/ @eg .qf.mkt.lob_row[`lob_measure;`spread_bps]`unit  -> `bps
.qf.mkt.lob_row:{[fn_name;name]
    registered:(key .qf.mkt.lob_measures)`name;
    if[not name in registered;
        '(string fn_name),": unknown feature `",string[name]," - registered: ",", " sv string registered];
    .qf.mkt.lob_measures name};

/ The start of every feature: refuse a bad window or params, and return the params
/ with the declared defaults laid under them and the bounds resolved (a null start
/ or end is the window's first or last time). A param must have the type of its
/ default; max_age must be a positive timespan, agg one of the row's aggs, and end
/ not before start.
/ @param name the feature
/ @param w the window
/ @param p the params, or (::)
/ @return the merged params
/ @throws error naming the missing column, the unordered window, the unknown param, the param of the wrong type or value
/ @eg .qf.mkt.lob_params[`spread_bps;.qf.demo.lob_window`additive;::]`agg  -> `twa
.qf.mkt.lob_params:{[name;w;p]
    label:"lob_",string name;
    row:.qf.mkt.lob_row[`$label;name];
    if[not .Q.qt w; '(label,": w must be a table")];
    if[99h=type w; '(label,": w must be an unkeyed table, not a keyed one (0! w)")];
    .qf.util.require_cols[`$label;`w;w;distinct `time,row`needs];
    t:w`time;
    if[not all (1_t)>=(neg 1)_t; '(label,": w must be ordered by time")];
    / the max_age default is the one staleness policy, read now - not the value .qf.mkt.reference_max_age held at load (#3388)
    defaults:row`defaults;
    if[`max_age in key defaults; defaults[`max_age]:.qf.mkt.reference_max_age];
    merged:.qf.util.resolve_opts[`$label;p;defaults];
    given:$[(::)~p; `symbol$(); key p];
    bad:given where not {[d;p;k] .qf.util.param_type_ok[d k;p k]}[row`defaults;p] each given;
    if[count bad; '(label,": param ",(", " sv string bad)," has the wrong type - it must have the type of its default")];
    .qf.util.param_span[`lob;name;merged;`max_age];
    if[`state=row`kind; .qf.util.param_choice[`lob;name;merged;`agg;row`aggs]];
    if[null merged`start; merged[`start]:$[count t; first t; 0Np]];
    if[null merged`end; merged[`end]:$[count t; last t; 0Np]];
    if[(not null merged`start) and (not null merged`end) and merged[`end]<merged`start;
        '(label,": param end must not be before start")];
    merged};

/ The end of every feature: one float atom. Anything else is a defect, refused by name.
/ @param name the feature, without the lob_ prefix
/ @param v the feature's value
/ @return v as a float atom
/ @throws error when v is not a numeric atom
/ @private
.qf.mkt.lob_finish:{[name;v]
    if[not (0>type v) and (abs type v) in 1 4 5 6 7 8 9h; '("lob_",string[name],": returned a non-atom or non-numeric value - a feature returns one float")];
    `float$v};

/ The window's length in seconds, null when a bound is null.
/ @param q merged params with start and end
/ @return a float
/ @private
.qf.mkt.lob_length:{[q] 1e-9*"f"$((q`end)-q`start)};

/ Which books describe the window: the opening book (the newest at or before
/ start) and every book in (start, end].
/ @param w the window
/ @param q merged params with start and end
/ @return a boolean per book
/ @eg .qf.mkt.lob_in_force[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 1111b
.qf.mkt.lob_in_force:{[w;q]
    if[99h=type w; '"lob_in_force: w must be an unkeyed table, not a keyed one (0! w)"];
    t:w`time;
    if[(null q`start) or null q`end; :(count t)#0b];
    inside:(t>q`start) and t<=q`end;
    before:where t<=q`start;
    $[count before; @[inside;last before;:;1b]; inside]};

/ Each book's time in force within the window, in seconds: from the later of its
/ own time and start to the earliest of the next book's time, end and its own
/ time plus max_age. So the opening book counts from start, the last book counts
/ to end (not to its own time), and a book older than max_age stops counting: the
/ ONE weight every time-weighted feature uses.
/ @param w the window
/ @param q merged params with start, end and max_age
/ @return a float per book, zero for a book outside the window
/ @eg .qf.mkt.lob_durations[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`max_age]!enlist 0D00:00:05]  -> 3 3 2 2f
.qf.mkt.lob_durations:{[w;q]
    if[99h=type w; '"lob_durations: w must be an unkeyed table, not a keyed one (0! w)"];
    t:w`time;
    n:count t;
    if[(0=n) or (null q`start) or null q`end; :n#0f];
    nxt:(1_t),q`end;
    / 0Wn (or any max_age past the clock) is no limit: t+max_age would wrap. A null time is below every
    / span, so without its own test it would read as no limit too; it keeps its null cap, and no duration
    age_cap:?[(not null t) and (q`max_age)>0Wp-t;0Wp;t+q`max_age];
    hi:(q`end)&nxt&age_cap;
    lo:(q`start)|t;
    0f|1e-9*"f"$(hi-lo)};

/ Reduce values per book to one number. twa weighs each book by its time in
/ force; mean, min, max and p95 (nearest rank) weigh every book in force equally;
/ last is the value of the last book, the one in force at end, null when that
/ book has no duration (stale). A null value and a book of no duration are left
/ out of all but last.
/ @param agg twa, last, mean, min, max or p95
/ @param x the values, one per book, in time order, ending with the book in force at end
/ @param dur each book's time in force (lob_durations)
/ @return a float, null when no book has a value and a duration
/ @throws error when agg is not one of lob_aggs, or x and dur are not aligned
/ @eg .qf.mkt.lob_agg[`twa;2 4 0n 0;3 3 2 2f]  -> 2.25
.qf.mkt.lob_agg:{[agg;x;dur]
    if[not (-11h=type agg) and agg in .qf.mkt.lob_aggs; '"lob_agg: agg must be one of ",", " sv string .qf.mkt.lob_aggs];
    if[not (count x)=count dur; '"lob_agg: x and dur must hold one value per book"];
    x:"f"$x;
    / the last book must itself have been in force (dur>0): one older than max_age at window end is stale (#3538)
    if[agg=`last; :$[(count x) and last dur>0f; last x; 0n]];
    keep:(not null x) and dur>0f;
    v:x where keep;
    d:dur where keep;
    if[0=count v; :0n];
    if[agg=`twa; :(sum v*d)%sum d];
    if[agg=`mean; :avg v];
    if[agg=`min; :min v];
    if[agg=`max; :max v];
    s:asc v;
    s (ceiling 0.95*count s)-1};

/ The share of the window with a two-sided book that is not stale: the support
/ every feature is judged by (two_sided_coverage publishes it).
/ @param w the window
/ @param q merged params with start, end and max_age
/ @return a float from 0 to 1, null for a window of no length
/ @eg .qf.mkt.lob_cover[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`max_age]!enlist 0D00:00:05]  -> 0.8
.qf.mkt.lob_cover:{[w;q]
    len:.qf.mkt.lob_length q;
    if[not len>0f; :0n];
    dur:.qf.mkt.lob_durations[w;q];
    two:(not null w`bid) and not null w`ask;
    (sum dur where two)%len};

/ The share of the window with a two-sided book that is not stale and not crossed (bid over ask): the support a
/ spread feature is judged by. A crossed book counts against the cover like a one-sided one (#3340), where lob_cover
/ counts it as a book - so a window crossed for most of its length is thin, not the spread of its few valid seconds.
/ @param w the window
/ @param q merged params with start, end and max_age
/ @return a float from 0 to 1, null for a window of no length
/ @eg .qf.mkt.lob_cover_uncrossed[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`max_age]!enlist 0D00:00:05]  -> 0.8
.qf.mkt.lob_cover_uncrossed:{[w;q]
    len:.qf.mkt.lob_length q;
    if[not len>0f; :0n];
    dur:.qf.mkt.lob_durations[w;q];
    two:(not null w`bid) and not null w`ask;
    ok:two and not (w`bid)>w`ask;
    (sum dur where ok)%len};

/ The features whose value is null on a crossed book (a spread, or a cost from a crossed book's mid): their cover is lob_cover_uncrossed's.
.qf.mkt.lob_spread_features:`spread_bps`sweep_spread_bps`sweep_cost_bps

/ Is the window too thin for the feature: fewer books in force than its min_obs,
/ or less cover than its min_cover, or no bounds at all?
/ @param name the feature
/ @param w the window
/ @param q merged params
/ @return 1b when the feature is null
/ @private
.qf.mkt.lob_thin:{[name;w;q]
    row:.qf.mkt.lob_measures name;
    if[(null q`start) or null q`end; :1b];
    if[(sum .qf.mkt.lob_in_force[w;q])<row`min_obs; :1b];
    if[0f=row`min_cover; :0b];
    cover:$[name in .qf.mkt.lob_spread_features; .qf.mkt.lob_cover_uncrossed[w;q]; .qf.mkt.lob_cover[w;q]];
    $[null cover; 1b; cover<row`min_cover]};

/ A state feature's value for every book of the window, computed once: the part
/ of a state feature that does not depend on the window's bounds, so a job can
/ compute it over its longest window and reduce it under each shorter one.
/ @param name a state feature
/ @param w the window
/ @param p the params, or (::)
/ @return a float per book of w
/ @throws error when the feature is not a state feature, or as the feature's params
/ @eg .qf.mkt.lob_series[`spread_bps;.qf.demo.lob_window`additive;::]  -> 2 4 0n 0
.qf.mkt.lob_series:{[name;w;p]
    row:.qf.mkt.lob_row[`lob_series;name];
    if[not `state=row`kind; '"lob_series: ",string[name]," is a ",string[row`kind]," feature - only a state feature has a value per book"];
    q:.qf.mkt.lob_params[name;w;p];
    "f"$value[row`series][w;q]};

/ Reduce a state feature's values per book (lob_series) over the window p
/ bounds: null when the window is too thin, else lob_agg of the books in force,
/ each weighed by its time in force.
/ @param name a state feature
/ @param w the window the values were computed on
/ @param v the values, one per book of w
/ @param p the params, or (::), with this window's start and end
/ @return one float
/ @throws error when the feature is not a state feature, v is not one value per book, or as the feature's params
/ @eg .qf.mkt.lob_reduce[`spread_bps;.qf.demo.lob_window`additive;2 4 0n 0;.qf.demo.lob_span,enlist[`agg]!enlist `mean]  -> 2f
.qf.mkt.lob_reduce:{[name;w;v;p]
    row:.qf.mkt.lob_row[`lob_reduce;name];
    if[not `state=row`kind; '"lob_reduce: ",string[name]," is a ",string[row`kind]," feature - only a state feature is reduced"];
    q:.qf.mkt.lob_params[name;w;p];
    if[not (count v)=count w; '"lob_reduce: ",string[name],": v must hold one value per book of w"];
    if[.qf.mkt.lob_thin[name;w;q]; :0n];
    keep:.qf.mkt.lob_in_force[w;q];
    dur:(.qf.mkt.lob_durations[w;q]) where keep;
    / a book arriving exactly at end has no duration but is the one in force there: last asks whether the last book is
    / fresh at end (no older than max_age), not for a duration
    if[(q[`agg]=`last) and count dur; dur:(-1_dur),$[((q`end)-last (w`time) where keep)<=q`max_age; 1f; 0f]];
    .qf.mkt.lob_finish[name;.qf.mkt.lob_agg[q`agg;v where keep;dur]]};

/ The whole of a state feature: its values per book, reduced over the window.
/ @param name a state feature
/ @param w the window
/ @param p the params, or (::)
/ @return one float
/ @private
.qf.mkt.lob_state:{[name;w;p] .qf.mkt.lob_reduce[name;w;.qf.mkt.lob_series[name;w;p];p]};

/ The dispatcher: one feature over one window. Each feature validates through
/ lob_params, so a direct call is held to the same contract.
/ @param name the feature, without the lob_ prefix
/ @param w the window
/ @param p the params, or (::)
/ @return one float in the unit the registry declares, null when the window cannot support it
/ @throws error naming the feature, the column or the param
/ @eg .qf.mkt.lob_measure[`spread_bps;.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 2.25
.qf.mkt.lob_measure:{[name;w;p]
    row:.qf.mkt.lob_row[`lob_measure;name];
    value[row`fn][w;p]};

/ Is a registered feature's shape consistent with the vocabulary: the functions
/ exist, the needs, unit and kind are allowed, the default agg is one of its aggs?
/ @param name the feature
/ @return the problems, a list of strings, empty when none
/ @private
.qf.mkt.lob_problems:{[name]
    row:.qf.mkt.lob_row[`lob_problems;name];
    out:();
    if[not 100h=type @[value;row`fn;{0b}]; out,:enlist "fn ",string[row`fn]," is not defined"];
    state:`state=row`kind;
    if[state and not 100h=type @[value;row`series;{0b}]; out,:enlist "series ",string[row`series]," is not defined"];
    if[not all (row`needs) in .qf.mkt.lob_columns; out,:enlist "needs outside the vocabulary"];
    if[not (row`unit) in .qf.mkt.lob_units; out,:enlist "unit not allowed"];
    if[not (row`kind) in .qf.mkt.lob_measure_kinds; out,:enlist "kind not allowed"];
    if[state and not (row`agg) in row`aggs; out,:enlist "the default agg is not one of its aggs"];
    if[(not state) and not `none=row`agg; out,:enlist "a flow or window feature has an agg"];
    out};

/ The window of recorded books a feature reads: the books of x in (start, end],
/ the opening book (the newest at or before start) put first, through vol_book's
/ conversion (the touch by top_sides, the four ladders) with each book's ladder
/ kind carried. x is one instrument from one venue; its rows need not be sorted.
/ @param x books with the time column, bid_prices, bid_sizes, ask_prices, ask_sizes and ladder (additive or full_amount, per book)
/ @param tcol the column holding the instant a book is in force from, e.g. `source_time
/ @param start the window's start, null for none (then no opening book is picked)
/ @param end the window's end, null for none
/ @return the window: time, mid, bid, ask, bid_size, ask_size, bid_prices, bid_sizes, ask_prices, ask_sizes, ladder, ordered by time
/ @throws error when x lacks a column, start or end is not a timestamp, or end is before start
/ @eg count .qf.mkt.lob_book[([] t:2026.09.17D09:59:00 2026.09.17D09:59:58 2026.09.17D10:00:03; bid_prices:3#enlist enlist 99.99; bid_sizes:3#enlist enlist 1e6; ask_prices:3#enlist enlist 100.01; ask_sizes:3#enlist enlist 1e6; ladder:3#`additive);`t;2026.09.17D10:00:00;2026.09.17D10:00:10]  -> 2
.qf.mkt.lob_book:{[x;tcol;start;end]
    .qf.util.require_cols[`lob_book;`x;x;tcol,`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder];
    if[not (-12h=type start) and -12h=type end; '"lob_book: start and end must be timestamps, null for none"];
    if[(not null start) and (not null end) and end<start; '"lob_book: end must not be before start"];
    x:tcol xasc 0!x;
    t:x tcol;
    upto:$[null end; (count t)#1b; t<=end];
    inside:upto and $[null start; (count t)#1b; t>start];
    before:where upto and not inside;
    x:x $[count before; (last before),where inside; where inside];
    .qf.mkt.vol_book[x;tcol],'([] ladder:x`ladder)};

/ ---- the shared per-book blocks ----

/ Both sides of a window as lob_ladder builds them, with each book's own ladder kind.
/ @param w the window
/ @return `bid`ask!(ladder;ladder)
/ @private
.qf.mkt.lob_sides:{[w]
    kind:`symbol$.qf.mkt.plain_syms w`ladder;
    `bid`ask!(.qf.mkt.lob_ladder[`bid;w`bid_prices;w`bid_sizes;kind];.qf.mkt.lob_ladder[`ask;w`ask_prices;w`ask_sizes;kind])};

/ Each usable level's index within its book, 0 the best.
/ @param ladder one side, from lob_ladder
/ @return a long per flattened level
/ @eg .qf.mkt.lob_rank .qf.mkt.lob_ladder[`ask;(1.1 1.2;1.3 1.4 1.5);(1 1f;1 1 1f);`additive]  -> 0 1 0 1 2
.qf.mkt.lob_rank:{[ladder] (til count ladder`rid)-(ladder`starts) ladder`rid};

/ The size each usable level ADDS to its book: its own size on an additive
/ ladder; on a full-amount ladder, how far it raises the largest size of the
/ levels before it (none when it does not). So the sum of a book's marginal
/ sizes over any best-first run of levels is its depth there under either kind
/ - the sum when additive, the largest level when full_amount - and depth and
/ imbalance read one rule. An absent level adds nothing.
/ @param ladder one side, from lob_ladder
/ @return a float per flattened level
/ @eg .qf.mkt.lob_marginal .qf.mkt.lob_ladder[`ask;2#enlist 1.1 1.2 1.3;2#enlist 1 3 2f;`additive`full_amount]  -> 1 3 2 1 2 0f
.qf.mkt.lob_marginal:{[ladder]
    z:ladder`z;
    raised:"f"$raze {deltas maxs x} each (ladder`starts) cut z;
    ?[(ladder`fa) ladder`rid;raised;z]};

/ A value per usable level, summed within each book: zero for a book with none.
/ @param ladder one side, from lob_ladder
/ @param v a value per flattened level
/ @return a float per book
/ @private
.qf.mkt.lob_by_book:{[ladder;v] "f"$sum each (ladder`starts) cut v};

/ Each book's depth over its best `levels` usable levels (marginal sizes, so the
/ largest level of a full-amount ladder).
/ @param ladder one side, from lob_ladder
/ @param levels how many levels
/ @return a float per book, 0 for an empty side
/ @private
.qf.mkt.lob_depth_levels:{[ladder;levels]
    m:.qf.mkt.lob_marginal ladder;
    .qf.mkt.lob_by_book[ladder;m*(.qf.mkt.lob_rank ladder)<levels]};

/ Each book's depth within `bps` basis points of its mid (marginal sizes), null
/ where the book has no mid.
/ @param ladder one side, from lob_ladder
/ @param mid the mid per book
/ @param bps the distance, in basis points of the mid
/ @return a float per book
/ @private
.qf.mkt.lob_depth_near:{[ladder;mid;bps]
    m:.qf.mkt.lob_marginal ladder;
    ref:mid ladder`rid;
    near:(not null ref) and (1e4*(abs (ladder`p)-ref)%ref)<=bps*1f+1e-9;
    d:.qf.mkt.lob_by_book[ladder;m*near];
    ?[null mid;0n;d]};

/ One side's usable levels per book, best first, as ladders of prices and of
/ marginal sizes: the book microstructure.q's primitives read, with every level
/ that is not usable gone and a full-amount ladder's sizes made additive.
/ @param ladder one side, from lob_ladder
/ @param levels how many levels to keep (0W for all)
/ @return (prices;sizes), one ladder per book each
/ @private
.qf.mkt.lob_clean:{[ladder;levels]
    keep:where (.qf.mkt.lob_rank ladder)<levels;
    starts:((ladder`rid) keep) binr til ladder`n;
    (starts cut (ladder`p) keep;starts cut (.qf.mkt.lob_marginal ladder) keep)};

/ The window's books in the quotes shape microstructure.q's Tier 2 functions
/ read: the clean ladders (lob_clean) of the best `levels` levels, a constant sym.
/ @param w the window
/ @param levels how many levels
/ @return a table time, sym, bid_prices, bid_sizes, ask_prices, ask_sizes
/ @private
.qf.mkt.lob_quotes:{[w;levels]
    s:.qf.mkt.lob_sides w;
    b:.qf.mkt.lob_clean[s`bid;levels];
    a:.qf.mkt.lob_clean[s`ask;levels];
    ([] time:w`time; sym:(count w)#`lob; bid_prices:b 0; bid_sizes:b 1; ask_prices:a 0; ask_sizes:a 1)};

/ The touch of every book as one-level ladders (an absent side a null level), the
/ shape microstructure.q's top-of-book primitives read.
/ @param w the window
/ @return (bid_prices;bid_sizes;ask_prices;ask_sizes)
/ @private
.qf.mkt.lob_touch:{[w] {enlist each x} each ("f"$w`bid;"f"$w`bid_size;"f"$w`ask;"f"$w`ask_size)};

/ A size param of a feature: positive and finite, refused by name otherwise - both by param_positive, which
/ refuses an infinity itself (its own check here could never be reached, #3265).
/ @param name the feature
/ @param q its merged params
/ @param k the param
/ @return the size, a float
/ @throws error when the param is null, not a number, not positive or infinite
/ @private
.qf.mkt.lob_size_param:{[name;q;k] .qf.util.param_positive[`lob;name;q;k]};

/ The price of sweeping `size` on one side of every book: the VWAP to size, null
/ where the side cannot fill it (lob_sweep's price).
/ @param w the window
/ @param book_side bid or ask
/ @param size the size, positive and finite
/ @return a float per book
/ @private
.qf.mkt.lob_vwap:{[w;book_side;size] exec price from .qf.mkt.lob_sweep[(.qf.mkt.lob_sides w) book_side;size]};

/ The books whose arrival is a transition inside the window: in (start, end],
/ with a book before them to compare against - and, for the first, an opening
/ book no older than max_age at start.
/ @param w the window
/ @param q merged params with start and end
/ @return the row indices
/ @private
.qf.mkt.lob_transitions:{[w;q]
    t:w`time;
    i:where (t>q`start) and t<=q`end;
    i:i where i>0;
    / the first transition compares with the opening book, which must be fresh at start: a day-old book describes nothing (#3538)
    before:t i-1;
    opening:before<=q`start;
    stale:(q[`start]-before)>q`max_age;
    i where not (opening and stale)};

\d .
