/ hdb_wide_book.q - the HDB's crypto books, widened to one column per level, and the markout transform that reads them
/ (.qpipe.source.hdb_wide_book, .qpipe.transform.wide_markout, #3131).
/ .
/ THE SOURCE reads `crypto_book` - one row per book, each side's levels as list columns - for one window of the plant's `time`, and the books
/ around it as context:
/ .
/   `crypto_book     the window's books, [range_from; range_to) on `time` - the primary input
/   `books_context   the books in [range_from - before[]; range_from), which price a fill at the window's first grid point and mark it 500ms
/                    before, and in
/                    [range_to; range_to + the longest horizon), which a fill near the window's end is marked against - a supporting input
/ .
/ THE CLOCK IS `time`, the plant's receipt stamp, on both sides, because crypto_book's source_time is null for Binance (plant_tables.q) and the
/ fills are synthetic, so there is no venue stamp to honour. COMPLETE THROUGH the newest book the HDB holds less the longest horizon: a window
/ whose last fill would be marked against books that have not arrived yet is not run, rather than run and recorded as "no market data".
/ .
/ THE TRANSFORMS, one per input layout: wide_markout (.qpipe.transform.wide_markout.markouts) and nested_markout (nested_markouts):
/   1. reads each book's level-0 bid and ask. wide_markout first widens the books - each list column becomes one float column per level,
/      bid_prices_0 .. bid_prices_<n-1> and the same for bid_sizes, ask_prices and ask_sizes, with n the deepest book in the batch and a
/      shallower book's missing levels null (widen) - and reads bid_prices_0 and ask_prices_0; nested_markout reads the first item of each
/      list as stored. Nothing after this step differs, so the two give the same rows;
/   2. places a SYNTHETIC fill for every (sym, venue) at every grid point of the window (every fill_every from its start), priced from the
/      book in force there, which must be at most max_age old, two-sided and not crossed at level 0; a grid point without one is published
/      UNPRICED (a null price, reference and markout) rather than skipped, because a minute with no market data is exactly what strict mode
/      exists to catch. Buys and sells alternate along the grid, the same for every pair - a fill's side depends on its grid point alone, so
/      the same fill_id has the same side whichever other pairs the window holds. A buy pays the level-0 ask, a sell receives the level-0
/      bid, so a fill crosses the spread. Synthetic, because the HDB has no real fill on a day that also has books (#3131);
/   3. marks every fill out at every horizon against the level-0 mid of the book in force at fill_time+horizon, in basis points, positive when
/      the market moved in the fill's favour: markout_bps = 1e4*side*(ref_mid-price)%price.
/ .
/ A MARKOUT WITH NO MARKET DATA is published with a null markout_bps and a status naming why, never dropped and never filled from another
/ book. "No market data" is one of:
/   `unpriced    the grid point itself had no fresh, two-sided, uncrossed book, so there is no fill to mark: price and reference are null too
/   `stale       the newest book at or before the horizon is older than max_age, or there is no book at or before it at all (a null ref_time)
/   `one_sided   the book there has no level-0 bid or ask (a null, a zero or an infinity)
/   `crossed     the book there is two-sided but its level-0 bid is above its ask, so its mid is no price
/ In STRICT mode (UQF_WIDE_MARKOUT_STRICT=1) any such row fails the window's quality check, so the window publishes nothing and records no
/ coverage. require_market_data signals the same refusal on demand.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_WIDE_BOOK=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture below
/ is used.

\d .

/ ------------------------------------------------------------------------------------------------------------------------------ the transform

/ The window a run covers, the grid its fills sit on, the horizons each fill is marked at, how old a book may be and still price or mark a
/ fill (the stack's one staleness policy), and the size of a synthetic fill.
.qpipe.transform.wide_markout.width:0D01
.qpipe.transform.wide_markout.fill_every:0D00:01
/ A negative horizon is a PRE-TRADE mark: the mid that long before the fill, against the fill's price - the drift into the fill.
.qpipe.transform.wide_markout.horizons:-0D00:00:00.5 0D00:00:01 0D00:00:10 0D00:01
.qpipe.transform.wide_markout.max_age:.qf.mkt.reference_max_age
.qpipe.transform.wide_markout.fill_size:0.01

/ The list columns a book carries, in the order their wide columns are laid out.
.qpipe.transform.wide_markout.level_columns:`bid_prices`bid_sizes`ask_prices`ask_sizes

/ The published shape: wide_book_marks' columns.
/ @return an empty wide_book_marks
.qpipe.transform.wide_markout.empty:{[] 0#.qetl.plant.shape `wide_book_marks}

/ How many levels the widened books have: the deepest side of any book, and at least one, so an empty batch still widens to a shape.
/ @param books rows with the four list columns
/ @return a long
/ @eg .qpipe.transform.wide_markout.depth[([] bid_prices:(1 2f;enlist 1f); ask_prices:(enlist 3f;3 4 5f))]  ->  3
.qpipe.transform.wide_markout.depth:{[books] n:count each (books`bid_prices),books`ask_prices; $[count n; 1|max n; 1]}

/ One list column split into n float columns, <column>_0 .. <column>_<n-1>, in its place at the end of the table. A list shorter than n is
/ padded with nulls, a longer one cut at n.
/ @param n the number of levels
/ @param books the table
/ @param c the list column
/ @return the table without c and with its n level columns
/ @eg cols .qpipe.transform.wide_markout.widen_column[2;([] t:1 2; b:(1 2f;enlist 3f));`b]  ->  `t`b_0`b_1
.qpipe.transform.wide_markout.widen_column:{[n;books;c]
    lv:{[n;v] n#(`float$v),n#0n}[n] each books c;
    nm:`$string[c],/:"_",/:string til n;
    ![books;();0b;enlist c],'flip nm!{[lv;j] `float$lv@\:j}[lv] each til n}

/ The books with every list column widened to the same number of levels: the deepest book's.
/ @param books rows with bid_prices, bid_sizes, ask_prices and ask_sizes as list columns
/ @return the books with bid_prices_0 .. ask_sizes_<n-1> in their place
/ @eg cols .qpipe.transform.wide_markout.widen[([] sym:enlist `X; bid_prices:enlist 1 2f; bid_sizes:enlist 3 4f; ask_prices:enlist enlist 5f; ask_sizes:enlist enlist 6f)]  ->  `sym`bid_prices_0`bid_prices_1`bid_sizes_0`bid_sizes_1`ask_prices_0`ask_prices_1`ask_sizes_0`ask_sizes_1
.qpipe.transform.wide_markout.widen:{[books]
    .qpipe.transform.wide_markout.widen_column[.qpipe.transform.wide_markout.depth books]/[books;.qpipe.transform.wide_markout.level_columns]}

/ The start of the window some stamps fall in: the aligned hour of the first. A bounded transform is not told its window, so it is derived.
/ @param stamps timestamps
/ @return a timestamp
/ @eg .qpipe.transform.wide_markout.window_start 2026.09.22D10:17:00 2026.09.22D10:59:59  ->  2026.09.22D10:00:00.000000000
.qpipe.transform.wide_markout.window_start:{[stamps] `timestamp$.qpipe.transform.wide_markout.width xbar min stamps}

/ Whether a level-0 price pair can price a fill or a mark: both present, positive and finite.
/ @param bid the level-0 bids
/ @param ask the level-0 asks
/ @return a boolean per pair
/ @eg .qpipe.transform.wide_markout.two_sided[1 0n 1 1f;2 2 0w 2f]  ->  1001b
.qpipe.transform.wide_markout.two_sided:{[bid;ask] (bid>0)&(ask>0)&(bid<0w)&ask<0w}

/ Whether a level-0 price pair is crossed: the bid above the ask. A locked pair (bid equal to ask) is not crossed.
/ @param bid the level-0 bids
/ @param ask the level-0 asks
/ @return a boolean per pair
/ @eg .qpipe.transform.wide_markout.crossed[100.5 100 100f;100 100.2 100f]  ->  100b
.qpipe.transform.wide_markout.crossed:{[bid;ask] bid>ask}

/ The synthetic fills of one window: for each (sym, venue) with a book in the window, one at every grid point, priced where the book in
/ force there is fresh, two-sided and not crossed, and with a null price where it is not. The k-th grid point is a buy when k is even and
/ a sell when it is odd, for every pair: a fill's side depends on nothing but its own grid point, never on which other pairs have books.
/ @param top the level-0 quotes of the window's books and their context (top_of_wide or top_of_nested), sorted by sym, venue and time
/ @param ws the window's start
/ @param pairs the (sym; venue) pairs with a book in the window, as a table
/ @return fills: time, sym, venue, side, price, size, fill_id
.qpipe.transform.wide_markout.fills:{[top;ws;pairs]
    g:ws+(.qpipe.transform.wide_markout.fill_every*til `long$.qpipe.transform.wide_markout.width%.qpipe.transform.wide_markout.fill_every);
    np:count pairs; ng:count g;
    c:([] sym:raze ng#'pairs`sym; venue:raze ng#'pairs`venue; time:(np*ng)#g; side:(np*ng)#1 -1 (til ng) mod 2);
    b:select sym, venue, time, book_time:time, bid, ask from top;
    c:aj[`sym`venue`time;c;b];
    priced:(not null c`book_time)&(.qpipe.transform.wide_markout.max_age>=c[`time]-c`book_time)&.qpipe.transform.wide_markout.two_sided[c`bid;c`ask];
    priced&:not .qpipe.transform.wide_markout.crossed[c`bid;c`ask];
    c:update price:?[priced;?[side=1;ask;bid];0n], size:count[i]#.qpipe.transform.wide_markout.fill_size from c;
    c:update fill_id:{[v;s;t] "synth-",string[v],"-",string[s],"-",string t}'[venue;sym;time] from c;
    select time, sym, venue, side, price, size, fill_id from c}

/ Every fill marked at every horizon against the level-0 mid of the book in force at fill_time+horizon, with the status that says whether
/ that book was there to read and could be priced from. An unpriced fill is `unpriced at every horizon, with no reference.
/ @param top the level-0 quotes, sorted by sym, venue and time
/ @param fl the fills
/ @return rows in wide_book_marks' columns
.qpipe.transform.wide_markout.score:{[top;fl]
    x:raze {[fl;h] update horizon:h, fill_time:time, time:time+h from fl}[fl] each .qpipe.transform.wide_markout.horizons;
    r:select sym, venue, time, ref_time:time, ref_bid:bid, ref_ask:ask from top;
    x:aj[`sym`venue`time;x;r];
    x:update status:?[(null ref_time) or .qpipe.transform.wide_markout.max_age<time-ref_time;`stale;
        ?[not .qpipe.transform.wide_markout.two_sided[ref_bid;ref_ask];`one_sided;
        ?[.qpipe.transform.wide_markout.crossed[ref_bid;ref_ask];`crossed;`ok]]] from x;
    x:update status:`unpriced, ref_time:0Np, ref_bid:0n, ref_ask:0n from x where null price;
    x:update ref_mid:0.5*(ref_bid+ref_ask) from x;
    x:update markout_bps:?[status=`ok;1e4*side*(ref_mid-price)%price;0n] from x;
    x:`sym`venue`fill_time`horizon xasc update time:fill_time from x;
    (cols .qpipe.transform.wide_markout.empty[]) xcols cols[.qpipe.transform.wide_markout.empty[]]#x}

/ THE TWO INPUT LAYOUTS. Fills and marks read only each book's level-0 bid and ask, as a `top` table (sym, venue, time, bid, ask). Each
/ layout has its own way to it, and nothing after it differs, so the two jobs' markouts must be identical row for row - which is what the
/ test and a run over the HDB check:
/   top_of_wide     widens the books (one column per level) and reads bid_prices_0 and ask_prices_0 - wide_markout_backfill
/   top_of_nested   reads the first item of each book's bid_prices and ask_prices lists as they are - nested_markout_backfill

/ The level-0 quotes of books read through the wide layout.
/ @param books crypto_book rows, sorted by sym, venue and time
/ @return sym, venue, time, bid and ask
/ @eg exec ask from .qpipe.transform.wide_markout.top_of_wide[([] sym:`X`X; venue:`V`V; time:2026.09.22D10 2026.09.22D10:00:01; bid_prices:(1 0.9;enlist 1f); bid_sizes:(1 1f;enlist 1f); ask_prices:(1.1 1.2;0#0f); ask_sizes:(1 1f;0#0f))]  ->  1.1 0n
.qpipe.transform.wide_markout.top_of_wide:{[books]
    select sym, venue, time, bid:bid_prices_0, ask:ask_prices_0 from .qpipe.transform.wide_markout.widen books}

/ The first item of each level list, as a float: null for an empty list.
/ @param lists a list of level lists
/ @return a float per list
/ @eg .qpipe.transform.wide_markout.level0 (1.5 1.4;0#0f;enlist 2f)  ->  1.5 0n 2
.qpipe.transform.wide_markout.level0:{[lists] {[v] $[count v; `float$first v; 0n]} each lists}

/ The level-0 quotes of books read in their nested layout, as stored: no widening.
/ @param books crypto_book rows, sorted by sym, venue and time
/ @return sym, venue, time, bid and ask
/ @eg exec ask from .qpipe.transform.wide_markout.top_of_nested[([] sym:`X`X; venue:`V`V; time:2026.09.22D10 2026.09.22D10:00:01; bid_prices:(1 0.9;enlist 1f); bid_sizes:(1 1f;enlist 1f); ask_prices:(1.1 1.2;0#0f); ask_sizes:(1 1f;0#0f))]  ->  1.1 0n
.qpipe.transform.wide_markout.top_of_nested:{[books]
    select sym, venue, time, bid:.qpipe.transform.wide_markout.level0 bid_prices, ask:.qpipe.transform.wide_markout.level0 ask_prices from books}

/ The markouts of one window from the level-0 quotes `top` reads off its books and their context: the window's fills placed, and each
/ marked at every horizon.
/ @param top top_of_wide or top_of_nested
/ @param crypto_book the window's books
/ @param books_context the books just before and just after it
/ @return rows in wide_book_marks' columns, one per fill and horizon
.qpipe.transform.wide_markout.markouts_from:{[top;crypto_book;books_context]
    if[0=count crypto_book; :.qpipe.transform.wide_markout.empty[]];
    t:top `sym`venue`time xasc crypto_book,books_context;
    pairs:distinct select sym, venue from crypto_book;
    fl:.qpipe.transform.wide_markout.fills[t;.qpipe.transform.wide_markout.window_start crypto_book`time;pairs];
    .qpipe.transform.wide_markout.score[t;fl]}

/ The markouts of one window, read through the wide layout.
/ @param crypto_book the window's books
/ @param books_context the books just before and just after it
/ @return rows in wide_book_marks' columns, one per fill and horizon
.qpipe.transform.wide_markout.markouts:{[crypto_book;books_context]
    .qpipe.transform.wide_markout.markouts_from[.qpipe.transform.wide_markout.top_of_wide;crypto_book;books_context]}

/ The markouts of one window, read in the nested layout.
/ @param crypto_book the window's books
/ @param books_context the books just before and just after it
/ @return rows in nested_book_marks' columns (wide_book_marks'), one per fill and horizon
.qpipe.transform.wide_markout.nested_markouts:{[crypto_book;books_context]
    .qpipe.transform.wide_markout.markouts_from[.qpipe.transform.wide_markout.top_of_nested;crypto_book;books_context]}

/ THE BY-FILL LAYOUT (book_marks_by_fill_backfill): the long rows pivoted to one row per fill, each horizon's reference, markout and status
/ in columns of its own, suffixed by the horizon's label.

/ A horizon's column suffix: its length in milliseconds, a negative one prefixed neg_ rather than signed, so every column is a name q can
/ write (markout_neg_500, markout_1000).
/ @param h a timespan
/ @return a string
/ @eg .qpipe.transform.wide_markout.label each -0D00:00:00.5 0D00:01  ->  ("neg_500";"60000")
.qpipe.transform.wide_markout.label:{[h] ms:`long$h%0D00:00:00.001; $[ms<0; "neg_",string neg ms; string ms]}

/ The column suffix of each horizon, in .qpipe.transform.wide_markout.horizons' order.
/ @return strings
/ @eg .qpipe.transform.wide_markout.labels[]  ->  ("neg_500";"1000";"10000";"60000")
.qpipe.transform.wide_markout.labels:{[] .qpipe.transform.wide_markout.label each .qpipe.transform.wide_markout.horizons}

/ The columns each horizon contributes to a by-fill row, from the long row's: markout_<h> is markout_bps, in basis points.
.qpipe.transform.wide_markout.per_horizon:`ref_time`ref_mid`markout`status!`ref_time`ref_mid`markout_bps`status

/ The long rows of one window pivoted to one row per fill: the fill's columns, then ref_time_<h>, ref_mid_<h>, markout_<h> (bps) and status_<h>
/ for each horizon h. Every fill has a row at every horizon and the long rows are sorted by fill and then horizon, so each horizon's rows
/ line up with the fills.
/ @param long rows in wide_book_marks' columns
/ @return rows in book_marks_by_fill's columns
/ @eg count .qpipe.transform.wide_markout.by_fill .qpipe.transform.wide_markout.example_expected[]  ->  60
.qpipe.transform.wide_markout.by_fill:{[long]
    if[0=count long; :0#.qetl.plant.shape `book_marks_by_fill];
    hs:.qpipe.transform.wide_markout.horizons;
    base:select time, fill_time, venue, sym, fill_id, side, price, size from long where horizon=first hs;
    part:{[long;h;lab]
        x:?[long;enlist (=;`horizon;h);0b;.qpipe.transform.wide_markout.per_horizon];
        (`$string[cols x],\:"_",lab) xcol x}[long]'[hs;.qpipe.transform.wide_markout.labels[]];
    if[not all (count base)=count each part; '"by_fill: a fill without a row at every horizon"];
    (cols .qetl.plant.shape `book_marks_by_fill) xcols base,'/part}

/ The by-fill markouts of one window, read through the wide layout.
/ @param crypto_book the window's books
/ @param books_context the books just before and just after it
/ @return rows in book_marks_by_fill's columns, one per fill
.qpipe.transform.wide_markout.by_fill_markouts:{[crypto_book;books_context]
    .qpipe.transform.wide_markout.by_fill .qpipe.transform.wide_markout.markouts[crypto_book;books_context]}

/ By-fill rows back to (fill_id; horizon; status) per fill and horizon, in fill order: what strict mode's message reads.
/ @param rows rows in book_marks_by_fill's columns
/ @return fill_id, horizon and status, one row per fill and horizon
/ @private
.qpipe.transform.wide_markout.by_fill_statuses:{[rows]
    x:raze {[rows;h;lab] ([] fill_time:rows`fill_time; fill_id:rows`fill_id; horizon:(count rows)#h; status:rows`$"status_",lab)}[rows]'[.qpipe.transform.wide_markout.horizons;.qpipe.transform.wide_markout.labels[]];
    delete fill_time from `fill_time`horizon xasc x}

/ The by-fill worker's quality check: a side other than +1 or -1, or a horizon whose markout is null exactly when its status is `ok, is a
/ row the transform cannot have made; in strict mode every horizon that found no market data fails the window too.
/ @param batch rows in book_marks_by_fill's columns
/ @return no failures, or one row per offence: check, status and detail
.qpipe.transform.wide_markout.by_fill_quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    labs:.qpipe.transform.wide_markout.labels[];
    incon:any {[b;lab] (`ok=b`$"status_",lab)=null b`$"markout_",lab}[batch] each labs;
    bad:sum incon or not batch[`side] in -1 1;
    f:$[bad;
        ([] check:enlist `consistent_rows; status:enlist `fail; detail:enlist string[bad]," row(s) the transform cannot have made");
        .qetl.job.bounded.no_failures[]];
    if[not .qpipe.transform.wide_markout.strict[]; :f];
    d:.qpipe.transform.wide_markout.describe_missing .qpipe.transform.wide_markout.by_fill_statuses batch;
    $[count d; f,([] check:enlist `market_data_found; status:enlist `fail; detail:enlist "strict mode: ",d); f]}

/ Whether strict mode is on: UQF_WIDE_MARKOUT_STRICT set to 1, true, yes or on, in the process that runs the worker.
/ @return a boolean
.qpipe.transform.wide_markout.strict:{[] (`$lower getenv `UQF_WIDE_MARKOUT_STRICT) in `1`true`yes`on}

/ The markouts that found no market data: every row whose status is not `ok.
/ @param rows wide_book_marks rows
/ @return those rows
/ @eg count .qpipe.transform.wide_markout.missing ([] status:`ok`stale`one_sided`ok)  ->  2
.qpipe.transform.wide_markout.missing:{[rows] select from rows where status<>`ok}

/ What strict mode says about the markouts that found no market data: how many, by status, and the first few by fill and horizon. Empty
/ when there are none.
/ @param rows wide_book_marks rows
/ @return a string
/ @eg .qpipe.transform.wide_markout.describe_missing ([] fill_id:enlist "synth-V-X-1"; horizon:enlist 0D00:01; status:enlist `stale)  ->  "1 markout(s) found no market data (stale 1); first: synth-V-X-1 at 0D00:01:00.000000000 (stale)"
.qpipe.transform.wide_markout.describe_missing:{[rows]
    m:.qpipe.transform.wide_markout.missing rows;
    if[0=count m; :""];
    by_status:exec count i by status from m;
    s:", " sv {[k;v] string[k]," ",string v}'[key by_status;value by_status];
    f:3 sublist m;
    first_few:", " sv {[i;h;s] i," at ",string[h]," (",string[s],")"}'[f`fill_id;f`horizon;f`status];
    string[count m]," markout(s) found no market data (",s,"); first: ",first_few}

/ Strict mode on demand: the rows if every markout found its market data, a signal naming the ones that did not otherwise.
/ @param rows wide_book_marks rows
/ @return rows
/ @throws wide_markout: <n> markout(s) found no market data ... when any row's status is not `ok
.qpipe.transform.wide_markout.require_market_data:{[rows]
    d:.qpipe.transform.wide_markout.describe_missing rows;
    if[count d; '"wide_markout: ",d];
    rows}

/ The books a window is made of, for the examples, the fixture and the tests: n books of one (sym, venue), `step` apart from t0, two levels
/ a side, the mid walking a pattern of 0.5 steps shifted by `lag`, the spread 0.2 wide.
/ @param t0 the first book's time
/ @param step the time between books
/ @param n how many books
/ @param sym the sym
/ @param venue the venue
/ @param lag a shift of the mid's pattern, so two series differ
/ @return crypto_book rows: time, venue, sym and the four list columns
/ @eg count .qpipe.transform.wide_markout.books[2026.09.22D10:00:00;0D00:00:01;5;`X;`V;0]  ->  5
.qpipe.transform.wide_markout.books:{[t0;step;n;sym;venue;lag]
    k:til n;
    mid:100f+(0.5f*(lag rotate 0 1 2 1 0 -1 -2 -1f) k mod 8);
    ([] time:t0+(step*k); venue:n#venue; sym:n#sym;
        bid_prices:{[m] m-0.1 0.2}each mid; bid_sizes:{[i] 1 2f+i mod 3}each k;
        ask_prices:{[m] m+0.1 0.2}each mid; ask_sizes:{[i] 2 1f+i mod 2}each k)}

/ One book of X on V, for the example: time, then each side's two levels.
/ @private
.qpipe.transform.wide_markout.example_book:{[t;b;a] ([] time:enlist t; venue:enlist `V; sym:enlist `X; bid_prices:enlist (b;b-0.1); bid_sizes:enlist 1 2f; ask_prices:enlist (a;a+0.1); ask_sizes:enlist 3 4f)}

/ The example's input: four books of X on V in the hour from 10:00, and one two seconds before it that prices the first fill.
/ @return `crypto_book`books_context!(...)
/ @private
.qpipe.transform.wide_markout.example_inputs:{[]
    e:.qpipe.transform.wide_markout.example_book;
    w:e[2026.09.22D10:00:05;100.0;100.2],e[2026.09.22D10:00:30;100.4;100.6],e[2026.09.22D10:01:00;100.1;100.3],e[2026.09.22D10:01:08;100.2;100.4];
    `crypto_book`books_context!(w;e[2026.09.22D09:59:58;99.9;100.1])}

/ The example's markouts, worked by hand from its books, at -500ms, 1s, 10s and 1m. Two grid points have a fresh book: 10:00 (the 09:59:58
/ book, a buy at its ask 100.1) and 10:01 (the 10:01:00 book, a sell at its bid 100.1); from 10:02 the newest book is 52 seconds old or
/ older, so the 58 grid points 10:02 to 10:59 are unpriced, alternating sides from a buy at 10:02, every horizon `unpriced with nothing else
/ but the side. The buy's -500ms mark (09:59:59.5) reads the book that priced it. The sell's -500ms mark (10:00:59.5) finds the 10:00:30
/ book, 29.5 seconds old, and its 1m mark (10:02:00) the 10:01:08 one, 52 seconds old: both `stale, with a null markout and the stale
/ book's prices beside them.
/ @return rows in wide_book_marks' columns
/ @private
.qpipe.transform.wide_markout.example_expected:{[]
    f0:2026.09.22D10:00:00; f1:2026.09.22D10:01:00;
    ft:(4#f0),4#f1;
    side:1 1 1 1 -1 -1 -1 -1;
    rt:2026.09.22D09:59:58 2026.09.22D09:59:58 2026.09.22D10:00:05 2026.09.22D10:01:00 2026.09.22D10:00:30 2026.09.22D10:01:00 2026.09.22D10:01:08 2026.09.22D10:01:08;
    rb:99.9 99.9 100.0 100.1 100.4 100.1 100.2 100.2;
    ra:100.1 100.1 100.2 100.3 100.6 100.3 100.4 100.4;
    mid:0.5*(rb+ra);
    st:`ok`ok`ok`ok`stale`ok`ok`stale;
    priced:([] time:ft; fill_time:ft; venue:8#`V; sym:8#`X; fill_id:{"synth-V-X-",string x} each ft;
        side:side; price:8#100.1; size:8#0.01; horizon:8#.qpipe.transform.wide_markout.horizons; ref_time:rt; ref_bid:rb; ref_ask:ra; ref_mid:mid;
        markout_bps:?[st=`ok;1e4*side*(mid-100.1)%100.1;0n]; status:st);
    g:2026.09.22D10:02+(0D00:01*til 58);
    ug:raze 4#'g;
    unpriced:([] time:ug; fill_time:ug; venue:232#`V; sym:232#`X; fill_id:{"synth-V-X-",string x} each ug;
        side:raze 4#'58#1 -1; price:232#0n; size:232#0.01; horizon:232#.qpipe.transform.wide_markout.horizons;
        ref_time:232#0Np; ref_bid:232#0n; ref_ask:232#0n; ref_mid:232#0n; markout_bps:232#0n; status:232#`unpriced);
    priced,unpriced}

/ The rows of a batch that must not be published, for both workers. Always: a side other than +1 or -1, a priced row whose price is not
/ positive or an unpriced row with a price, an `ok row with no markout or a row of any other status with one. In strict mode
/ (UQF_WIDE_MARKOUT_STRICT), also every markout that found no market data.
/ @param batch the transformed rows
/ @return no failures, or one row per offence: check, status and detail
.qpipe.transform.wide_markout.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    bad:count select from batch where (not side in -1 1) or ((status=`unpriced)=not null price) or ((status<>`unpriced)&not price>0) or (status=`ok)=null markout_bps;
    f:$[bad;
        ([] check:enlist `consistent_rows; status:enlist `fail; detail:enlist string[bad]," row(s) the transform cannot have made");
        .qetl.job.bounded.no_failures[]];
    if[not .qpipe.transform.wide_markout.strict[]; :f];
    d:.qpipe.transform.wide_markout.describe_missing batch;
    $[count d; f,([] check:enlist `market_data_found; status:enlist `fail; detail:enlist "strict mode: ",d); f]}

/ What a run records about its window, for both workers.
/ @param batch the transformed rows
/ @return the fills, the markouts and how many found their market data
.qpipe.transform.wide_markout.facts:{[batch]
    if[0=count batch; :(enlist `window)!enlist "empty window"];
    `fills`markouts`ok`missing!(count distinct batch`fill_id;count batch;sum `ok=batch`status;sum `ok<>batch`status)}

/ ------------------------------------------------------------------------------------------------------------------------------ the source

.qpipe.source.hdb_wide_book.source_name:`hdb_wide_book

/ The columns the adapter returns: a book's time, its (sym, venue) and the four ladders, as list columns (a general column's meta type is " ").
.qpipe.source.hdb_wide_book.columns:`time`venue`sym`bid_prices`bid_sizes`ask_prices`ask_sizes
.qpipe.source.hdb_wide_book.types:"pss    "

/ The column the window is taken on: the plant's receipt stamp, crypto_book's partition and sort clock.
.qpipe.source.hdb_wide_book.time_column:`time

/ Two books of one (sym, venue) can share a stamp, so this is not unique to a row; the worker writes by its own target_key.
.qpipe.source.hdb_wide_book.row_key:`sym`venue`time

.qpipe.source.hdb_wide_book.tz:`UTC

/ What the adapter reads from the physical table.
.qpipe.source.hdb_wide_book.raw:enlist[`crypto_book]!enlist ([] time:`timestamp$(); venue:`symbol$(); sym:`symbol$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:())

/ The supporting input: the books around the window, read by the transform as `books_context`.
.qpipe.source.hdb_wide_book.supporting:enlist[`books_context]!enlist .qetl.plant.columns[`crypto_book;.qpipe.source.hdb_wide_book.columns]

/ How far before a window its books are read: max_age, for the book that prices the first grid point, past the longest pre-trade
/ horizon, for the book that marks it.
/ @return a timespan
/ @eg .qpipe.source.hdb_wide_book.before[]  ->  0D00:00:05.500000000
.qpipe.source.hdb_wide_book.before:{[] .qpipe.transform.wide_markout.max_age+0D|neg min .qpipe.transform.wide_markout.horizons}

/ How far after a window its books are read: the longest horizon, which the last grid point's last mark reaches.
/ @return a timespan
/ @eg .qpipe.source.hdb_wide_book.after[]  ->  0D00:01:00.000000000
.qpipe.source.hdb_wide_book.after:{[] max .qpipe.transform.wide_markout.horizons}

/ The books of [from_ts; to_ts), from the HDB; the enumerated symbols are decoded there, so the rows arrive as plain symbols however the handle
/ carries an enumeration. What runs on the HDB: `query` sends it through .qetl.source.ipc. Each date the window touches is selected by its
/ date alone - the shape that keeps a partitioned select memory-mapped - and only the window's rows are then indexed out of it.
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return the books, by time
/ @private
.qpipe.source.hdb_wide_book.rows:{[from_ts;to_ts]
    d0:`date$from_ts;
    / every date the window touches, held or not: a date the HDB lacks selects no row, and listing the partitions would touch them all
    ds:d0+til 1+(`date$to_ts-1)-d0;
    e:([] time:`timestamp$(); venue:`symbol$(); sym:`symbol$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:());
    one:{[f;t;d]
        b:select time, venue, sym, bid_prices, bid_sizes, ask_prices, ask_sizes from `crypto_book where date=d;
        b:b where (b[`time]>=f)&b[`time]<t;
        flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip b}[from_ts;to_ts];
    `time xasc e,raze one each ds}

/ The window's books, and the books around it. One read of [range_from - before[]; range_to + the longest horizon), split at the window's
/ bounds. `time` is the partition's clock, so the date constraint needs no margin.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `crypto_book`books_context!(the window's books; the books around it)
.qpipe.source.hdb_wide_book.query:{[h;range_from;range_to]
    r:.qetl.source.ipc[h;.qpipe.source.hdb_wide_book.rows;range_from-.qpipe.source.hdb_wide_book.before[];range_to+.qpipe.source.hdb_wide_book.after[]];
    inside:(r[`time]>=range_from)&r[`time]<range_to;
    `crypto_book`books_context!(r where inside;r where not inside)}

/ The instant through which a window's markouts can be computed: the newest book the HDB holds, less the longest horizon - a fill marked
/ beyond the newest book would be marked against books that have not arrived. -0Wp when the HDB holds no book. The newest book is read by
/ .qetl.mapped.newest_stamp, the newest partition holding a book first, so the read does not grow with the history the HDB holds - and
/ capped at what that partition's date can vouch for (.qetl.mapped.held_cap, #3342).
/ @param h an open handle to the HDB
/ @return the exclusive instant
/ @eg .qpipe.source.hdb_wide_book.complete_through[{2026.09.22D10:30:00}]  ->  2026.09.22D10:29:00.000000000
.qpipe.source.hdb_wide_book.complete_through:{[h]
    t:.qetl.source.ipc_call[h;{[a] .qetl.mapped.newest_stamp[a;`time]};enlist `crypto_book];
    $[(null t) or t=-0Wp; -0Wp; t-.qpipe.source.hdb_wide_book.after[]]}

/ The fixture: the hour from 10:00 on 2026.09.22, X on binance_spot a book every second throughout, Y on bybit_spot a book every second but
/ silent from 10:30 to 10:33 - so some of Y's markouts find no fresh book and are `stale - and the books around the hour.
/ @return `crypto_book`books_context!(...)
/ @eg count .qpipe.source.hdb_wide_book.fixture[]`crypto_book  ->  7020
.qpipe.source.hdb_wide_book.fixture:{[]
    t0:2026.09.22D10:00:00;
    x:.qpipe.transform.wide_markout.books[t0-0D00:00:03;0D00:00:01;3666;`X;`binance_spot;0];
    y:.qpipe.transform.wide_markout.books[t0-0D00:00:03;0D00:00:01;3666;`Y;`bybit_spot;3];
    y:select from y where not time within (t0+0D00:30;t0+0D00:33-0D00:00:00.000000001);
    b:`time xasc x,y;
    inside:(b[`time]>=t0)&b[`time]<t0+0D01;
    `crypto_book`books_context!(b where inside;b where not inside)}

.qetl.source.define[.qpipe.source.hdb_wide_book.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`raw`supporting`complete_through!
    (.qpipe.source.hdb_wide_book.source_name;`crypto_book;.qpipe.source.hdb_wide_book.time_column;.qpipe.source.hdb_wide_book.row_key;.qpipe.source.hdb_wide_book.columns;.qpipe.source.hdb_wide_book.types;.qpipe.source.hdb_wide_book.query;.qpipe.source.hdb_wide_book.fixture;.qpipe.source.hdb_wide_book.tz;.qpipe.source.hdb_wide_book.raw;.qpipe.source.hdb_wide_book.supporting;.qpipe.source.hdb_wide_book.complete_through)];

/ The transform. Its example is worked by hand (example_expected), so neither the widening nor the as-of joins are trusted.
.qetl.transform.define[`wide_markout;`inputs`output`fn`examples!(
    `crypto_book`books_context!(2#enlist .qetl.plant.columns[`crypto_book;.qpipe.source.hdb_wide_book.columns]);
    .qetl.plant.shape `wide_book_marks;
    {[crypto_book;books_context] .qpipe.transform.wide_markout.markouts[crypto_book;books_context]};
    enlist `inputs`expected!(.qpipe.transform.wide_markout.example_inputs[];.qpipe.transform.wide_markout.example_expected[]))];

/ The same markouts as wide_markout, one row per fill: the hand-worked example pivoted.
.qetl.transform.define[`book_marks_by_fill;`inputs`output`fn`examples!(
    `crypto_book`books_context!(2#enlist .qetl.plant.columns[`crypto_book;.qpipe.source.hdb_wide_book.columns]);
    .qetl.plant.shape `book_marks_by_fill;
    {[crypto_book;books_context] .qpipe.transform.wide_markout.by_fill_markouts[crypto_book;books_context]};
    enlist `inputs`expected!(.qpipe.transform.wide_markout.example_inputs[];.qpipe.transform.wide_markout.by_fill .qpipe.transform.wide_markout.example_expected[]))];

/ The same markouts, read in the nested layout: the same hand-worked example, because nothing after the level-0 read differs.
.qetl.transform.define[`nested_markout;`inputs`output`fn`examples!(
    `crypto_book`books_context!(2#enlist .qetl.plant.columns[`crypto_book;.qpipe.source.hdb_wide_book.columns]);
    .qetl.plant.shape `nested_book_marks;
    {[crypto_book;books_context] .qpipe.transform.wide_markout.nested_markouts[crypto_book;books_context]};
    enlist `inputs`expected!(.qpipe.transform.wide_markout.example_inputs[];.qpipe.transform.wide_markout.example_expected[]))];

\d .
