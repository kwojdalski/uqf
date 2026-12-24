/ book.q - reshape an incorrectly-ingested wide order book table (one
/ column per depth level, and identifier columns stored as strings
/ instead of symbols) into the vector-column book dict shape cross.q's
/ cross_book/cross_book_at_sizes and this file's sweep_price expect:
/ `bid_prices`bid_sizes`ask_prices`ask_sizes, each a level-0-first (best-
/ first) list per row.
/ .

\d .

/ A column as plain values: an enumeration (an HDB's sym, venue, ladder) is decoded by `value`, anything else
/ is returned as it is. `symbol$ of an enumeration is a 'type on KDB-X, and an enumeration never matches a plain
/ symbol key there; `value` of a plain symbol would evaluate a variable, so the type is checked first.
/ @param x a vector or an atom
/ @return x with its enumeration, if any, resolved
/ @private
.qf.mkt.plain_syms:{[x] $[(abs type x) within 20 76h; value x; x]};

/ Fold N per-level source columns into one vector-valued column, for each
/ group in level_groups. Each row of the resulting column holds the N
/ source values for that row, in the given column order - so level-0-first
/ ordering is the caller's responsibility (derive_level_groups builds that
/ order automatically from a naming convention; sort by hand otherwise).
/ Columns not mentioned in any group pass through untouched.
/ @param tbl the source table
/ @param level_groups dict target_col!ordered_source_cols - one entry per
/   group to fold, source columns listed in the desired fold order
/ @return tbl with each group's source columns replaced by one target_col
/ @eg .qf.mkt.fold_level_columns[tbl;(enlist `bid_prices)!(enlist `bid0`bid1)]
.qf.mkt.fold_level_columns:{[tbl;level_groups]
    target_cols:(key level_groups),(); tbl:0!tbl;
    i:0;
    while[i<count target_cols;
        target:target_cols i;
        source_cols:(level_groups target),();
        col_vectors:{[tbl;c] tbl c}[tbl;] each source_cols;
        folded:flip col_vectors;
        new_col_table:flip (enlist target)!enlist folded;
        tbl:tbl,'new_col_table;
        drop_cols:source_cols except enlist target;
        if[count drop_cols; tbl:![tbl;();0b;drop_cols]];
        i+:1];
    tbl};

/ Private: true if s starts with prefix - a plain substring compare, not
/ `like`, since `like`'s "_" wildcard would misfire on prefixes such as
/ "bid_px_".
/ @private
.qf.mkt.starts_with:{[prefix;s]
    prefix_len:count prefix;
    (prefix_len<=count s) and prefix~prefix_len#s};

/ Private: true if s is non-empty and every character is a decimal digit.
/ @private
.qf.mkt.all_digit_string:{[s] (0<count s) and all s in "0123456789"};

/ Private: the ordered source columns for one (prefix;target_col) naming
/ rule - see derive_level_groups.
/ @throws error if no column matches, or the matched levels aren't a contiguous 0..N-1 run
/ @private
.qf.mkt.sorted_source_cols_for_prefix:{[col_names;col_strs;prefix_target]
    prefix:prefix_target 0;
    prefix_len:count prefix;
    matches:.qf.mkt.starts_with[prefix;] each col_strs;
    suffixes:prefix_len _' col_strs;
    is_level_col:matches and .qf.mkt.all_digit_string each suffixes;
    matched_names:col_names where is_level_col;
    matched_suffixes:suffixes where is_level_col;
    levels:("I"$) each matched_suffixes;
    sort_order:iasc levels;
    sorted_names:matched_names sort_order;
    sorted_levels:levels sort_order;
    / Zero levels is the degenerate run: a typo'd prefix folded to a 0-row
    / column and book_from_wide_levels died on a bare 'length (#2546).
    if[0=count matched_names; '"derive_level_groups: prefix '",prefix,"' matches no column"];
    expected_levels:til count sorted_levels;
    if[not all sorted_levels=expected_levels;
        '"derive_level_groups: prefix '",prefix,"' levels are not contiguous 0..N-1, found ",(", " sv string sorted_levels)];
    sorted_names};

/ Derive a level_groups spec (target_col!ordered_source_cols, level-0-first)
/ from a table's column names, given a naming convention: a column matches
/ a (prefix;target_col) rule when its name starts with prefix and
/ everything after the prefix is digits (that remainder is the level
/ index) - so bid0..bid9 match prefix "bid", and Databento-style
/ bid_px_00..bid_px_09 match prefix "bid_px_". Columns that don't match
/ any rule this way are simply not part of that group; a name like
/ "bidSize0" does not match prefix "bid" (its remainder "Size0" is not
/ all digits), which is what keeps "bid" and "bidSize" groups from
/ colliding.
/ @param col_names the source table's column names
/ @param prefix_targets list of (prefix;target_col) pairs, e.g.
/   (("bid";`bid_prices);("bidSize";`bid_sizes);("ask";`ask_prices);("askSize";`ask_sizes))
/ @return dict target_col!ordered_source_cols, ready for fold_level_columns
/ @throws error if a prefix matches no column, or a group's parsed level
/   indices aren't a contiguous 0..N-1 run, naming the prefix and the levels found
/ @eg .qf.mkt.derive_level_groups[`bid0`bid1`bidSize0`bidSize1;enlist ("bid";`bid_prices)]
/ @eg .qf.mkt.derive_level_groups[`bid_px_00`bid_px_01`ask_px_00`ask_px_01;(("bid_px_";`bid_prices);("ask_px_";`ask_prices))]  -> Databento-style zero-padded prefixes, two rules at once
.qf.mkt.derive_level_groups:{[col_names;prefix_targets]
    col_names:col_names,();
    prefix_targets:prefix_targets,();
    col_strs:string col_names;
    targets:`symbol$();
    source_lists:();
    i:0;
    while[i<count prefix_targets;
        prefix_target:prefix_targets i;
        sorted_names:.qf.mkt.sorted_source_cols_for_prefix[col_names;col_strs;prefix_target];
        targets,:prefix_target 1;
        source_lists,:enlist sorted_names;
        i+:1];
    targets!source_lists};

/ Cast the named columns of tbl from string (cells are char vectors) to
/ symbol. A column already type 11h is left untouched, so re-running this
/ is idempotent. Uses `$` directly on a column of char-vector cells (it maps
/ over each cell automatically); a flat char column (10h, one char per row)
/ is split with `string` first so each char becomes its own symbol - see
/ kdb-q-conventions' string-vs-symbol gotcha.
/ @param tbl the table (already relevelled, if applicable)
/ @param sym_cols explicit list of column names to cast to symbol
/ @return tbl with sym_cols cast to symbol
/ @throws error naming any column in sym_cols that tbl does not have
/ @eg .qf.mkt.symbolize_columns[tbl;enlist `sym]
.qf.mkt.symbolize_columns:{[tbl;sym_cols]
    sym_cols:sym_cols,();
    / Refuse an absent column BY NAME. q does not agree with itself about
    / what indexing a missing column gives: on a plain table built from a
    / literal it is an empty float vector, so the cast threw a bare 'type
    / that named nothing; on the table fold_level_columns returns it is a
    / list of empty strings, so the assignment silently did NOTHING and
    / book_from_wide_levels handed back a table without the column it had
    / been asked to cast. Found by running this file's own @eg examples,
    / which passed `side to a table that has none.
    tbl:0!tbl;
    .qf.util.require_cols[`symbolize_columns;`tbl;tbl;sym_cols];
    i:0;
    while[i<count sym_cols;
        col:sym_cols i;
        c:tbl col;
        / A flat char vector (10h, one char per row) must be split into one
        / string per row first: `$ on the whole vector is a single symbol
        / that the amend would broadcast to every row.
        if[11h<>type c; tbl:@[tbl;col;:;`$ $[10h=type c; string c; c]]];
        i+:1];
    tbl};

/ Private: true if column col of tbl is a "string" column - its cells are
/ char vectors (type 10h each), not a symbol column. The column as a
/ whole is type 0h (a general list of char vectors), not 10h itself -
/ same gotcha as ccy_to_str.
/ @private
.qf.mkt.is_string_column:{[tbl;col] (count tbl col) and all 10h=type each tbl col};

/ Candidate identifier-like string columns that are LIKELY mis-typed and
/ should be symbols - advisory only, never applied automatically; run
/ symbolize_columns yourself on whichever candidates you accept. A string
/ column qualifies when either its name is in the caller-supplied
/ allowlist, or its distinct-value cardinality is low relative to row
/ count. Only run this on tables/columns you don't already know are large
/ free text - `distinct` is pathologically slow on huge, high-cardinality
/ vectors.
/ @param tbl the table to inspect
/ @param allowlist column names always flagged when present and string-typed, e.g. `sym`side`exchange`venue`ccy
/ @param cardinality_ratio flag a string column when (distinct count / row count) is below this ratio
/ @return list of column names likely to be mis-typed symbol columns
/ @eg .qf.mkt.candidate_symbol_columns[tbl;`sym`side;0.1]
.qf.mkt.candidate_symbol_columns:{[tbl;allowlist;cardinality_ratio]
    allowlist:allowlist,(); tbl:0!tbl;
    all_cols:cols tbl;
    row_count:count tbl;
    is_candidate:{[tbl;allowlist;cardinality_ratio;row_count;col]
        if[not .qf.mkt.is_string_column[tbl;col]; :0b];
        if[col in allowlist; :1b];
        if[row_count=0; :0b];
        distinct_ratio:(count distinct tbl col)%row_count;
        distinct_ratio<cardinality_ratio}[tbl;allowlist;cardinality_ratio;row_count;];
    all_cols where is_candidate each all_cols};

/ Fix an incorrectly-ingested wide order book table in one call: folds each
/ group of per-level columns into a single vector column (fold_level_columns),
/ then casts sym_cols from string to symbol (symbolize_columns). Does not
/ guess/auto-apply candidate_symbol_columns - detection is a separate,
/ explicitly-invoked helper the caller consults first.
/ @param tbl the incorrectly-shaped source table
/ @param level_groups dict target_col!ordered_source_cols (already
/   resolved - run derive_level_groups first, or build it by hand)
/ @param sym_cols explicit list of column names to cast string->symbol
/ @return the corrected table
/ @eg .qf.mkt.book_from_wide_levels[tbl;.qf.mkt.derive_level_groups[cols tbl;prefix_targets];enlist `sym]
.qf.mkt.book_from_wide_levels:{[tbl;level_groups;sym_cols]
    folded:.qf.mkt.fold_level_columns[tbl;level_groups];
    .qf.mkt.symbolize_columns[folded;sym_cols]};

/ Unfold list-valued level columns into one float column per level: the
/ inverse of fold_level_columns / book_from_wide_levels. Column c of n levels
/ becomes c_0 ... c_<n-1>, level 0 first, a book shallower than n padded with
/ nulls and a deeper one cut at n. Columns not named pass through.
/ @param tbl the table, one list per row in each of level_cols
/ @param level_cols the list columns to unfold (a symbol or symbols)
/ @param n levels to keep, or null for the deepest book in tbl (0 on an empty one)
/ @return tbl without level_cols, followed by the float level columns, typed on an empty tbl too
/ @throws error when a column of level_cols is not in tbl, or when n is 0 (or the deepest book is empty) and tbl has no other column
/ @eg cols .qf.mkt.wide_from_book_levels[([] sym:enlist `EURUSD; bid_prices:enlist 1.10 1.09);`bid_prices;2]  -> `sym`bid_prices_0`bid_prices_1
/ @eg (.qf.mkt.wide_from_book_levels[([] bid_prices:(1.10 1.09;enlist 1.08));`bid_prices;0N])`bid_prices_1  -> 1.09 0n
.qf.mkt.wide_from_book_levels:{[tbl;level_cols;n]
    level_cols:(),level_cols; tbl:0!tbl;
    .qf.util.require_cols[`wide_from_book_levels;`tbl;tbl;level_cols];
    if[null n; n:max 0,count each raze tbl level_cols];
    one:{[tbl;n;c]
        padded:{[n;r] n#(`float$r),n#0n}[n;] each tbl c;
        names:`$(string[c],"_"),/:string til n;
        names!$[count tbl; flip padded; n#enlist `float$()]};
    keep:(cols tbl) except level_cols;
    / a table with no column cannot be built on KDB-X (rank), so both engines refuse it alike
    if[(0=n) and 0=count keep; '"wide_from_book_levels: no level to unfold and no other column to keep - nothing to return"];
    if[0=n; :keep#tbl];
    wide:(,/) one[tbl;n;] each level_cols;
    $[count keep; (keep#tbl),'flip wide; flip wide]};

/ The best (level 0) item of each row's level list, as a float; null for an
/ empty list. The cheap read of the top of book: no widening.
/ @param lists a list of level lists, e.g. a table's bid_prices column
/ @return a float per row
/ @eg .qf.mkt.level0[(1.10 1.09;`float$();enlist 1.08)]  -> 1.1 0n 1.08
.qf.mkt.level0:{[lists] `float$$[count lists;{$[count x;first x;0n]} each lists;()]};

/ ------------------------------------------------------- SHARED BOOK MATHS
/ .
/ Arithmetic on a book's price and size levels that both synthetic cross
/ pricing (cross.q) and execution analytics (.qf.exec, microstructure.q) use. It lives
/ here, with the book's shape, so neither of those depends on the other for
/ it (#626).

/ Invert a multi-level depth ladder: BASE/QUOTE -> QUOTE/BASE. Prices
/ invert elementwise (order stays best-first automatically: inverting a
/ monotonic ladder reverses its sense exactly the way flipping ask<->bid
/ requires). Sizes rescale into the new base currency - a level of size
/ BASE units at price QUOTE/BASE is worth size*price QUOTE units, which
/ become the new base currency's size.
/ @param prices level prices, best-first
/ @param sizes level sizes in the ladder's own base currency, aligned to prices
/ @return (invertedPrices;rescaledSizes), still best-first
/ @eg .qf.mkt.invert_book_depth[1.1000 1.1002;1000000 1000000]  -> (0.9090909 0.9089256;1100000 1100200f)
.qf.mkt.invert_book_depth:{[prices;sizes]
    / int sizes times int prices wrapped at 32 bits: the product is taken in floats, as sweep_price promotes an int ladder
    (1%prices;("f"$sizes)*prices)};

/ The share of a sweep's size under which a level's consumed slice is float
/ rounding of the running sum, not a fill: 1e-13 is some 450 ulps of a double,
/ the room .qf.port.flat_relative gives a netting (#3519).
.qf.mkt.sweep_residue:1e-13;

/ Walk a stack of order book levels to price a sweep of target_size: the
/ blended price you'd get consuming best-to-worst levels until target_size
/ is filled or the book runs out. Pass the ask side (best/lowest price
/ first) to price a buy/sweep-the-offer, or the bid side (best/highest
/ price first) to price a sell/sweep-the-bid - this function doesn't care
/ which side it is, only that prices/sizes are already ordered best-first.
/ Levels that are not level_ok (null, non-positive or infinite price or size)
/ are skipped, so they count toward neither the fill nor the average (#1146).
/ @param prices level prices, best (most aggressive) first
/ @param sizes level sizes, same length as prices, aligned to the same levels
/ @param target_size the size you want to sweep
/ @return dict `avg_price`worst_price`filled_size`fully_filled - avg_price is
/   the size-weighted blended execution price (null if nothing filled),
/   worst_price is the price of the last level touched (the marginal fill,
/   null if nothing filled), filled_size is how much actually filled (may
/   be less than target_size if the book doesn't have enough depth), and
/   fully_filled is 1b iff filled_size>=target_size, and levels_used is the
/   indices, into the ORIGINAL (unfiltered) ladder, of the levels the sweep
/   consumed - so a caller can look up any parallel column (e.g. level
/   times) for exactly the levels that priced the fill (#1181)
/ @throws error if target_size is not positive, or prices/sizes differ in length
/ @eg .qf.mkt.sweep_price[1.1000 1.1002 1.1005;1000000 1000000 2000000;3000000]  -> `avg_price`worst_price`filled_size`fully_filled`levels_used!(1.100233;1.1005;3000000;1b;0 1 2)
.qf.mkt.sweep_price:{[prices;sizes;target_size]
    if[target_size<=0; '"sweep_price: size must be positive"];
    if[(count prices)<>count sizes; '"sweep_price: prices and sizes must be the same length"];
    / a withdrawn side stored as an untyped () is an empty float ladder: indexing a generic empty list by no levels gave 'type downstream
    if[0=count prices; prices:"f"$prices; sizes:"f"$sizes];
    / Integral infinities look finite after a float cast. Check them in the original ladder.
    usable:.qf.mkt.level_ok[prices;sizes];
    usable_idx:where usable;
    prices:prices usable_idx;
    sizes:sizes usable_idx;
    / An int ladder can hold more than an int in total. Cap before differencing
    / so a large next level cannot erase the size already filled.
    if[(type sizes) in 5 6h; sizes:"j"$sizes];
    cum_size:sums sizes;
    capped_cum:target_size&cum_size;
    consumed:deltas capped_cum;
    filled_size:sum consumed;
    notional:sum ("f"$consumed)*prices;
    avg_price:$[filled_size>0; notional%filled_size; 0n];
    / a slice that is float residue of the running sum (0.7+0.1 is one ulp short of 0.8) is no level touched
    / Scale by the actual fill: a large unfilled balance says nothing
    / about the size of a real trade. Fully consumed levels always count.
    residue:.qf.mkt.sweep_residue*filled_size;
    touched_idx:where (consumed>residue) or consumed=sizes;
    worst_price:$[count touched_idx; prices last touched_idx; 0n];
    fully_filled:filled_size>=target_size;
    levels_used:usable_idx touched_idx;
    `avg_price`worst_price`filled_size`fully_filled`levels_used!(avg_price;worst_price;filled_size;fully_filled;levels_used)};

/ sweep_price for a ladder whose levels are of two kinds (#3580): `additive
/ levels, whose sizes add up (a venue's depth), and `full levels, each a
/ quote for its whole size, alternatives to one another. The kinds NEVER mix
/ in one fill. The executable price for target_size is the better of the
/ sweep over the additive levels alone, if they hold it, and the best single
/ full level whose size is at least target_size. If neither holds it the
/ result is the additive sweep's shortfall, as sweep_price gives it.
/ @param book_side `bid or `ask - which side the ladder is swept for: a lower price is better on an ask, a higher one on a bid
/ @param prices level prices, best first
/ @param sizes level sizes, aligned
/ @param kinds `additive or `full per level, aligned
/ @param target_size the size to sweep
/ @return sweep_price's dict; levels_used indexes the ORIGINAL ladder
/ @throws error if book_side is not `bid or `ask, kinds is not aligned or holds a kind other than `additive`full, or sweep_price's own
/ @eg .qf.mkt.sweep_price_kinds[`ask;1.1000 1.1001;1e6 5e6;`additive`full;3e6]`avg_price  -> 1.1001
/ @eg .qf.mkt.sweep_price_kinds[`ask;1.1000 1.1001;1e6 5e6;`additive`additive;3e6]`avg_price  -> 1.100067
.qf.mkt.sweep_price_kinds:{[book_side;prices;sizes;kinds;target_size]
    if[not $[-11h=type book_side; book_side in `bid`ask; 0b]; '"sweep_price_kinds: book_side must be `bid or `ask, got ",.Q.s1 book_side];
    kinds:(),kinds;
    if[(count kinds)<>count prices; '"sweep_price_kinds: kinds must be one per level"];
    if[count bad:distinct kinds except `additive`full; '"sweep_price_kinds: a level kind is additive or full, not ",", " sv string bad];
    if[0=count prices; :.qf.mkt.sweep_price[prices;sizes;target_size]];
    add:where kinds=`additive;
    r:.qf.mkt.sweep_price[prices add;sizes add;target_size];
    r[`levels_used]:add r`levels_used;
    fits:where (kinds=`full) and (.qf.mkt.level_ok[prices;sizes]) and sizes>=target_size;
    if[0=count fits; :r];
    best:first fits;
    px:prices best;
    wins:$[not r`fully_filled; 1b; $[book_side=`ask; px<r`avg_price; px>r`avg_price]];
    $[wins; `avg_price`worst_price`filled_size`fully_filled`levels_used!(px;px;`float$target_size;1b;enlist best); r]};

/ Private: sweep a leg's oriented levels as oriented_levels returns them: a
/ third item is the per-level kinds, and sweeps by sweep_price_kinds.
/ @param book_side `bid or `ask
/ @param lvl (prices;sizes) or (prices;sizes;kinds)
/ @param target_size the size to sweep
/ @return sweep_price's dict
/ @private
.qf.mkt.sweep_levels:{[book_side;lvl;target_size]
    $[3=count lvl; .qf.mkt.sweep_price_kinds[book_side;lvl 0;lvl 1;lvl 2;target_size]; .qf.mkt.sweep_price[lvl 0;lvl 1;target_size]]};

/ Whether a book level is a price someone could deal at: its price and its
/ size both positive and finite. The ONE rule for it (#1021) - top_sides
/ takes level 0 by it, superbook its whole ladder, and market_data's publish
/ check refuses a book whose level 0 fails it - so no consumer decides it
/ for itself. Vectorised.
/ @param price level price(s)
/ @param size the matching size(s)
/ @return boolean, aligned
/ @eg .qf.mkt.level_ok[1.1 0 0w 1.1 1.1;1e6 1e6 1e6 0 0w]  ->  10000b
.qf.mkt.level_ok:{[price;size]
    positive:{[v]
        k:abs type v;
        if[k=0h; :.z.s each v];
        inf:$[k=7h;0W;k=6h;0Wi;k=5h;0Wh;0w];
        (0<v) & v<inf};
    positive[price] & positive[size]}

/ Each book's level-0 bid and ask: the ONE top-of-book extraction every
/ consumer of market_data prices from (#998). A side with an empty ladder is
/ null - that source withdrew it - and so is a level that is not a price by
/ level_ok (#1020, #1021): non-positive or infinite, or, where the rows
/ carry sizes, a non-positive or infinite size. Whether a book with a null
/ side is dropped (a mid needs both sides) or kept (a venue's other side
/ still counts across venues) is the consumer's choice; what counts as a
/ side is not.
/ @param x table with bid_prices and ask_prices list columns, best level
/   first, and optionally bid_sizes and ask_sizes
/ @return table bid, ask (float), aligned with x
/ @eg .qf.mkt.top_sides ([] bid_prices:(enlist 1.0849;`float$()); ask_prices:(enlist 1.0851;enlist 1.27))  ->  ([] bid:1.0849 0n; ask:1.0851 1.27)
.qf.mkt.top_sides:{[x]
    / a keyed book is read by its rows, as crossed_top's callers pass it: unkeyed, a column read gave a bare 'rank
    x:0!x;
    n:count x;
    bsz:$[`bid_sizes in cols x; x`bid_sizes; n#enlist enlist 1f];
    asz:$[`ask_sizes in cols x; x`ask_sizes; n#enlist enlist 1f];
    / one pass per side over every row: an empty ladder (typed, or a generic ()) is
    / given a null level 0 first, so indexing the first level never reaches past a row's end
    first_level:{[ladders]
        gap:where 0=count each ladders;
        lone:where 0>type each ladders;
        "f"$(@[@[ladders;lone;enlist];gap;:;(count gap)#enlist enlist 0n])[;0]};
    bid0:first_level x`bid_prices;
    ask0:first_level x`ask_prices;
    ([] bid:?[.qf.mkt.level_ok[bid0;first_level bsz];bid0;0n]; ask:?[.qf.mkt.level_ok[ask0;first_level asz];ask0;0n])};

/ Whether each book's top is CROSSED: its best bid strictly above its best ask.
/ The ONE rule for it (#1176) - the live market_data check (.qf.mkt), both
/ backfill quality gates and .qf.mkt.book_crossed all call it, so a book
/ cannot be valid through one path and a breach through another.
/ .
/ LOCKED (bid = ask) is NOT crossed. A locked book is a legitimate, common
/ state - venues publish it for an instant, and an aggregated superbook ladder
/ is locked whenever two venues touch - so refusing it would fail whole
/ backfill windows on real data. Crossed (bid > ask) is the data error: the
/ levels were paired wrong or mis-folded. A side with no usable level
/ (empty, null, non-positive or infinite price, by top_sides / level_ok) is
/ ABSENT, not wrong, so a one-sided book is never crossed - q orders a null
/ below every number, so `bid>ask` written directly calls it crossed (#546,
/ #734, #1148).
/ A level at a positive price but ZERO size is absent here as everywhere
/ (#1210): the table goes to top_sides whole, so when it carries bid_sizes and
/ ask_sizes the size half of level_ok applies, exactly as for sweep_price and
/ superbook. Only a table without the size columns is judged by price alone.
/ @param x table with bid_prices and ask_prices (a vector of vectors, one
/   best-first ladder per row) and, where the caller has them, bid_sizes and
/   ask_sizes - pass them
/ @return boolean per row, 1b iff both tops are usable and bid > ask
/ @eg .qf.mkt.crossed_top ([] bid_prices:(1.1005 1.1;1.1 1.1;1.1;`float$()); bid_sizes:(1e6 1e6;1e6 1e6;1e6;`float$()); ask_prices:(1.1000 1.2;1.1 1.2;`float$();1.2); ask_sizes:(1e6 1e6;1e6 1e6;`float$();1e6))  ->  1000b
.qf.mkt.crossed_top:{[x]
    t:.qf.mkt.top_sides[x];
    b:t`bid;
    a:t`ask;
    (not null b) & (not null a) & b>a};

\d .

/ Private: each row's sizes with a trailing run of nulls below level 0 as 0. Databento's backfill wrote 0 at a level with no price
/ and the live handler writes null there (eq_orderbook's contract), so history holds both; a null size with nothing defined
/ behind it is an undefined level and weighs nothing, as 0 does. A null with a size behind it stays null: that is bad data. These
/ readers see sizes and not prices, so the tail is the signal the price would have given - a bad null at the very end reads as 0
/ too. Level 0 is left alone: a null there is a side with no book (lob_imbalance_of's one-sided book is null by design), so an
/ entirely empty side is 0 in the old spelling and null in the new one.
/ @param sizes a vector of vectors, one level-0-first vector per row
/ @return sizes, floats where a row changed
/ @private
.qf.mkt.zero_tail:{[sizes]
    if[not any null raze sizes; :sizes];
    {[x] k:1|$[count w:where not null x; 1+last w; 0]; $[k>=count x; x; (`float$k#x),(count[x]-k)#0f]} each sizes};
