/ segment_market.q - the market's state at a trade, as flow segmentation's features (.qetl.segment, #3051).
/ .
/ The features so far describe the trade: its markout curve, size, side and time of day. A trade is also made INTO a market - a book that
/ was lopsided, wide, or moving - and the library already has the primitives that describe one (.qf.mkt.order_book_imbalance, microprice,
/ spread_bps, ofi and the new vol_rv). This file makes them features, with ONE shared input: the market's books, gathered once per
/ run and read by every feature that asks for them.
/ .
/ THE INPUT is a TAPE: the books of each trade's (instrument; venue) over [trade time - reach, trade time], as .qetl.mapped.window_books
/ reads them where the market is mapped - the book in force at the window's start, then every book before the trade, each with its ladder
/ cut to five levels - and one flat table in memory, arranged by market_data's declared sort and under ITS column names. Nothing after a
/ trade is in the tape of that trade. `reach` is how far back the features asked for, the longest of them; a run that needs only the
/ book AT a trade has a reach of zero, and its tape is one book per (trade; venue).
/ .
/ WHICH COLUMNS OF A TRADE PLAY WHICH PART is declared once, in `roles`, the way .qetl.mapped.roles declares it for the books: the
/ instrument, the venue and the as-of time of a trade, matched by POSITION to the declared sort's equality keys and as-of column. Nothing
/ here names `venue` or `sym` of the market.
/ .
/ WHAT `attach` ADDS to the trade table, so a feature is a plain function of the trade table it already reads:
/   book_age       how long before the trade the book in force (the newest strictly before it) was stamped; null when the trade's (instrument; venue) had none
/   bid_prices, bid_sizes, ask_prices, ask_sizes   that book's five levels (empty when there was none)
/   tape_lo, tape_hi   the rows of the tape [lo; hi) a trade's window holds, the last being the book in force. A feature reading a window
/                      takes them through `windows`, which also applies the feature's own reach
/ and the tape itself is `ctx.tape`.
/ .
/ A BOOK THAT IS TOO OLD IS NO STATE. A book older than a feature's `max_age` at the trade gives a NULL, never the older state and never a
/ fill: the framework already sets a trade with a null measured coordinate aside as incomplete, and says how many. The live job does the
/ same by assigning no trade whose market-state coordinate is null, so live and batch agree on which trades are assigned.
/ .
/ WINDOWS LOOK BACK ONLY, AND STRICTLY. A feature reads the books STRICTLY before the trade - never one after it, and not one stamped at its
/ own instant, which is usually the book the trade itself left - so a trade's coordinate is a function of what was known before it.
/ The book in force at the window's start counts when it is no older than `max_age` there; one older makes the feature null, not a shorter window.
/ .
/ FEATURES (the defaults are the issue's; each is overridable per segmentation, as every feature's are):
/   book_imbalance   .qf.mkt.order_book_imbalance over 5 levels (1 to the 5 the tape keeps; a side with fewer is summed over the levels it has), in [-1, 1]; null on a book with no size at all (the primitive says 0)
/   spread_bps       .qf.mkt.spread_bps of the book at the trade
/   microprice_gap   the trade's price against the microprice, in bps of it: 1e4 x (price - microprice) / microprice
/   realised_vol_30s, realised_vol_5m   .qf.mkt.vol_rv (through vol_measure) of the mid over the previous 30 seconds and 5 minutes on a 1 second grid, in bps
/   ofi_10s          the sum of .qf.mkt.ofi over the books of the previous 10 seconds, the book in force at their start the base
/ None is in public_trade_curve, whose config_id is unchanged by this file; public_trade_market_state is the segmentation that uses them.
/ A market feature belongs to an entity of ONE trade: a mean over an entity's trades would average past a null.

\d .

/ The trade columns that play the market's instrument, venue and as-of time: matched to the declared sort by position.
.qetl.segment.market.roles:`sym`venue`source_time

/ How many levels of a ladder a tape keeps, and the columns that hold them.
.qetl.segment.market.levels:5
.qetl.segment.market.ladders:`bid_prices`bid_sizes`ask_prices`ask_sizes

/ The columns attach adds to a trade table: what a feature of the market's state names in its `needs`.
.qetl.segment.market.columns:`book_age`tape_lo`tape_hi,.qetl.segment.market.ladders

/ How many days either side of a trade's date its books may be stored (the partition is the plant's receipt date, the time the source's
/ stamp), and a day more for the book in force from before midnight; and the most books a run's tape may hold.
.qetl.segment.market.skew:2
.qetl.segment.market.cap:5000000

/ market_data's declared sort: what a tape is arranged by, under whose names it comes. Needs the plant loaded.
/ @return the sort columns in order: the equality keys, then the as-of column
/ @eg .qetl.segment.market.order[]  ->  `sym`venue`source_time
.qetl.segment.market.order:{[] .qetl.mapped.order_of `market_data}

/ A tape with no book, typed.
/ @return the empty tape, arranged
/ @eg count .qetl.segment.market.empty_tape[]  ->  0
.qetl.segment.market.empty_tape:{[]
    .qetl.mapped.arrange[.qetl.segment.market.order[];.qetl.mapped.window_empty .qetl.segment.market.order[]]}

/ Does a feature that needs these trade columns read the market's state?
/ @param needs a feature's needs
/ @return 1b when any of them is a column attach adds
/ @eg .qetl.segment.market.reads `book_age`price  ->  1b
.qetl.segment.market.reads:{[needs] 0<count needs inter .qetl.segment.market.columns}

/ Does a registered segmentation read the market's state: does one of its features need what attach adds?
/ @param name a registered segmentation
/ @return 1b when it does
/ @eg .qetl.segment.market.needed `public_trade_curve  ->  0b
.qetl.segment.market.needed:{[name]
    fl:((.qetl.segment.def name)`spec)`features;
    any {[f] .qetl.segment.market.reads (.qetl.segment.part_def["feature";.qetl.segment.features;f 0])`needs} each fl}

/ How far back a registered segmentation's features read the market: the longest of their reaches, at their params.
/ @param name a registered segmentation
/ @return a timespan, zero when every feature reads the book at the trade alone
/ @eg .qetl.segment.market.reach `public_trade_curve  ->  0D00:00:00.000000000
.qetl.segment.market.reach:{[name]
    fl:((.qetl.segment.def name)`spec)`features;
    max 0D,{[f] ((.qetl.segment.part_def["feature";.qetl.segment.features;f 0])`reach) f 2} each fl}

/ The (instrument; venue; time) of trades as the probes a tape is read for, under the declared sort's names.
/ @param trades a table with the columns of roles (a markout table has them)
/ @return the distinct probes
/ @throws error naming the columns trades lacks
/ @eg count .qetl.segment.market.probes ([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:00)  ->  1
.qetl.segment.market.probes:{[trades]
    rl:.qetl.segment.market.roles;
    if[count miss:rl except cols trades; '"segment: the trades lack ",(", " sv string miss),", which the market is read by"];
    o:.qetl.segment.market.order[];
    if[3<>count o; '"segment: the market is read by an instrument, a venue and an as-of column, not by ",string count o];
    distinct o xcol rl#trades}

/ What the HDB is asked for the books a segmentation's trades need: the argument of .qetl.mapped.window_books.
/ @param name a registered segmentation
/ @param trades a table with the columns of roles
/ @return the dictionary window_books takes
/ @eg (.qetl.segment.market.read_args[`public_trade_curve;([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:00)])`levels  ->  5
.qetl.segment.market.read_args:{[name;trades]
    `order`probes`reach`skew`levels`cap!(.qetl.segment.market.order[];.qetl.segment.market.probes trades;.qetl.segment.market.reach name;.qetl.segment.market.skew;.qetl.segment.market.levels;.qetl.segment.market.cap)}

/ Trades with the market's state attached: their book in force, its age, and where their windows are in the tape.
/ @param t trades, with the columns of roles
/ @param tape the books, arranged by the declared sort (the arrange is the caller's: every row index here is a position in THIS tape)
/ @param reach how far back the windows reach
/ @return t with book_age (how long before the trade the newest book strictly before it was stamped), tape_lo, tape_hi and the four ladders
/ @throws error when the tape is not arranged, or t lacks a column of roles
/ @eg cols .qetl.segment.market.attach[([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:00);.qetl.segment.market.empty_tape[];0D]  ->  `sym`venue`source_time`book_age`tape_lo`tape_hi`bid_prices`bid_sizes`ask_prices`ask_sizes
.qetl.segment.market.attach:{[t;tape;reach]
    rl:.qetl.segment.market.roles;
    if[count miss:rl except cols t; '"segment: the trades lack ",(", " sv string miss),", which the market is read by"];
    o:.qetl.segment.market.order[];
    ks:-1_o;
    ac:last o;
    .qetl.mapped.require_arranged[`segment;o;tape];
    n:count t;
    t1:t rl 2;
    keys_:{[t;c] t c}[t] each 2#rl;
    / the books STRICTLY before the trade: one stamped at the trade's own instant is, more often than not, the book its fill produced, and a feature
    / that reads it reads the trade's effect as the state the trade was made into. The plan reads books at or before its t1, so it is asked for
    / one nanosecond less (and a window's start moves with it, to stay before its end)
    before:t1-1;
    pr:flip (ks,`t0`t1)!(keys_,(enlist before-reach),enlist before);
    pl:.qetl.mapped.win.plan[o;tape;pr];
    has:0<pl`rows;
    lo:?[has;pl`from_ix;0];
    hi:lo+pl`rows;
    pos:?[has;hi-1;0];
    stamp:$[count tape; (tape ac) pos; n#0Np];
    age:?[has;t1-stamp;0Nn];
    ladder:{[tape;n;has;pos;c]
        if[0=count tape; :n#enlist `float$()];
        v:(tape c) pos;
        miss:where not has;
        @[v;miss;:;(count miss)#enlist `float$()]}[tape;n;has;pos] each .qetl.segment.market.ladders;
    t,'flip (`book_age`tape_lo`tape_hi,.qetl.segment.market.ladders)!(enlist age),(enlist lo),(enlist hi),ladder}

/ Refuse a call that cannot give a segmentation its market: the version of a function that takes no books, for a segmentation that reads them.
/ A forgotten tape would otherwise be an empty market, every trade without a book and the whole window set aside as incomplete.
/ @param name a registered segmentation
/ @param fn the function called, for the message
/ @return null
/ @throws error naming the segmentation and the function that takes the books
/ @eg .qetl.segment.market.refuse_without_tape[`public_trade_curve;`run]
.qetl.segment.market.refuse_without_tape:{[name;fn]
    if[.qetl.segment.market.needed name; '"segment: ",string[name]," reads the market's state, so ",string[fn]," cannot run it without the books - call ",string[fn],"_with and give it the tape"];
    }

/ The books a live job keeps, and what that cost it: the newest of every (instrument; venue) run, bounded in time and in rows - what attach reads, from what is in memory.
/ .
/ A run keeps every book of the last `span` before `now` and the one in force at the start of that (the latest before it), then at most the
/ newest `cap` of those. So a run's latest book is never lost to age alone: a quiet venue's last book stays the book in force.
/ .
/ What it drops is a PREFIX of the run, and the newest book dropped is returned with the run: a window that starts before the books that are left
/ cannot be told from one that starts where the market did (see `whole`), unless the buffer says it lost some.
/ @param tape the books, any order
/ @param now the instant the span is counted back from
/ @param span how long a book is kept
/ @param cap the most books of one run
/ @return a dictionary: `kept`, the books kept (arranged), and `lost`, a table of each run that lost a book with the as-of time of its newest one lost
/ @eg count (.qetl.segment.market.trim[.qetl.segment.market.empty_tape[];2026.09.17D10:00:00;0D00:15;100])`kept  ->  0
.qetl.segment.market.trim:{[tape;now;span;cap]
    o:.qetl.segment.market.order[];
    nolost:update lost:`timestamp$() from 0#(-1_o)#tape;
    if[0=count tape; :`kept`lost!(.qetl.mapped.arrange[o;tape];nolost)];
    / the order is found on the sort columns alone, and only the books KEPT are gathered, once: the ladders are never sorted whole (#3102)
    ord:(o xasc (o#tape),'([] ri:til count tape))`ri;
    srt:(o#tape) ord;
    tm:srt last o;
    cutoff:now-span;
    runs:value group (-1_o)#srt;
    per:{[tm;cutoff;cap;i]
        ts:tm i;
        start:0|(sum ts<cutoff)-1;
        k:neg[cap] sublist i start+til (count i)-start;
        nd:(count i)-count k;
        (k;i 0;$[nd>0; tm i nd-1; 0Np])}[tm;cutoff;cap] each runs;
    ix:raze per@\:0;
    gone:per where not null per@\:2;
    lost:$[count gone; update lost:gone@\:2 from (-1_o)#srt gone@\:1; nolost];
    / ix walks the runs in order and each run ascending, so the books gathered are arranged: only the attribute is put back
    `kept`lost!(@[tape ord ix;first o;`p#];lost)}

/ The books a live job keeps: `trim`'s books alone.
/ @param tape the books, any order
/ @param now the instant the span is counted back from
/ @param span how long a book is kept
/ @param cap the most books of one run
/ @return the books kept, arranged
/ @eg count .qetl.segment.market.keep[.qetl.segment.market.empty_tape[];2026.09.17D10:00:00;0D00:15;100]  ->  0
.qetl.segment.market.keep:{[tape;now;span;cap] (.qetl.segment.market.trim[tape;now;span;cap])`kept}

/ What a buffer has lost, joined with what it lost before: the newest of each run.
/ @param old the runs that had lost books, with the as-of time of the newest
/ @param new the same, of one more trim
/ @return one row per run, the later of the times
/ @eg count .qetl.segment.market.merge_lost[0#update lost:`timestamp$() from 0#(-1_.qetl.segment.market.order[])#.qetl.segment.market.empty_tape[];0#update lost:`timestamp$() from 0#(-1_.qetl.segment.market.order[])#.qetl.segment.market.empty_tape[]]  ->  0
.qetl.segment.market.merge_lost:{[old;new]
    both:old,new;
    if[0=count both; :both];
    ks:-1_.qetl.segment.market.order[];
    0!?[both;();ks!ks;enlist[`lost]!enlist (max;`lost)]}  / not a query: groups books already in memory

/ Do the books a buffer holds cover each trade's window, as they would if the buffer had lost none?
/ .
/ A window is whole when the book in force at its start is held, or when the buffer lost nothing of that run. A run that lost a book whose first
/ kept book is after the window's start has dropped what the batch reads as the window's base: a base within max_age is a book the feature uses, and
/ one older than it makes the feature NULL in the batch (windows_with), so a buffer that no longer holds it cannot tell the two apart and
/ would compute a SHORTER window the batch never computes. Such a trade is not assigned - the same as a trade with no books.
/ @param name a registered segmentation
/ @param t trades, with the columns of roles
/ @param tape the books the buffer holds, arranged
/ @param lost the runs the buffer lost books of, with the newest lost (`trim`)
/ @return a boolean per trade
/ @eg .qetl.segment.market.whole[`public_trade_curve;([] sym:enlist `a);.qetl.segment.market.empty_tape[];0#update lost:`timestamp$() from 0#(-1_.qetl.segment.market.order[])#.qetl.segment.market.empty_tape[]]  ->  ,1b
.qetl.segment.market.whole:{[name;t;tape;lost]
    n:count t;
    if[(0=n) or (0=count lost) or not .qetl.segment.market.needed name; :n#1b];
    o:.qetl.segment.market.order[];
    ks:-1_o;
    rl:.qetl.segment.market.roles;
    t0:(t rl 2)-.qetl.segment.market.reach name;
    if[0=count tape; :n#1b];
    pk:flip t 2#rl;
    first_:0!?[tape;();ks!ks;enlist[`first_]!enlist (min;last o)];  / not a query: groups books already in memory
    lv:(lost`lost) (flip lost ks)?pk;
    fv:(first_`first_) (flip first_ ks)?pk;
    not (not null lv) and fv>t0}

/ Books from a stream of market_data rows, as a tape takes them: the declared columns and the ladders cut to the levels a tape keeps.
/ @param x market_data rows
/ @return the rows of a tape
/ @throws error naming a column x lacks
/ @eg count .qetl.segment.market.rows_of 0#.qetl.plant.shape `market_data  ->  0
.qetl.segment.market.rows_of:{[x]
    o:.qetl.segment.market.order[];
    cs:o,.qetl.segment.market.ladders;
    if[count miss:cs except cols x; '"segment: the books lack ",", " sv string miss];
    t:cs#x;
    @[t;.qetl.segment.market.ladders;{[lv;c] lv sublist/: c}[.qetl.segment.market.levels]]}

/ The trades with the market attached when the segmentation reads it, else as they are.
/ @param name a registered segmentation
/ @param t the trades
/ @param tape the books, arranged
/ @return t, with the market's state when a feature of the segmentation needs it
/ @eg count .qetl.segment.market.frame[`public_trade_curve;([] sym:enlist `a);.qetl.segment.market.empty_tape[]]  ->  1
.qetl.segment.market.frame:{[name;t;tape]
    $[.qetl.segment.market.needed name; .qetl.segment.market.attach[t;tape;.qetl.segment.market.reach name]; t]}

/ Rows that stand in for trades with no market (the volatility sample a live job estimates by): the market's columns, all null.
/ @param t trades without the market's columns
/ @return t with the columns attach adds, null and empty
/ @eg cols .qetl.segment.market.blank ([] sym:enlist `a)  ->  `sym`book_age`tape_lo`tape_hi`bid_prices`bid_sizes`ask_prices`ask_sizes
.qetl.segment.market.blank:{[t]
    n:count t;
    t,'flip .qetl.segment.market.columns!(enlist n#0Nn),(enlist n#0),(enlist n#0),4#enlist n#enlist `float$()}

/ The books of each trade's window as tape rows: from the book in force at the window's start to the book at the trade, under the
/ feature's own reach and max_age. The book in force at the start is kept only when it is no older than max_age there.
/ @param t trades with the market attached
/ @param ctx the context: its tape
/ @param reach how far back this feature reads (not more than the tape holds)
/ @param max_age how old the book in force at the window's start may be
/ @return a list of long vectors, the tape rows of each trade's window, ascending
/ @eg .qetl.segment.market.windows[([] source_time:enlist 2026.09.17D10:00:10;tape_lo:enlist 0;tape_hi:enlist 2);enlist[`tape]!enlist ([] source_time:2026.09.17D10:00:02 2026.09.17D10:00:08);0D00:00:05;0D00:00:10]  ->  enlist 0 1
.qetl.segment.market.windows:{[t;ctx;reach;max_age] (.qetl.segment.market.windows_with[t;ctx;reach;max_age])`ix}

/ windows, and whether each trade's window has the base it needs.
/ .
/ A window that starts where the market has a book older than max_age is not the window the feature asks for: the book in force at its start
/ is too old to be a state, and the rows from there are the SHORTER window after it. A feature computed over that reads a quiet market where it
/ saw none (a volatility of 0, a flow of 0), so such a trade has no base and its feature is null - the trade is incomplete, as one with a stale
/ book at the trade is. A window with no book before its start at all (the market began inside it) is not stale: nothing older exists.
/ @param t trades with the market attached
/ @param ctx the context: its tape
/ @param reach how far back this feature reads
/ @param max_age how old the book in force at the window's start may be
/ @return a table: ix (the tape rows of each trade's window, ascending) and based (false where the book in force at the window's start is older than max_age)
/ @eg (.qetl.segment.market.windows_with[([] source_time:enlist 2026.09.17D10:00:40;tape_lo:enlist 0;tape_hi:enlist 2);enlist[`tape]!enlist ([] source_time:2026.09.17D10:00:00 2026.09.17D10:00:35);0D00:00:10;0D00:00:10])`based  ->  ,0b
.qetl.segment.market.windows_with:{[t;ctx;reach;max_age]
    tm:(ctx`tape) last .qetl.segment.market.order[];
    r:{[tm;reach;max_age;lo;hi;t1]
        if[lo>=hi; :(`long$();1b)];
        ix:lo+til hi-lo;
        ts:tm ix;
        t0:t1-reach;
        before:1+ts bin t0-1;  / the books stamped before t0: ts is ascending (a run), so a bisection, not a scan (#3102)
        / a book stamped exactly at the start is the one in force there: the one before it is not the base
        exact:(before<count ts) and t0=ts before;
        has_base:(before>0) and not exact;
        stale:has_base and max_age<t0-ts before-1;
        start:$[has_base and not stale; before-1; before];
        (ix start+til (count ix)-start;not stale)}[tm;reach;max_age]'[t`tape_lo;t`tape_hi;t`source_time];
    ([] ix:r@\:0; based:r@\:1)}

/ Is the book at each trade fresh enough to say what the market was?
/ @param t trades with the market attached
/ @param max_age how old the book at the trade may be
/ @return a boolean per trade
/ @eg .qetl.segment.market.fresh[([] book_age:0D00:00:01 0D00:01 0Nn);0D00:00:10]  ->  100b
.qetl.segment.market.fresh:{[t;max_age] (not null t`book_age) and (t`book_age)<=max_age}

/ frame's counterpart for rows that stand in for no trade: blank columns when the segmentation reads the market, else as they are.
/ @param name a registered segmentation
/ @param t the stand-in rows
/ @return t, with the market's columns blank when a feature of the segmentation needs them
/ @eg count .qetl.segment.market.frame_blank[`public_trade_curve;([] sym:enlist `a)]  ->  1
.qetl.segment.market.frame_blank:{[name;t] $[.qetl.segment.market.needed name; .qetl.segment.market.blank t; t]}

/ Which trades have the market state every one of a segmentation's market features gives: the live job assigns these and no others, because a
/ trade with a null coordinate is, in the batch, set aside as incomplete.
/ @param name a registered segmentation
/ @param t trades with the market attached (the first n are the ones asked about)
/ @param tape the books they were attached from
/ @param n how many of t's first rows
/ @return a boolean per trade of the first n
/ @eg .qetl.segment.market.known[`public_trade_curve;0#([] sym:`symbol$());.qetl.segment.market.empty_tape[];0]  ->  `boolean$()
.qetl.segment.market.known:{[name;t;tape;n]
    ok:n#1b;
    if[(0=n) or not .qetl.segment.market.needed name; :ok];
    head:n#t;
    ctx:enlist[`tape]!enlist tape;
    fl:((.qetl.segment.def name)`spec)`features;
    one:{[head;ctx;f]
        fd:.qetl.segment.part_def["feature";.qetl.segment.features;f 0];
        if[not .qetl.segment.market.reads fd`needs; :(count head)#1b];
        res:(fd`fn)[head;ctx;f 2];
        0=sum null value flip res}[head;ctx];
    all one each fl}

/ The one-feature-per-column table a feature returns.
/ @param name the column
/ @param v its values
/ @return a one-column table
/ @eg (.qetl.segment.market.column[`x;1 2f])`x  ->  1 2f
.qetl.segment.market.column:{[name;v] flip enlist[name]!enlist v}

/ The params every feature of the market's state takes: how old the book at the trade may be.
.qetl.segment.market.age_defaults:enlist[`max_age]!enlist 0D00:00:10

/ The check every one of them runs on its params.
/ @param p the feature's params
/ @return "" or the reason
/ @eg .qetl.segment.market.check_age enlist[`max_age]!enlist 0D00:00:10  ->  ""
.qetl.segment.market.check_age:{[p] $[not p[`max_age]>0D; "max_age must be a positive timespan"; ""]}

/ Features at the trade: one book, the one in force.
.qetl.segment.add_feature[`book_imbalance;`needs`defaults`role`level`many`revision`check`fn`reach!(
    `bid_sizes`ask_sizes`book_age;.qetl.segment.market.age_defaults,enlist[`levels]!enlist 5;`distance;`trade;0b;1;
    {[p] $[(1>p`levels) or p[`levels]>.qetl.segment.market.levels; "levels must be from 1 to ",(string .qetl.segment.market.levels)," (the levels the tape keeps)"; .qetl.segment.market.check_age p]};
    {[t;ctx;p] / noqa: QF016 a feature's fixed signature
        / a side with fewer levels than asked is the levels it has: padded with no size, as a sum over the levels present, not a null for the book
        pad:{[n;v] n#v,n#0f}[p`levels];
        bs:pad each t`bid_sizes;
        as_:pad each t`ask_sizes;
        have:0f<(sum each bs)+sum each as_;
        ok:(.qetl.segment.market.fresh[t;p`max_age]) and have;
        v:$[any ok; .qf.mkt.order_book_imbalance[bs;as_;p`levels]; (count t)#0n];
        .qetl.segment.market.column[`book_imbalance;?[ok;v;0n]]};
    {[p] 0D})];

.qetl.segment.add_feature[`spread_bps;`needs`defaults`role`level`many`revision`check`fn`reach!(
    `bid_prices`ask_prices`book_age;.qetl.segment.market.age_defaults;`distance;`trade;0b;1;
    {[p] .qetl.segment.market.check_age p};
    {[t;ctx;p] / noqa: QF016 a feature's fixed signature
        ok:.qetl.segment.market.fresh[t;p`max_age];
        v:$[any ok; .qf.mkt.spread_bps[t`bid_prices;t`ask_prices]; (count t)#0n];
        .qetl.segment.market.column[`spread_bps;?[ok;v;0n]]};
    {[p] 0D})];

.qetl.segment.add_feature[`microprice_gap;`needs`defaults`role`level`many`revision`check`fn`reach!(
    `price`bid_prices`bid_sizes`ask_prices`ask_sizes`book_age;.qetl.segment.market.age_defaults;`distance;`trade;0b;1;
    {[p] .qetl.segment.market.check_age p};
    {[t;ctx;p] / noqa: QF016 a feature's fixed signature
        ok:.qetl.segment.market.fresh[t;p`max_age];
        mp:$[any ok; .qf.mkt.microprice[t`bid_prices;t`bid_sizes;t`ask_prices;t`ask_sizes]; (count t)#0n];
        gap:1e4*((t`price)-mp)%mp;
        .qetl.segment.market.column[`microprice_gap;?[ok;gap;0n]]};
    {[p] 0D})];

/ Features over the seconds before the trade.
/ .
/ realised_vol_<window>: the mid read on a grid of `step` over the window before the trade, its log returns' root sum of squares, in bps.
/ @param name the column the feature fills
/ @param t trades with the market attached
/ @param ctx the context: its tape
/ @param p the params: window, step and max_age
/ @return a one-column table
/ @eg .qetl.segment.market.vol_of[`realised_vol_30s;0#([] sym:`symbol$());enlist[`tape]!enlist 0;`window`step`max_age!(0D00:00:30;0D00:00:01;0D00:00:10)]  ->  ([] realised_vol_30s:`float$())
.qetl.segment.market.vol_of:{[name;t;ctx;p]
    if[0=count t; :.qetl.segment.market.column[name;`float$()]];
    tape:ctx`tape;
    ts:tape last .qetl.segment.market.order[];
    wn:.qetl.segment.market.windows_with[t;ctx;p`window;p`max_age];
    ixs:wn`ix;
    / the mid of the books the windows read, not of the whole tape: the other rows are never indexed (#3102)
    used:distinct raze ixs;
    mids:(count ts)#0n;
    if[count used; mids[used]:.qf.mkt.mid_price[(tape`bid_prices) used;(tape`ask_prices) used]];
    / the params are refused by vol_measure itself, once, on an empty window; each trade is then read by rv_of, the same arithmetic without
    / the dispatcher's checks and table per trade (#3102)
    .qf.mkt.vol_measure[`rv;([] time:`timestamp$(); mid:`float$());`step`start`end!(p`step;0Np;0Np)];
    v:.qetl.segment.market.rv_of[ts;mids;p`window;p`step]'[t`source_time;ixs];
    .qetl.segment.market.column[name;?[(.qetl.segment.market.fresh[t;p`max_age]) and wn`based;1e4*v;0n]]}

/ The realised volatility (.qf.mkt.vol_rv, through vol_measure) of one trade's window: the mid of the books ix, read on a grid of step from at-window to
/ at. The same arithmetic as the dispatcher, without its per-call checks: a window with no book, or fewer than two grid mids, is null.
/ @param ts the tape's book times
/ @param mids the tape's mids
/ @param window how far back the grid starts
/ @param step the grid's spacing
/ @param at the trade's instant, where the grid ends
/ @param ix the tape rows of the window, ascending
/ @return a float, in return units (not bps)
/ @eg .qetl.segment.market.rv_of[2026.09.17D10:00:00 2026.09.17D10:00:02;100 101f;0D00:00:02;0D00:00:01;2026.09.17D10:00:02;0 1]  ->  0.009950331
.qetl.segment.market.rv_of:{[ts;mids;window;step;at;ix]
    if[0=count ix; :0n];
    n:`long$floor (`float$window)%`float$step;
    if[n<0; :0n];
    points:til 1+n;
    offsets:step*points;
    g:(at-window)+offsets;
    i:(ts ix) bin g;
    px:(mids ix) 0|i;
    px:px where (i>=0) and (not null px) and px>0f;
    r:.qf.mkt.vol_log_returns px;
    $[0=count r; 0n; sqrt 0f|sum r*r]}

/ The check of the volatility features' params.
/ @param p the feature's params
/ @return "" or the reason
/ @eg .qetl.segment.market.check_vol `window`step`max_age!(0D00:00:30;0D00:00:01;0D00:00:10)  ->  ""
.qetl.segment.market.check_vol:{[p]
    $[not p[`step]>0D; "step must be a positive timespan";
      not p[`window]>=2*p`step; "window must be at least two steps";
      not 0=(`long$p`window) mod `long$p`step; "window must be a whole number of steps";
      .qetl.segment.market.check_age p]}

/ Register a volatility feature over a window.
/ @param name the feature, which is also the column
/ @param window its default window
/ @return name
/ @eg .qetl.segment.market.add_vol[`realised_vol_eg;0D00:00:30]  ->  `realised_vol_eg
.qetl.segment.market.add_vol:{[name;window]
    .qetl.segment.add_feature[name;`needs`defaults`role`level`many`revision`check`fn`reach!(
        `source_time`book_age`tape_lo`tape_hi;`window`step`max_age!(window;0D00:00:01;0D00:00:10);`distance;`trade;0b;1;
        .qetl.segment.market.check_vol;
        {[name;t;ctx;p] .qetl.segment.market.vol_of[name;t;ctx;p]}[name];
        {[p] p`window})]}

.qetl.segment.market.add_vol[`realised_vol_30s;0D00:00:30];
.qetl.segment.market.add_vol[`realised_vol_5m;0D00:05:00];

/ ofi_<window>: the sum of the books' order flow imbalance (.qf.mkt.ofi, the touch) over the books of the window before the trade. The book in
/ force at the window's start is the base the first change is measured from, so a window with one book and no change is zero flow; a
/ window with no book is null.
.qetl.segment.add_feature[`ofi_10s;`needs`defaults`role`level`many`revision`check`fn`reach!(
    `source_time`book_age`tape_lo`tape_hi;`window`max_age!(0D00:00:10;0D00:00:10);`distance;`trade;0b;1;
    {[p] $[not p[`window]>0D; "window must be a positive timespan"; .qetl.segment.market.check_age p]};
    {[t;ctx;p]
        if[0=count t; :.qetl.segment.market.column[`ofi_10s;`float$()]];
        tape:ctx`tape;
        wn:.qetl.segment.market.windows_with[t;ctx;p`window;p`max_age];
        ixs:wn`ix;
        ofi:{[tape;ix]
            if[0=count ix; :0n];
            q:([] time:(tape last .qetl.segment.market.order[]) ix; sym:(count ix)#`x),'.qetl.segment.market.ladders#tape ix;
            sum 1_.qf.mkt.ofi[q;`x]}[tape] each ixs;
        .qetl.segment.market.column[`ofi_10s;?[(.qetl.segment.market.fresh[t;p`max_age]) and wn`based;ofi;0n]]};
    {[p] p`window})];

\d .
