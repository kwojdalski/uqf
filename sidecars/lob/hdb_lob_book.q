/ hdb_lob_book.q - the books the order-book features are computed from, out of the local HDB, and the one transform that computes them
/ (.qpipe.source.hdb_lob_book, .qpipe.transform.lob_measure, #3125).
/ .
/ THE SOURCE. hdb_lob_measure_backfill re-derives `lob_measure` from these rows with the live job's own statistic (book_stats, below), through
/ the rolling kind's own cut, so a past window - before lob_measure1 ran, or while it was down - has the rows the live job would have published.
/ Two inputs, because a rolling window looks back:
/ .
/   `market_data   the window's books, [range_from; range_to) on source_time, the clock the windows are cut on - the primary input
/   `books_before  the books before it, as far as the job's history_span (the longest window plus its look-back) - a supporting input
/ .
/ The window is on source_time, not the plant's `time` the HDB is partitioned and sorted by: a book is stamped at the plant after its source
/ stamped it, so one just before midnight can sit in the next date's partition and the query reads the dates the window maps to through the calendar in force, and a neighbor
/ partition only when its own range of the filter column reaches into the window (.qetl.io.partition_span, .qetl.io.hdb_dates): a lag of
/ either sign up to a day is found without being assumed, one beyond a day is missed, as the old blanket day missed it. COMPLETE THROUGH the
/ newest book the HDB holds: a window beyond the last one saved would be derived over books that have not arrived and recorded as done.
/ .
/ THE TRANSFORM sits in this file because a bundle's file is placed by what it declares and a transform has no directory of its own; the sources
/ load before the workers and the streaming jobs, and both of those apply it. It does NO order-book arithmetic. For one instant it
/   1. keeps the window lengths due at that instant: every length every 30 seconds, except the hour, which is published only when the instant is
/      a multiple of 5 minutes (the rolling kind has one period per job, so the slower cadence is decided here, by the instant alone, and a twin
/      reading the same instant decides the same);
/   2. asks .qetl.venue.ladder_of what kind of ladder each book is; live, the books of a source nobody declared are dropped and said once,
/      never taken for additive, and every other source is published (declared_books); the backfill refuses the window (its `series`);
/   3. cuts each (sym; venue) window with .qf.mkt.lob_book: the opening book (the newest at or before the window's start, which the rolling
/      kind's look-back offers) and every book up to the instant;
/   4. expands the specs (below), computes each state feature's value per book ONCE over the longest due window (.qf.mkt.lob_series) and reduces
/      it under every window's own start (.qf.mkt.lob_reduce); a flow or window feature is one .qf.mkt.lob_measure call on the window's own cut;
/   5. publishes cover (the share of the window with a fresh two-sided book) and n_books (the books in force) beside each value.
/ A value with no support (below its feature's cover or book count) has NO row, as in vol_measure: a missing row is "no support", and nothing is
/ published as a null.
/ .
/ THE SPECS are the default set, declared as rows: a (measure; variant; agg) triple, and the params that make the variant. `variant` is a short
/ readable label of the params that are NOT the feature's defaults, null when none is; a new depth or size is a row, not code.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_LOB_BOOK=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture below
/ is used.

\d .

/ ------------------------------------------------------------------------------------------------------------------------------ the source

.qpipe.source.hdb_lob_book.source_name:`hdb_lob_book

/ The ladders are float vectors per row: a general column, whose meta type is " ". `market` is what .qetl.venue.ladder_of reads with the source.
.qpipe.source.hdb_lob_book.columns:`source_time`sym`venue`market`bid_prices`bid_sizes`ask_prices`ask_sizes`time
.qpipe.source.hdb_lob_book.types:"psss    p"

.qpipe.source.hdb_lob_book.time_column:`source_time

/ Two books of one (sym, venue) can share a source_time, so this is not unique to a row; the worker writes by its own target_key.
.qpipe.source.hdb_lob_book.row_key:`sym`venue`source_time

/ The supporting input: the books before the window, read by the transform as `books_before`.
.qpipe.source.hdb_lob_book.supporting:enlist[`books_before]!enlist .qetl.plant.columns[`market_data;.qpipe.source.hdb_lob_book.columns]

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_lob_book.tz:`UTC

/ How far before a window its books are read: the live job's history, the longest window plus the look-back (.qetl.job.stream.rolling.history_span).
/ @return a timespan
/ @eg .qpipe.source.hdb_lob_book.reach[]  ->  0D01:00:05.000000000
.qpipe.source.hdb_lob_book.reach:{[] .qetl.job.stream.rolling.history_span `lob_measure}

/ The books of [from_ts; to_ts), from the HDB; the enumerated symbols are decoded there, so the rows arrive as plain symbols however the handle
/ carries an enumeration.
/ What runs on the HDB: `query` sends it through .qetl.source.ipc_span.
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return the books, by source_time
/ @private
.qpipe.source.hdb_lob_book.rows:{[from_ts;to_ts;span;prune]
    ds:prune[`market_data;`source_time;from_ts;to_ts;span];
    r:`source_time xasc select source_time, sym, venue, market, bid_prices, bid_sizes, ask_prices, ask_sizes, time from `market_data
        where date in ds, source_time>=from_ts, source_time<to_ts;
    flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r}

/ The window's books, and the history before it. The tables are date-partitioned, so the partition is constrained first. One read of
/ [range_from - reach; range_to), split at range_from.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `market_data`books_before!(the window's books; the books before it)
.qpipe.source.hdb_lob_book.query:{[h;range_from;range_to]
    r:.qetl.source.ipc_span[h;.qpipe.source.hdb_lob_book.rows;range_from-.qpipe.source.hdb_lob_book.reach[];range_to];
    before:r[`source_time]<range_from;
    win:r where not before;
    `market_data`books_before!($[count win; win; .qpipe.source.hdb_lob_book.in_force[r where before;range_from]];r where before)}

/ The book in force when a window with no book of its own opens: for each (sym; venue), its newest book before range_from, if it is no older than
/ the staleness limit (.qpipe.transform.lob_measure.max_age). Offered as the window's primary input, with its own source_time, so the transform runs
/ and publishes the hour-start rows; a window with books is not given any (#3543). It is the history the query already read, so nothing more is read.
/ @param before the books before the window, by source_time
/ @param range_from the window's start
/ @return the books in force at range_from, by source_time
.qpipe.source.hdb_lob_book.in_force:{[before;range_from]
    fresh:select from before where source_time>=range_from-.qpipe.transform.lob_measure.max_age;
    `source_time xasc select from fresh where source_time=(max;source_time) fby ([] sym;venue)}

/ The instant through which the HDB holds the books: its newest book's source stamp, capped by its newest partition's date (#3342), -0Wp when it holds none.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the books are present
/ @eg .qpipe.source.hdb_lob_book.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:25.000000000
.qpipe.source.hdb_lob_book.complete_through:{[h]
    .qetl.source.ipc_call[h;{[a] .qetl.mapped.newest a};enlist `order`market!(.qetl.mapped.market_order[];`)]}


/ ------------------------------------------------------------------------------------------------------------------------- the transform

/ The window lengths published, the lateness a row may arrive with, and the grid a publication is cut on (every 30 seconds, so the shortest
/ window's publications tile).
.qpipe.transform.lob_measure.windows:0D00:00:30 0D00:05:00 0D01:00:00
.qpipe.transform.lob_measure.lateness:0D00:00:10
.qpipe.transform.lob_measure.period:0D00:00:30

/ How often each window length is published: the grid point must be a multiple of this. The hour is the only one that is slower than the grid.
.qpipe.transform.lob_measure.every:.qpipe.transform.lob_measure.windows!0D00:00:30 0D00:00:30 0D00:05:00

/ How long a book stays in force without being replaced, which is also how far before a window the rolling kind looks for its opening book: a
/ book older than this when the window opens describes nothing of it.
.qpipe.transform.lob_measure.max_age:.qf.mkt.reference_max_age

/ The twins' window: one aligned hour.
.qpipe.transform.lob_measure.width:0D01

/ The start of the aligned hour the first of some stamps falls in.
/ @param stamps the window's event stamps
/ @return a timestamp
/ @eg .qpipe.transform.lob_measure.window_start[enlist 2026.09.17D10:20:00]  ->  2026.09.17D10:00:00.000000000
.qpipe.transform.lob_measure.window_start:{[stamps] `timestamp$.qpipe.transform.lob_measure.width xbar min stamps}

/ The grid points a window of the live job publishes at: every period from its start.
/ @param ws the window's start
/ @return timestamps
/ @eg count .qpipe.transform.lob_measure.grid[2026.09.17D10:00:00]  ->  120
.qpipe.transform.lob_measure.grid:{[ws] ws+(.qpipe.transform.lob_measure.period*til `long$.qpipe.transform.lob_measure.width%.qpipe.transform.lob_measure.period)}

/ The default set of features, one row per (measure; variant; agg). `params` are the params that make the variant and are NOT the feature's
/ defaults, so a feature at its defaults has the null variant and no params; `variant` is a short readable label of them (l1 = 1 level, bps5 = 5
/ basis points, q5m = size 5 million, sell = the other direction, ask = the other side). A state feature (kind state in .qf.mkt.lob_measures) is
/ reduced by `agg`; any other kind has the agg `none`. A row more is a new variant, not code.
.qpipe.transform.lob_measure.spec_rows:(
    (`spread_bps;`;()!();`twa);
    (`spread_bps;`;()!();`p95);
    (`spread_bps;`;()!();`last);
    (`sweep_spread_bps;`;()!();`twa);
    (`sweep_cost_bps;`;()!();`twa);
    (`sweep_cost_bps;`sell;enlist[`direction]!enlist `sell;`twa);
    (`sweep_cost_bps;`q5m;enlist[`size]!enlist 5e6;`twa);
    (`sweep_cost_bps;`q5m_sell;`size`direction!(5e6;`sell);`twa);
    (`sweep_cost_bps;`;()!();`p95);
    (`microprice_offset_bps;`;()!();`twa);
    (`mid_last;`;()!();`last);
    (`mid_return_bps;`;()!();`none);
    (`depth_size;`l1;enlist[`levels]!enlist 1;`twa);
    (`depth_size;`;()!();`twa);
    (`depth_size;`l10;enlist[`levels]!enlist 10;`twa);
    (`depth_size;`;()!();`min);
    (`depth_within_bps;`bps5;enlist[`bps]!enlist 5f;`twa);
    (`depth_within_bps;`;()!();`twa);
    (`depth_within_bps;`bps25;enlist[`bps]!enlist 25f;`twa);
    (`levels_quoted;`;()!();`twa);
    (`levels_quoted;`;()!();`min);
    (`unfillable_share;`;()!();`none);
    (`size_at_cost;`;()!();`twa);
    (`size_at_cost;`sell;enlist[`direction]!enlist `sell;`twa);
    (`obi_l1;`;()!();`twa);
    (`obi_l1;`;()!();`mean);
    (`obi;`;()!();`twa);
    (`obi_decay;`;()!();`twa);
    (`obi_within_bps;`;()!();`twa);
    (`slope_bps;`;()!();`twa);
    (`slope_bps;`ask;enlist[`book_side]!enlist `ask;`twa);
    (`slope_asymmetry;`;()!();`twa);
    (`book_lambda;`;()!();`twa);
    (`impact_convexity;`;()!();`twa);
    (`ofi_sum;`;()!();`none);
    (`ofi_norm;`;()!();`none);
    (`ofi_beta;`;()!();`none);
    (`top_change_rate;`;()!();`none);
    (`top_lifetime_s;`;()!();`none);
    (`crossed_share;`;()!();`none);
    (`locked_share;`;()!();`none);
    (`one_sided_share;`;()!();`none);
    (`two_sided_coverage;`;()!();`none);
    (`stale_share;`;()!();`none);
    (`max_gap_s;`;()!();`none))

/ The specs as a table: measure, variant, params, agg.
.qpipe.transform.lob_measure.specs:flip `measure`variant`params`agg!flip .qpipe.transform.lob_measure.spec_rows

/ Refuse a spec whose own max_age is longer than the job's: the job keeps, and the twin reads, books that far before a window and no further, so the
/ opening book such a row needs may not be there. Any other bad param is the library's to refuse.
/ @param specs the specs: measure, variant, params, agg
/ @return the specs
/ @throws error naming the measures whose max_age is too long
/ @eg count .qpipe.transform.lob_measure.require_max_age .qpipe.transform.lob_measure.specs  ->  45
.qpipe.transform.lob_measure.require_max_age:{[specs]
    long_:where {[p] $[`max_age in key p; p[`max_age]>.qpipe.transform.lob_measure.max_age; 0b]} each specs`params;
    if[count long_;
        '"lob_measure: the max_age of ",(", " sv string distinct (specs`measure) long_)," is longer than the job's own, ",string[.qpipe.transform.lob_measure.max_age]," (.qpipe.transform.lob_measure.max_age): the books before a window are kept no further back"];
    specs}

.qpipe.transform.lob_measure.require_max_age .qpipe.transform.lob_measure.specs;

/ The shape of a result: the published columns of lob_measure.
/ @return an empty table
/ @private
.qpipe.transform.lob_measure.empty:{[] 0#.qetl.plant.published `lob_measure}

/ The window lengths due at an instant: the instant must be a multiple of the length's cadence (.qpipe.transform.lob_measure.every).
/ @param as_of the instant the windows end at
/ @param wins window lengths
/ @return the due lengths, shortest first
/ @eg .qpipe.transform.lob_measure.due[2026.09.17D10:05:00;.qpipe.transform.lob_measure.windows]  ->  0D00:00:30 0D00:05:00 0D01:00:00
/ @eg .qpipe.transform.lob_measure.due[2026.09.17D10:05:30;.qpipe.transform.lob_measure.windows]  ->  0D00:00:30 0D00:05:00
.qpipe.transform.lob_measure.due:{[as_of;wins]
    every:.qpipe.transform.lob_measure.every wins;
    asc wins where 0=(`long$as_of) mod `long$every}

/ The specs grouped by what one per-book series serves: one row per (measure; variant) with its params, its aggs and the index of each spec.
/ @return a list of (measure; variant; params; aggs; indices)
/ @private
.qpipe.transform.lob_measure.groups:{[]
    s:.qpipe.transform.lob_measure.require_max_age .qpipe.transform.lob_measure.specs;
    g:group flip s`measure`variant;
    {[s;k;ix] (k 0;k 1;(s`params) first ix;(s`agg) ix;ix)}[s]'[key g;value g]}

/ One window length's cut of a key's book window: the opening book and the books up to the instant, with the window's bounds and its support.
/ @param w the key's window over the longest due length, from .qf.mkt.lob_book
/ @param as_of the instant the window ends at
/ @param n the window length
/ @return a dictionary of window, bounds (start, end, max_age), w (the cut), cover and n_books
/ @private
.qpipe.transform.lob_measure.cut:{[w;as_of;n]
    q:`start`end`max_age!(as_of-n;as_of;.qpipe.transform.lob_measure.max_age);
    inf:.qf.mkt.lob_in_force[w;q];
    wn:w where inf;
    `window`bounds`w`cover`n_books!(n;q;wn;.qf.mkt.lob_cover[wn;q];`long$sum inf)}

/ One feature variant's values for every (window, agg) of the specs that name it. A state feature's value per book is computed ONCE over the
/ longest window and reduced under each window's own start; any other kind is one call on the window's own cut. A row's own max_age wins over the
/ job's, and the cover beside its value is judged by it: a value per book does not depend on it, so the one series serves.
/ @param w the key's window over the longest due length
/ @param cuts the due lengths' cuts
/ @param g one group: measure, variant, params, aggs, spec indices
/ @return a table of window, measure, variant, agg, val, cover, n_books and si (the spec index)
/ @private
.qpipe.transform.lob_measure.group_rows:{[w;cuts;g]
    m:g 0;
    params:g 2;
    aggs:g 3;
    own_age:$[`max_age in key params; (enlist `max_age)#params; ()!()];
    state:`state=(.qf.mkt.lob_measures m)`kind;
    v:$[state; .qf.mkt.lob_series[m;w;$[count params; params; (::)]]; ()];
    nc:count cuts;
    na:count aggs;
    ci:raze na#'til nc;
    ai:(nc*na)#til na;
    one:{[w;m;state;params;own_age;v;c;agg]
        q:params,(c`bounds),own_age;
        $[state; .qf.mkt.lob_reduce[m;w;v;q,enlist[`agg]!enlist agg]; .qf.mkt.lob_measure[m;c`w;q]]}[w;m;state;params;own_age;v];
    c:cuts ci;
    k:count c;
    cover:$[count own_age; {[a;x] .qf.mkt.lob_cover[x`w;(x`bounds),a]}[own_age] each c; {x`cover} each c];
    ([] window:{x`window} each c; measure:k#m; variant:k#g 1; agg:aggs ai; val:one'[c;aggs ai]; cover:cover; n_books:{x`n_books} each c; si:(g 4) ai)}

/ The features of one (sym; venue) at one instant: every due window length, every spec, a row for each value that has one.
/ @param kr the key's books, ordered by source_time, with their ladder kind
/ @param as_of the instant the windows end at
/ @param wins the due window lengths
/ @param plan the grouped specs
/ @param k the key: sym and source
/ @return rows of lob_measure, less time
/ @private
.qpipe.transform.lob_measure.key_rows:{[kr;as_of;wins;plan;k]
    w:.qf.mkt.lob_book[kr;`source_time;as_of-last wins;as_of];
    cuts:{[w;as_of;n] .qpipe.transform.lob_measure.cut[w;as_of;n]}[w;as_of] each wins;
    cuts:cuts where 0<{x`n_books} each cuts;
    if[0=count cuts; :.qpipe.transform.lob_measure.empty[]];
    t:raze .qpipe.transform.lob_measure.group_rows[w;cuts] each plan;
    t:`window`si xasc select from t where not null val;
    n:count t;
    ([] sym:n#k`sym; venue:n#k`venue; window:t`window; as_of:n#as_of; measure:t`measure; variant:t`variant; agg:t`agg; val:t`val; cover:t`cover; n_books:t`n_books)}

/ The undeclared sources this process has dropped books of, so each is a warning once and a debug line after.
.qpipe.transform.lob_measure.undeclared:`symbol$()

/ The books whose source declares its ladder kind (.qetl.venue.ladder_declared), logging those it drops: one source nobody declared must not
/ silence the others that quote the same sym (as book_liquidity_1m, #3199). The backfill refuses the window before it gets here.
/ @param r books: market and venue are read
/ @return the books of the declared sources
/ @eg count .qpipe.transform.lob_measure.declared_books 0#.qpipe.transform.lob_measure.book_rows  ->  0
.qpipe.transform.lob_measure.declared_books:{[r]
    ok:.qetl.venue.ladder_declared[r`market;r`venue];
    gone:distinct (r`venue) where not ok;
    if[count gone;
        $[count gone except .qpipe.transform.lob_measure.undeclared; .qetl.log.ch.warn; .qetl.log.ch.dbg][
            `transform;"book dropped - its source declares no ladder kind in .qetl.venue.ladder_sources";`sources`rows!(gone;"j"$sum not ok)]];
    .qpipe.transform.lob_measure.undeclared:.qpipe.transform.lob_measure.undeclared union gone;
    r where ok}

/ The features of the book feed for every window length the rolling kind offers rows to, as of one instant, for every (sym; venue) with a book
/ in the longest due window or standing at its opening.
/ @param rows market_data rows with window, as_of and inside (the rolling kind's transform input)
/ @return one row per (sym; venue; window; measure; variant; agg) that has a value: rows of lob_measure, less time
/ @eg count .qpipe.transform.lob_measure.book_stats 0#.qpipe.transform.lob_measure.book_rows  ->  0
.qpipe.transform.lob_measure.book_stats:{[rows]
    if[0=count rows; :.qpipe.transform.lob_measure.empty[]];
    as_of:first rows`as_of;
    wins:.qpipe.transform.lob_measure.due[as_of;distinct rows`window];
    if[0=count wins; :.qpipe.transform.lob_measure.empty[]];
    r:.qpipe.transform.lob_measure.declared_books select from rows where window=last wins;
    if[0=count r; :.qpipe.transform.lob_measure.empty[]];
    r:update ladder:.qetl.venue.ladder_of[market;venue] from `source_time xasc r;
    g:0!select ix:i by sym, venue from r;
    plan:.qpipe.transform.lob_measure.groups[];
    raze {[r;as_of;wins;plan;k] .qpipe.transform.lob_measure.key_rows[r k`ix;as_of;wins;plan;k]}[r;as_of;wins;plan] each g}

/ The books a window is made of, for the examples and the fixture: n books of one sym on one source, `step` apart from t0, three levels a side,
/ the mid walking a pattern of 0.25 steps and the spread and the sizes cycling, so no two books are alike and the book is sometimes thin.
/ @param t0 the first book's source_time
/ @param step the time between books
/ @param n how many books
/ @param sym the sym
/ @param venue the market_data venue
/ @return market_data rows: source_time, sym, venue, market and the four ladders
/ @eg count .qpipe.transform.lob_measure.books[2026.09.17D10:00:00;0D00:00:05;24;`X;`UQFDEPTH]  ->  24
.qpipe.transform.lob_measure.books:{[t0;step;n;sym;venue]
    i:til n;
    mid:100f+(0.25f*(0 1 2 1 0 -1 0 1 3 2f) i mod 10);
    half:0.01f*(1+i mod 3);
    steps:0.01f*0 1 2f;
    ([] source_time:t0+(step*i); sym:n#sym; venue:n#venue; market:n#`fx;
        bid_prices:{[m;h;s] m-(h+s)}[;;steps]'[mid;half];
        bid_sizes:{[k] 1e6*(1 2 3f+k)}each i mod 4;
        ask_prices:{[m;h;s] m+(h+s)}[;;steps]'[mid;half];
        ask_sizes:{[k] 2e6*(1 1 2f+k mod 2)}each i mod 3)}

/ The transform's input, empty: the books with the columns the rolling kind adds.
.qpipe.transform.lob_measure.book_rows:update window:`timespan$(), as_of:`timestamp$(), inside:`boolean$() from .qetl.plant.columns[`market_data;.qpipe.source.hdb_lob_book.columns except `time]

/ The books the rolling kind offers every window length at an instant, written out from the definition (a book is in the window ending at as_of
/ when its stamp is after as_of less the window, and not after as_of): each of the books, once per length.
/ @param books market_data rows
/ @param as_of the instant
/ @return the books at or before as_of with window, as_of and inside
/ @private
.qpipe.transform.lob_measure.offered:{[books;as_of]
    live:select from books where source_time<=as_of;
    raze {[live;a;w] update window:w, as_of:a, inside:source_time>a-w from live}[live;as_of] each .qpipe.transform.lob_measure.windows}

/ The books of the transform's examples: 730 of them, 5 seconds apart from 09:05:00, so the hour ending at 10:05:00 is covered whole.
/ @return market_data rows
/ @eg count .qpipe.transform.lob_measure.example_books[]  ->  730
/ @private
.qpipe.transform.lob_measure.example_books:{[] .qpipe.transform.lob_measure.books[2026.09.17D09:05:00;0D00:00:05;730;`X;`UQFDEPTH]}

/ The rows an example expects, made from the library alone: each due window cut by .qf.mkt.lob_book on its own and every spec called through
/ .qf.mkt.lob_measure on that cut, so neither the one series computed over the longest window nor the grouping of the specs is trusted.
/ @param rows the books offered, with window and as_of
/ @return rows of lob_measure, less time
/ @private
.qpipe.transform.lob_measure.example_expected:{[rows]
    as_of:first rows`as_of;
    wins:.qpipe.transform.lob_measure.due[as_of;distinct rows`window];
    books:update ladder:.qetl.venue.ladder_of[market;venue] from `source_time xasc select from rows where window=first wins;
    sp:.qpipe.transform.lob_measure.specs;
    out:{[books;as_of;sp;n]
        w:.qf.mkt.lob_book[books;`source_time;as_of-n;as_of];
        q:`start`end`max_age!(as_of-n;as_of;.qpipe.transform.lob_measure.max_age);
        v:{[w;q;sp;i]
            m:sp[`measure] i;
            state:`state=(.qf.mkt.lob_measures m)`kind;
            .qf.mkt.lob_measure[m;w;q,((sp`params) i),$[state; enlist[`agg]!enlist (sp`agg) i; ()!()]]}[w;q;sp] each til count sp;
        c:.qf.mkt.lob_cover[w;q];
        nb:`long$sum .qf.mkt.lob_in_force[w;q];
        ok:not null v;
        k:count where ok;
        ([] sym:k#`X; venue:k#`UQFDEPTH; window:k#n; as_of:k#as_of; measure:(sp`measure) where ok; variant:(sp`variant) where ok; agg:(sp`agg) where ok; val:v where ok; cover:k#c; n_books:k#nb)}[books;as_of;sp] each wins;
    raze out}

/ The fixture's books on 2026.09.17: sym X from the declared source UQFDEPTH, a book every 5 seconds from 10:00:00 for two minutes, three levels a
/ side, the mid walking a pattern and the spread and the depth with it; and one book at 09:59:58, before the window, for its opening book.
/ @return `market_data`books_before!(...)
/ @eg count .qpipe.source.hdb_lob_book.fixture[]`market_data  ->  24
.qpipe.source.hdb_lob_book.fixture:{[]
    b:update time:source_time from .qpipe.transform.lob_measure.books[2026.09.17D10:00:00;0D00:00:05;24;`X;`UQFDEPTH];
    before:update time:source_time from .qpipe.transform.lob_measure.books[2026.09.17D09:59:58;0D00:00:05;1;`X;`UQFDEPTH];
    `market_data`books_before!(b;before)}

.qetl.source.define[.qpipe.source.hdb_lob_book.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through!
    (.qpipe.source.hdb_lob_book.source_name;`market_data;.qpipe.source.hdb_lob_book.time_column;.qpipe.source.hdb_lob_book.row_key;.qpipe.source.hdb_lob_book.columns;.qpipe.source.hdb_lob_book.types;.qpipe.source.hdb_lob_book.query;.qpipe.source.hdb_lob_book.fixture;.qpipe.source.hdb_lob_book.tz;.qpipe.source.hdb_lob_book.supporting;.qpipe.source.hdb_lob_book.complete_through  )];

/ The transform: the rolling job's statistic. Two examples, both worked from the library alone (example_expected): 10:05:00, where the three window
/ lengths are due, and 10:05:30, where the hour is offered its books and publishes nothing.
.qetl.transform.define[`lob_measure;`inputs`output`fn`examples!(
    enlist[`books]!enlist .qpipe.transform.lob_measure.book_rows;
    .qetl.plant.published `lob_measure;
    .qpipe.transform.lob_measure.book_stats;
    {[a] `inputs`expected!(enlist[`books]!enlist .qpipe.transform.lob_measure.offered[.qpipe.transform.lob_measure.example_books[];a];
        .qpipe.transform.lob_measure.example_expected .qpipe.transform.lob_measure.offered[.qpipe.transform.lob_measure.example_books[];a])} each 2026.09.17D10:05:00 2026.09.17D10:05:30)];

\d .
