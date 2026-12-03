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
    shaped:((type each prices)>=0) and (type each sizes)>=0;
    ok:shaped and (count each prices)=count each sizes;
    cnt:?[ok;count each prices;0];
    p:"f"$raze prices where ok;
    z:"f"$raze sizes where ok;
    rid:where cnt;
    valid:.qf.mkt.level_ok[p;z];
    rid:rid where valid;
    p:p where valid;
    z:z where valid;
    if[2>count p; :(rid;p;z)];
    later:1_p;
    earlier:(neg 1)_p;
    same_book:(1_rid)=(neg 1)_rid;
    unordered:same_book and $[book_side=`ask; later<earlier; later>earlier];
    keep:not rid in distinct rid 1+where unordered;
    (rid where keep;p where keep;z where keep)}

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
    touched:"j"$sum each starts cut consumed>0f;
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

\d .
