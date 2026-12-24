/ positions.q - a weighted-average-cost position tracker for an FX book,
/ plus per-currency exposure decomposition. Requires risk.q (pnl), ccy.q
/ (ccy_pair_legs/ccy_pair_symbol) and forwards.q (cross_book_at, for
/ ccy_exposure_in's cross-currency revaluation) to be loaded first.
/ .
/ Like every other module here, this is pure: the position book is an
/ explicit keyed table threaded in and out of each function, never a
/ hidden global - apply_fill returns the *updated* table rather than
/ mutating one in place. A live caller (e.g. a TorQ process subscribing to
/ a `trade` table) owns the actual mutable state itself, the same way
/ torq_cross_etl.q/torq_vectorize_etl.q wrap other uqf pure functions with
/ their own local state and glue.

\d .

/ An empty position book: one row per sym once opened, running signed
/ qty, volume-weighted average entry price of the *currently open*
/ position, and cumulative realized P&L (quote currency). Unrealized P&L
/ is never stored - see unrealized_pnl, computed on demand against a
/ current market price.
/ @return an empty keyed table, ready for apply_fill
/ @eg .qf.port.empty_book[]
.qf.port.empty_book:{[] ([sym:`symbol$()] qty:`float$(); avg_price:`float$(); realized_pnl:`float$())};

/ Apply one fill to a position book, weighted-average-cost style:
/ - opening from flat, or adding to a position in the same direction:
/   avg_price becomes the size-weighted average of the old position and
/   this fill; no P&L realized.
/ - reducing a position without flipping it: the closed slice realizes
/   P&L (via risk.q's pnl, at the *old* avg_price) using notional slice = fill_qty; avg_price is unchanged
/   for what remains open.
/ - closing a position exactly flat, or flipping it past flat: the whole
/   old position is realized at this fill's price; if the fill was large
/   enough to flip, the excess opens a new position *at this same fill
/   price* (the standard convention - a reversing trade closes the old
/   side and opens the new one at one execution price).
/ @param pos a position book (see empty_book) - not mutated, the updated
/   book is returned
/ @param sym the symbol filled
/ @param size fill size, base currency units (unsigned - see side)
/ @param price the fill price
/ @param side 1 for a buy, -1 for a sell
/ @return pos with sym's row updated (or added, if new)
/ @throws error if size, price or side is null, side is not 1 or -1, or size
/   is negative - a fill of unknown size or direction cannot be applied
/   (#2380, #2533)
/ @eg .qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1] -> qty 1000000, avg_price 1.1, realized_pnl 0
/ @eg .qf.port.apply_fill[.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];`EURUSD;400000;1.1050;-1] -> qty 600000, avg_price 1.1 (unchanged), realized_pnl 2000 (400000 closed at a 50-pip gain)
.qf.port.apply_fill:{[pos;sym;size;price;side]
    / exec sym from pos, not key pos: `key` on a single-key-column keyed
    / table does not always give a plain symbol vector, and `in` against
    / anything else fails. exec says exactly what is wanted, so it is kept
    / for clarity rather than for portability.
    / A null size or side nets to a null quantity, which would read as flat
    / and close the whole position at this price (#2380); apply_desk_fills
    / refuses the same fill (#1309).
    if[any null (size;price;side); '"apply_fill: a fill with a null size, side or price cannot be applied"];
    / A whole-number or float32 price or size is a price or a size: the book's float columns take it as float, not as its own type
    size:`float$size;
    price:`float$price;
    .qf.util.require_sides[`apply_fill;side];
    / A negative size would net as the opposite direction (#2533): size is
    / unsigned, and allocate and apply_desk_fills refuse the same fill.
    if[size<0; '"apply_fill: size must not be negative - side carries the direction"];
    old:$[sym in exec sym from pos; pos sym; `qty`avg_price`realized_pnl!0 0 0f];
    old_qty:old`qty;
    old_avg:old`avg_price;
    fill_qty:side*size;
    / Closing a fractional position nets to float residue, not 0f
    / (0.1+0.2-0.3 is 5.6e-17): snap it flat so the exact-close branch runs.
    / Judged against what was netted: rounding grows with the sizes (#3266).
    new_qty:old_qty+fill_qty;
    if[.qf.port.is_flat_netted[new_qty;(abs old_qty)|abs fill_qty]; new_qty:0f];
    same_dir:(old_qty=0f) or (signum[old_qty]=signum[new_qty]);
    increasing:same_dir and (abs new_qty)>=abs old_qty;
    result:$[
        increasing;
            / opening or adding: weighted-average price, nothing realized yet
            `qty`avg_price`realized_pnl!(
                new_qty;
                / a zero-size fill on a flat book opens nothing, so it
                / sets no average price: flat rows carry 0f (#3201)
                $[new_qty=0f; 0f; old_qty=0f; price; ((old_qty*old_avg)+(fill_qty*price))%new_qty];
                old`realized_pnl);
        same_dir;
            / partial reduce, same direction: realize P&L on the closed
            / slice at the *old* avg_price; avg_price stays put for the rest
            `qty`avg_price`realized_pnl!(
                new_qty;
                old_avg;
                old[`realized_pnl]+.qf.port.pnl[abs fill_qty;old_avg;price;signum old_qty]);
        / else: exact close (new_qty=0) or a flip past flat - either way
        / the whole old position closes here, at this fill's price
        `qty`avg_price`realized_pnl!(
            new_qty;
            $[new_qty=0f; 0f; price];
            old[`realized_pnl]+.qf.port.pnl[abs old_qty;old_avg;price;signum old_qty])
    ];
    pos upsert enlist `sym`qty`avg_price`realized_pnl!(sym;result`qty;result`avg_price;result`realized_pnl)};

/ Fold a whole trades table through apply_fill, in time order, to build up
/ a position book from history - the many-fills counterpart to apply_fill's
/ single fill. trades only needs to have these four columns (by name, in
/ any order, alongside whatever else the caller's trades table carries -
/ e.g. execution.q's markout_at_horizons shape, or a superset of it like
/ the `executions` table posbook1 reads, which adds venue, fee and
/ fill_id); positions.q has no dependency on where the table actually
/ comes from.
/ @param pos a position book (see empty_book) to fold trades into - not
/   mutated, the updated book is returned
/ @param trades a table with at least sym (symbol), size (fill qty, base
/   currency units, unsigned), price (the fill price), side (1 buy /
/   -1 sell), and time (sorted into time order before folding - the table
/   need not already be sorted)
/ @return pos with every trade in trades applied, oldest first
/ @throws error naming apply_fills when trades carries trade_price but not price
/ @eg .qf.port.apply_fills[.qf.port.empty_book[];trades]
.qf.port.apply_fills:{[pos;trades]
    .qf.util.require_price_spelling[`apply_fills;trades;`price];
    .qf.util.require_times[`apply_fills;trades`time];
    {[pos;row] .qf.port.apply_fill[pos;row`sym;row`size;row`price;row`side]}/[pos;`time xasc trades]};

/ A fill's identity: (venue; sym; fill_id). A venue numbers its fills and
/ trades per symbol (#3149, #3312), so two symbols' fills may share an id and
/ (venue; fill_id) alone would take the second for a redelivery of the first.
/ The markout core (markout_core.q's last deliveries) and the bounded twins
/ count a fill by the same three columns.
.qf.port.fill_identity:`venue`sym`fill_id

/ Which rows repeat the identity of an earlier row of the same table: the one
/ redelivery test the position books, exec_bars and vol_measure share. The
/ identity is the columns ks; its LAST column is the id, and a row whose id
/ is empty has no identity and is never a repeat.
/ @param t the rows, carrying every column of ks
/ @param ks the identity columns, the id last: fill_identity, or (venue; sym; trade_id) for a print
/ @return one boolean per row, true where an earlier row has the same identity
/ @eg .qf.port.redelivered[([] venue:3#`fx; sym:`EURUSD`GBPUSD`EURUSD; fill_id:3#enlist enlist "7");.qf.port.fill_identity]  ->  001b
.qf.port.redelivered:{[t;ks]
    t:0!t;
    if[0=count t; :`boolean$()];
    ids:flip t ks;
    (0<count each t last ks) & (til count t)<>ids?ids}

/ An empty record of the fills a book has applied: (venue; sym; fill_id) ->
/ the plant `time` of the row that first applied it. See first_deliveries.
/ @return an empty keyed table
/ @eg count .qf.port.no_fills_applied[]  ->  0
.qf.port.no_fills_applied:{[] ([venue:`symbol$(); sym:`symbol$(); fill_id:()] time:`timestamp$())}

/ Split a batch of fills into first deliveries and repeats of a fill the
/ book has already applied (#2878).
/ .
/ A fill's identity is fill_identity, (venue; sym; fill_id): the same
/ filled order delivered twice is ONE fill, and netting it twice puts a
/ position, its P&L and its limit breaches wrong by the whole fill, while
/ another symbol's fill that happens to carry the same id is a fill of its
/ own (#3312). A row is a repeat when its identity was applied by a row
/ stamped EARLIER (by plant `time`), or by an earlier row of the same batch.
/ A row stamped at the same time as the one that applied it is the same
/ logged row applied again - a replay re-applying what a carried snapshot
/ lacks - and is not a repeat. A fill with an empty fill_id has no identity
/ and is never a repeat.
/ .
/ The record is threaded in and out like a book. Identities applied more
/ than `keep` before the newest row are forgotten, by the rows' own
/ stamps, so live and replay forget the same ones.
/ @param seen the record so far (no_fills_applied)
/ @param batch fills with time, venue, sym and fill_id
/ @param keep how long an identity is remembered
/ @return `repeat`seen!(one boolean per row; the record after the batch)
/ @eg (.qf.port.first_deliveries[.qf.port.no_fills_applied[];([] time:2#2026.09.17D10:00:00; venue:2#`fx; sym:2#`EURUSD; fill_id:2#enlist enlist "7");1D])`repeat  ->  01b
.qf.port.first_deliveries:{[seen;batch;keep]
    batch:0!batch;
    if[0=count batch; :`repeat`seen!(`boolean$();seen)];
    ids:.qf.port.fill_identity#batch;
    applied_at:(seen ids)`time;
    has:0<count each batch`fill_id;
    / a null stamp is below every other, so it must not read as earlier
    repeat:.qf.port.redelivered[batch;.qf.port.fill_identity] or has & (not null applied_at) & applied_at<batch`time;
    seen:seen upsert select venue, sym, fill_id, time from (batch where has & not repeat);  / by index: a batch column named has or repeat would shadow the locals
    `repeat`seen!(repeat;select from seen where time>=max[time]-keep)}

/ Recompute a position book from a trades table (via apply_fills) and diff
/ it, per sym, against an independent reference book - e.g. a broker/prime
/ broker statement, or any other qty/avg_price snapshot not itself derived
/ from trades. A break here means the two sources disagree about what's
/ actually open: a missed or duplicated fill, a booking error on either
/ side, or a fill this trades table simply doesn't have yet.
/ .
/ avg_price is only compared when *both* sides show a nonzero position -
/ avg_price is 0 by empty_book/apply_fill convention once flat, so
/ comparing it while one side is flat would flag a meaningless "break"
/ every time a position closes out on one side before the other.
/ @param reference_book a position book (see empty_book) from a source
/   other than trades - e.g. a broker statement reshaped into this shape
/ @param trades a table with at least sym/size/price/side/time -
/   the exact shape apply_fills expects
/ @param qty_tol qty difference at or below this (in absolute base
/   currency units) doesn't count as a break - use 0 for an exact match
/ @param price_tol avg_price difference at or below this doesn't count
/   as a break (only checked when both sides are non-flat - see above)
/ @return a table sym/computed_qty/reference_qty/qty_diff/
/   computed_avg_price/reference_avg_price/avg_price_diff/qty_break/
/   avg_price_break/status (`break`match), one row per sym seen in
/   either side, sorted breaks-first
/ @eg .qf.port.reconcile_trades[broker_book;trades;0f;1e-6]
.qf.port.reconcile_trades:{[reference_book;trades;qty_tol;price_tol]
    computed_book:.qf.port.apply_fills[.qf.port.empty_book[];trades];
    ref_syms:exec sym from reference_book;
    comp_syms:exec sym from computed_book;
    all_syms:asc distinct ref_syms,comp_syms;
    col_for:{[book;syms;all_syms;col] {[book;syms;col;sym] $[sym in syms; (book sym)col; 0f]}[book;syms;col;] each all_syms};
    ref_qty:col_for[reference_book;ref_syms;all_syms;`qty];
    ref_avg:col_for[reference_book;ref_syms;all_syms;`avg_price];
    comp_qty:col_for[computed_book;comp_syms;all_syms;`qty];
    comp_avg:col_for[computed_book;comp_syms;all_syms;`avg_price];
    result:([]
        sym:all_syms;
        computed_qty:comp_qty; reference_qty:ref_qty; qty_diff:comp_qty-ref_qty;
        computed_avg_price:comp_avg; reference_avg_price:ref_avg; avg_price_diff:comp_avg-ref_avg);
    / A reference nobody supplied (a null quantity or price) is not a match: a null on either side is a break, as limits.q's
    / evaluate refuses an unmeasured scope
    result:update qty_break:(null qty_diff) or qty_tol<abs qty_diff from result;
    / Gated on flatness, not on qty_tol (#2621): a position no bigger than
    / the qty tolerance is still open, and its avg_price still has to agree.
    result:update avg_price_break:((not .qf.port.is_flat computed_qty) and not .qf.port.is_flat reference_qty) and (null avg_price_diff) or price_tol<abs avg_price_diff from result;
    result:update status:`match`break qty_break or avg_price_break from result;
    `status xasc result};

/ Mark-to-market unrealized P&L of sym's currently open position, in quote
/ currency - built on risk.q's own pnl formula (side/notional decomposed
/ from the book's signed qty) rather than reimplementing it.
/ @param pos a position book (see empty_book)
/ @param sym the symbol to mark
/ @param mkt_price the current market price to mark against
/ @return unrealized P&L, in quote currency (0 if sym isn't in pos or is flat)
/ @eg .qf.port.unrealized_pnl[.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;600000;1.1000;1];`EURUSD;1.1100] -> 6000f
.qf.port.unrealized_pnl:{[pos;sym;mkt_price]
    if[not sym in exec sym from pos; :0f];
    row:pos sym;
    if[0=row`qty; :0f];
    .qf.port.pnl[abs row`qty;row`avg_price;mkt_price;signum row`qty]};

/ Total P&L (realized + mark-to-market unrealized) of sym's position.
/ @param pos a position book (see empty_book)
/ @param sym the symbol to mark
/ @param mkt_price the current market price to mark against
/ @return total P&L, in quote currency
/ @eg .qf.port.total_pnl[b;`EURUSD;1.1100]
.qf.port.total_pnl:{[pos;sym;mkt_price]
    realized:$[sym in exec sym from pos; pos[sym]`realized_pnl; 0f];
    realized+.qf.port.unrealized_pnl[pos;sym;mkt_price]};

/ Decompose one pair position into its two currency legs, in *fixed*,
/ dealt-rate notional terms - not marked to current market. Spot FX legs
/ settle at the rate they were actually dealt at, so avg_price (the
/ book's own cost basis), not some current price, is what's economically
/ real about the quote-currency amount - that's what makes this
/ decomposition well-defined without needing a market price at all.
/ @param sym the pair traded (any format ccy.q's normalize_ccy_pair accepts)
/ @param qty signed position size, in the pair's base currency units
/ @param avg_price the position's average entry/cost-basis rate
/ @return a 2-row table `ccy`amount - the base currency's leg is +qty,
/   the quote currency's leg is -(qty*avg_price)
/ @eg .qf.port.ccy_legs[`EURAUD;1000000;1.6000] -> +`ccy`amount!(`EUR`AUD;(1000000;-1600000f))
.qf.port.ccy_legs:{[sym;qty;avg_price]
    legs:.qf.px.ccy_pair_legs sym;
    / Promote short and int rates before the product (32-bit overflow), as pnl does.
    if[(abs type avg_price) in 5 6h; avg_price:"j"$avg_price];
    ([] ccy:(legs`base;legs`quote); amount:(qty;neg qty*avg_price))};

/ Net exposure per currency across an entire position book - decomposes
/ every row via ccy_legs (fixed, dealt-rate terms) and sums by currency,
/ so a currency touched by several different pairs (majors and crosses
/ alike) nets correctly into one number. Raw currency-unit amounts, not
/ comparable to each other across currencies - see ccy_exposure_in to
/ revalue everything into one reporting currency.
/ .
/ Realised P&L counts too: it is cash in the pair's QUOTE currency, so each
/ row's realized_pnl is added to its quote leg. ccy_legs alone describes the
/ open position; leaving the realised cash out reported a book bought at
/ 1.10 and half sold at 1.11 as USD -550,000 when it holds -545,000, and a
/ book closed flat at a profit as no USD exposure at all (#805). This is the
/ same net cash .qf.port.desk_ccy_exposure reports for the same fills.
/ @param pos a position book (see empty_book)
/ @return a table `ccy`amount, one row per currency touched by the book
/ For a book long 1mm EURAUD @ 1.60 and long 500k AUDUSD @ 0.65, AUD nets
/ across both pairs: -1,600,000 from the EURAUD leg plus +500,000 from the
/ AUDUSD leg is -1,100,000.
/ @eg .qf.port.ccy_exposure[.qf.port.apply_fill[.qf.port.apply_fill[.qf.port.empty_book[];`EURAUD;1000000;1.6000;1];`AUDUSD;500000;0.6500;1]] -> +`ccy`amount!(`s#`AUD`EUR`USD;-1100000 1000000 -325000f)
.qf.port.ccy_exposure:{[pos]
    / A book with no rows razes to an empty general list, which has no ccy
    / column to group by (#2624): every book starts out like this.
    if[0=count pos; :([] ccy:`symbol$(); amount:`float$())];
    legs:raze {[row]
        open:.qf.port.ccy_legs[row`sym;row`qty;row`avg_price];
        / ccy_legs gives the base leg, then the quote leg. Parenthesised:
        / a bare comma in a qSQL update starts another column.
        update amount:amount+(0,row`realized_pnl) from open} each 0!pos;
    / 0! - a plain table, not the keyed-by-ccy table `by` naturally
    / produces: every other function in this file returns/consumes plain
    / tables, and a keyed result here silently breaks a caller doing
    / e.g. `t,:this_result` onto a plain table (join of a plain and a
    / keyed table is a type error).
    0!select amount:sum amount by ccy from legs};

/ Net exposure per currency (see ccy_exposure), revalued into one
/ reporting currency via forwards.q's own cross-currency chaining
/ (cross_book_at) - so a currency with no *direct* quote against the
/ reporting currency (e.g. PLN needing PLN->EUR->USD, exactly the
/ AUDPLN-needs-three-legs case cross_book_at itself already handles for
/ pricing a single pair) still resolves, using whatever pairs are
/ actually available in quotes. Uses mid, not bid/ask, since this is an
/ exposure report, not an executable price.
/ .
/ WHAT THE RATE WAS BUILT FROM IS REPORTED, not hidden (#3201). The latest
/ quote at or before as_of is used however old it is, and the mid is swept at
/ the exposure's size, so a book too thin for it prices only what it holds.
/ Each row says so: quote_time is the oldest leg quote the rate came from, and
/ fully_filled whether both sides of every leg filled the whole amount. A
/ report that wants a freshness limit compares quote_time with as_of; one that
/ must not mark at a partial sweep filters on fully_filled.
/ @param pos a position book (see empty_book)
/ @param quotes a depth-aware quotes table - forwards.q's own
/   `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes shape (require_depth_quotes),
/   sorted `sym`time xasc
/ @param reporting_ccy the currency to convert every leg into, e.g. `USD
/ @param as_of only consider quotes at or before this time
/ @return a table `ccy`amount`reporting_amount`quote_time`fully_filled -
/   amount is the raw currency-unit exposure (see ccy_exposure),
/   reporting_amount is that same exposure converted into reporting_ccy at the
/   chain's mid price, quote_time the time of the oldest leg quote behind that
/   mid and fully_filled whether the sweep at abs amount filled on both sides.
/   reporting_ccy's own row, and a flat row, convert without a quote: they
/   carry a null quote_time and fully_filled 1b
/ @throws error (from cross_book_at) if some currency has no chain of
/   available pairs connecting it to reporting_ccy in quotes
/ @eg .qf.port.ccy_exposure_in[b;quotes;`USD;.z.p]
.qf.port.ccy_exposure_in:{[pos;quotes;reporting_ccy;as_of]
    quotes:0!quotes; / keyed quotes would throw 'type at `quotes`time
    exposure:.qf.port.ccy_exposure[pos];
    convert_one:{[quotes;reporting_ccy;as_of;ccy;amount]
        if[ccy=reporting_ccy; :(amount;0Np;1b)];
        / Nothing to convert, and nothing to sweep: a book that closed a
        / position keeps the flat row, and pricing it at size 0 threw.
        if[0=amount; :(0f;0Np;1b)];
        pair:.qf.px.ccy_pair_symbol[ccy;reporting_ccy];
        r:first .qf.mkt.cross_book_at[quotes;pair;as_of;enlist abs amount;`bid`ask`mid];
        / the legs cross_book_at chained: the quotes' own syms, so each one's
        / latest row at or before as_of is the row it priced from
        legs:.qf.mkt.cross_decomp[distinct quotes`sym;pair];
        / indexed by column, not a where clause: a quotes column named as_of, cutoff or leg would shadow the lambda's own
        oldest:min {[quotes;cutoff;leg] tm:quotes`time; last tm where (quotes[`sym]=leg)&tm<=cutoff}[quotes;as_of] each legs;
        (amount*r`mid;oldest;r[`bid_fully_filled] and r`ask_fully_filled)};
    / `float$ / `timestamp$ / `boolean$: each over an empty book's no rows
    / gives an untyped empty list.
    conv:convert_one[quotes;reporting_ccy;as_of]'[exposure`ccy;exposure`amount];
    exposure,'([] reporting_amount:`float$conv[;0]; quote_time:`timestamp$conv[;1]; fully_filled:`boolean$conv[;2])};

\d .
