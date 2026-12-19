/ benchmarks_parent.q - the reference prices of a PARENT order (.qf.exec, #3067): the arrival mid and touch, the
/ microprice, the decision price, the interval VWAP, TWAP and median, the participation-weighted price and the
/ end-of-order mid. Level `parent`: a row of t is a child fill carrying a parent_id (a symbol, or a string, which is never interned), and m.parents holds the parent
/ (parent_id, side, decision_time, start_time, end_time, total_qty, limit_price). Kind `price`, so a cost against any of
/ them is .qf.exec.bench_cost_vs; the parent's costs (the shortfall and its parts, the impact, the trajectory gap, the
/ missed fill) are benchmarks_shortfall.q's. The contract is benchmarks.q's.
/ .
/ THE PARENT RULE (benchmarks.q): each of these is a quantity of the parent, the same number on every child row of it.
/ None of them reads the fills, so a child is judged exactly as it would be alone. The arrival of an order is its
/ start_time and the decision is its decision_time; the window of an order is [start_time, end_time], both ends included.
/ The book and the tape are read for the instrument of the child row (a parent trades one instrument).
/ .
/ A row with no parent_id, a parent_id that is not in m.parents, or a parent whose time or quantity is null is null; a
/ row declared at a lower level is null by the level gate. m.parents is checked when it is given: one row per
/ parent_id, a side of 1 or -1, a start_time not after its end_time, and a child's side the same as its parent's.
/ .
/ References: arrival price and the interval benchmarks (VWAP, TWAP, participation-weighted) of an order after Kissell,
/ R. (2013), The Science of Algorithmic Trading and Portfolio Management, ch. 4; the decision price as the paper
/ portfolio's price after Perold, A. (1988), The Implementation Shortfall: Paper versus Reality, J. Portfolio
/ Management 14(3).

\d .

/ Refuse a parents table that cannot be read as one row per parent: a repeated parent_id, a side that is not 1 or -1, a
/ start_time after its end_time. A null start_time or end_time is not "after" anything: that parent is null by the parent
/ rule, not refused (q orders a null below every time, so `start>end` read a null end as an inverted window, #3200).
/ @param label the benchmark's label, for the message
/ @param tbl the parents table
/ @return null
/ @throws error naming the problem
/ @private
.qf.exec.bench_check_parents:{[label;tbl]
    if[`parent_id in cols tbl;
        counts:count each group tbl`parent_id;
        repeated:(key counts) where 1<value counts;
        if[count repeated; '(label,": m.parents must have one row per parent_id, got several for ",", " sv .qf.exec.bench_id_text each repeated)]];
    if[`side in cols tbl; .qf.util.require_sides[`$label,": m.parents";tbl`side]];
    if[all `start_time`end_time in cols tbl;
        late:((not null tbl`start_time) and not null tbl`end_time) and (tbl`start_time)>tbl`end_time;
        if[any late; '(label,": m.parents has ",string[sum late]," parent(s) whose start_time is after its end_time")]];
    };

/ The parent each row of t belongs to: the columns of m.parents carried to the rows of t by their parent_id. A row
/ with no parent_id, or whose parent is not there, has `has` false and nothing else. The one place a child is joined to
/ its parent, and where a child whose side differs from its parent's is refused.
/ @param name the benchmark, for the message
/ @param t the trades
/ @param m the market, (::) or a dictionary that may hold parents
/ @return a table aligned to t: has, side, decision_time, start_time, end_time, total_qty, limit_price
/ @throws error when a child's side is not its parent's
/ @private
.qf.exec.bench_parent_of:{[name;t;m]
    n:count t;
    parents:.qf.exec.bench_input[m;`parents];
    pid:$[`parent_id in cols t; t`parent_id; n#`];
    ids:$[0=count parents; `symbol$(); parents`parent_id];
    has:$[0=count ids; n#0b; (.qf.exec.bench_has_id pid) and pid in ids];
    nulls:`side`decision_time`start_time`end_time`total_qty`limit_price!(n#0N;n#0Np;n#0Np;n#0Np;n#0n;n#0n);
    pick:{[parents;ids;pid;has;nulls;col]
        found:$[0=count parents; nulls col; not col in cols parents; nulls col; .qf.exec.bench_lookup[ids;parents col;pid]];
        typed:$[col=`side; `long$found; col in `decision_time`start_time`end_time; `timestamp$found; `float$found];
        ?[has;typed;nulls col]}[parents;ids;pid;has;nulls] each key nulls;
    out:(enlist[`has]!enlist has),key[nulls]!pick;
    clash:has and (not null out`side) and (out`side)<>t`side;
    if[any clash; '("bench_",string[name],": ",string[sum clash]," child row(s) trade the other side from their parent (the side of a child is its parent's)")];
    flip out};

/ One value per parent, spread to every row of it: f is evaluated once for each distinct parent_id, on the first row of
/ each, and every row of the parent reads that value. A row with no parent_id gets the value f gives its (null) key.
/ @param pid the parent_id of each row
/ @param f a function of the row numbers of the first row of each distinct parent, giving one float per row number
/ @return a float vector aligned to pid
/ @private
.qf.exec.bench_per_parent:{[pid;f]
    if[0=count pid; :`float$()];
    parents:distinct pid;
    firsts:pid?parents;
    values:`float$f firsts;
    values parents?pid};

/ Private: which ids are given - a parent_id is a symbol (null for none) or a string (empty for none): a string is
/ never interned, so a process judging millions of parents does not grow its symbol pool by one for each (#3430).
/ @param ids a symbol vector or a list of strings
/ @return a boolean per id
/ @private
.qf.exec.bench_has_id:{[ids] $[0h=type ids; 0<count each ids; not null ids]};

/ Private: an id as text, for a message: a symbol's name or the string itself.
/ @private
.qf.exec.bench_id_text:{[id] $[10h=abs type id; (),id; string id]};

/ The parent_id of each row of t, null where t has none.
/ @param t the trades
/ @return a symbol vector aligned to t
/ @private
.qf.exec.bench_parent_ids:{[t] $[`parent_id in cols t; t`parent_id; (count t)#`]};

/ The book at an instant of the parent (a time column of m.parents) for each row: the latest row at or before the
/ instant (less lag), no older than max_age, and null where the row has no parent.
/ @param t the trades
/ @param m the market: needs book
/ @param pr the parents of the rows (bench_parent_of)
/ @param q the merged params: lag, max_age
/ @param time_col which instant of the parent: decision_time, start_time or end_time
/ @param offset a timespan added to the instant (0D for the instant itself)
/ @param attach the book columns to read
/ @return a table of the attached columns (floats) aligned to t
/ @private
.qf.exec.bench_parent_book:{[t;m;pr;q;time_col;offset;attach]
    when:((pr time_col)+offset)-q`lag;
    found:.qf.exec.bench_asof[t;.qf.exec.bench_input[m;`book];enlist `sym;when;attach;q`max_age];
    / a zero or negative mid is no mid: null, as mid_at_trade (#3538)
    flip attach!{[has;found;a] v:found a; ?[has and $[a=`mid; v>0f; 1b];v;0n]}[pr`has;found] each attach};

/ The sorted, usable rows of the public tape of each instrument, for the interval benchmarks: times, prices and sizes of
/ the trades with a time, a price and a positive size.
/ @param tape the public trades: time, sym, price and size
/ @return a dictionary from instrument to (times; prices; sizes), in time order
/ @private
.qf.exec.bench_tape_by_sym:{[tape]
    usable:(not null tape`time) and ((`float$tape`price)>0f) and (not null tape`size) and (`float$tape`size)>0f;
    rows:(iasc tape`time) where usable iasc tape`time;
    syms:distinct (tape`sym) rows;
    pack:{[tape;rows;s] r:rows where ((tape`sym) rows)=s; ((tape`time) r;`float$(tape`price) r;`float$(tape`size) r)}[tape;rows] each syms;
    syms!pack};

/ The trades of one instrument's tape inside [lo, hi], both ends included: the first position and how many. A window
/ with a null end holds nothing: a null start is the smallest time, and read as one it opened the window at the
/ first trade of the tape (#3200).
/ @param times the instrument's trade times, ascending
/ @param lo the window's start
/ @param hi the window's end
/ @return a pair: the position of the first trade in the window and the number of trades in it
/ @private
.qf.exec.bench_window_span:{[times;lo;hi]
    if[(null lo) or null hi; :(0;0)];
    first_in:1+times bin lo-1;
    last_in:times bin hi;
    (first_in;0|1+last_in-first_in)};

/ A statistic of the public tape inside the window of each row's parent.
/ @param t the trades
/ @param m the market: needs trades
/ @param pr the parents of the rows
/ @param stat vwap or median
/ @return a float vector aligned to t, null where the window holds no trade
/ @private
.qf.exec.bench_tape_window:{[t;m;pr;stat]
    tape:.qf.exec.bench_input[m;`trades];
    if[0=count tape; :.qf.exec.bench_null t];
    by_sym:.qf.exec.bench_tape_by_sym tape;
    syms:t`sym;
    .qf.exec.bench_per_parent[.qf.exec.bench_parent_ids t;{[by_sym;stat;pr;syms;rows]
        {[by_sym;stat;ok;s;lo;hi]
            if[not ok and s in key by_sym; :0n];
            tape:by_sym s;
            span:.qf.exec.bench_window_span[tape 0;lo;hi];
            if[0=span 1; :0n];
            picked:span[0]+til span 1;
            prices:(tape 1) picked;
            $[stat=`median; med prices; (sum prices*(tape 2) picked)%sum (tape 2) picked]
            }[by_sym;stat]'[(pr`has) rows;syms rows;(pr`start_time) rows;(pr`end_time) rows]}[by_sym;stat;pr;syms]]};

/ The mid at the parent's arrival: the mid of the latest book of the instrument at or before the parent's start_time
/ (less lag), no older than max_age. The price the order was released into; a cost against it is the arrival cost.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id start_time)
/ @param p lag (read the book this long before the instant, default 0D); max_age (default 5 seconds)
/ @return the arrival mid per row, null for a row with no parent or no fresh book
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_arrival_mid[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; mid:enlist 1.1);([] parent_id:enlist `p1; start_time:enlist 2026.09.17D10:00:03.000000000));::]  -> ,1.1
.qf.exec.bench_arrival_mid:{[t;m;p]
    q:.qf.exec.bench_params[`arrival_mid;t;m;p];
    .qf.exec.bench_book_params[`arrival_mid;q];
    pr:.qf.exec.bench_parent_of[`arrival_mid;t;m];
    found:.qf.exec.bench_parent_book[t;m;pr;q;`start_time;0D;enlist `mid];
    .qf.exec.bench_finish[`arrival_mid;t;found`mid]};

/ The decision price: the mid of the latest book at or before the parent's decision_time (less lag), no older than
/ max_age - the price of the paper portfolio the order's shortfall is measured from.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id decision_time)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the decision price per row, null for a row with no parent or no fresh book
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_decision_price[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; mid:enlist 1.1);([] parent_id:enlist `p1; decision_time:enlist 2026.09.17D10:00:02.000000000));::]  -> ,1.1
.qf.exec.bench_decision_price:{[t;m;p]
    q:.qf.exec.bench_params[`decision_price;t;m;p];
    .qf.exec.bench_book_params[`decision_price;q];
    pr:.qf.exec.bench_parent_of[`decision_price;t;m];
    found:.qf.exec.bench_parent_book[t;m;pr;q;`decision_time;0D;enlist `mid];
    .qf.exec.bench_finish[`decision_price;t;found`mid]};

/ The far touch at the parent's arrival: the price the order's side had to cross to - the best ask for a buy, the best
/ bid for a sell - of the latest book at or before the start_time (less lag), no older than max_age. The parent's side
/ is the side of the order.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym bid ask), parents (parent_id side start_time)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the far touch per row, null for a row with no parent or no fresh book
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_arrival_far[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; bid:enlist 1.0999; ask:enlist 1.1001);([] parent_id:enlist `p1; side:enlist 1; start_time:enlist 2026.09.17D10:00:03.000000000));::]  -> ,1.1001
.qf.exec.bench_arrival_far:{[t;m;p]
    q:.qf.exec.bench_params[`arrival_far;t;m;p];
    .qf.exec.bench_book_params[`arrival_far;q];
    pr:.qf.exec.bench_parent_of[`arrival_far;t;m];
    found:.qf.exec.bench_parent_book[t;m;pr;q;`start_time;0D;`bid`ask];
    .qf.exec.bench_finish[`arrival_far;t;?[(pr`side)>0;found`ask;found`bid]]};

/ The near touch at the parent's arrival: the price the order's side would rest at - the best bid for a buy, the best
/ ask for a sell - of the latest book at or before the start_time (less lag), no older than max_age.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym bid ask), parents (parent_id side start_time)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the near touch per row, null for a row with no parent or no fresh book
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_arrival_near[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; bid:enlist 1.0999; ask:enlist 1.1001);([] parent_id:enlist `p1; side:enlist 1; start_time:enlist 2026.09.17D10:00:03.000000000));::]  -> ,1.0999
.qf.exec.bench_arrival_near:{[t;m;p]
    q:.qf.exec.bench_params[`arrival_near;t;m;p];
    .qf.exec.bench_book_params[`arrival_near;q];
    pr:.qf.exec.bench_parent_of[`arrival_near;t;m];
    found:.qf.exec.bench_parent_book[t;m;pr;q;`start_time;0D;`bid`ask];
    .qf.exec.bench_finish[`arrival_near;t;?[(pr`side)>0;found`bid;found`ask]]};

/ The microprice at the parent's arrival: the top of the book weighted by the opposite size, (bid * ask_size + ask *
/ bid_size) / (bid_size + ask_size) (.qf.mkt.microprice), of the latest book at or before the start_time (less lag), no
/ older than max_age. It leans toward the side with less size behind it - where the mid is about to move.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym bid ask bid_size ask_size), parents (parent_id start_time)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the microprice per row, null for a row with no parent or no fresh book
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_arrival_micro[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; bid:enlist 1.1000; ask:enlist 1.1002; bid_size:enlist 100f; ask_size:enlist 300f);([] parent_id:enlist `p1; start_time:enlist 2026.09.17D10:00:03.000000000));::]  -> ,1.10005
.qf.exec.bench_arrival_micro:{[t;m;p]
    q:.qf.exec.bench_params[`arrival_micro;t;m;p];
    .qf.exec.bench_book_params[`arrival_micro;q];
    pr:.qf.exec.bench_parent_of[`arrival_micro;t;m];
    found:.qf.exec.bench_parent_book[t;m;pr;q;`start_time;0D;`bid`ask`bid_size`ask_size];
    micro:.qf.mkt.microprice[enlist each found`bid;enlist each found`bid_size;enlist each found`ask;enlist each found`ask_size];
    .qf.exec.bench_finish[`arrival_micro;t;micro]};

/ The mid at the end of the order: the mid of the latest book at or before the parent's end_time (less lag), no older
/ than max_age - where the market stood when the order stopped.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id end_time)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the end-of-order mid per row, null for a row with no parent or no fresh book
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_end_mid[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:enlist 2026.09.17D10:01:00.000000000; sym:enlist `EURUSD; mid:enlist 1.1005);([] parent_id:enlist `p1; end_time:enlist 2026.09.17D10:01:02.000000000));::]  -> ,1.1005
.qf.exec.bench_end_mid:{[t;m;p]
    q:.qf.exec.bench_params[`end_mid;t;m;p];
    .qf.exec.bench_book_params[`end_mid;q];
    pr:.qf.exec.bench_parent_of[`end_mid;t;m];
    found:.qf.exec.bench_parent_book[t;m;pr;q;`end_time;0D;enlist `mid];
    .qf.exec.bench_finish[`end_mid;t;found`mid]};

/ The interval market VWAP: the size-weighted average price of the public trades of the instrument inside the parent's
/ window [start_time, end_time], both ends included - what the market as a whole paid while the order was working.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs trades (time sym price size), parents (parent_id start_time end_time)
/ @param p none
/ @return the interval VWAP per row, null where the window holds no trade
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_interval_vwap[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`trades`parents!(([] time:2026.09.17D10:00:10.000000000 2026.09.17D10:00:20.000000000 2026.09.17D10:05:00.000000000; sym:3#`EURUSD; price:1.1 1.2 9f; size:1e6 3e6 1e6);([] parent_id:enlist `p1; start_time:enlist 2026.09.17D10:00:00.000000000; end_time:enlist 2026.09.17D10:01:00.000000000));::]  -> ,1.175
.qf.exec.bench_interval_vwap:{[t;m;p]
    .qf.exec.bench_params[`interval_vwap;t;m;p];
    pr:.qf.exec.bench_parent_of[`interval_vwap;t;m];
    .qf.exec.bench_finish[`interval_vwap;t;.qf.exec.bench_tape_window[t;m;pr;`vwap]]};

/ The interval median trade price: the median of the prices of the public trades of the instrument inside the parent's
/ window [start_time, end_time], both ends included, each trade counting once whatever its size (the median of an even
/ number is the mean of the two in the middle). Robust to the one print far from the rest that the VWAP is not. The
/ prints are the VWAP's - a positive size, so a correction or a print with no size is not a trade - and size is a need
/ (#3266: it was read but not declared, so a tape without it threw 'length).
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs trades (time sym price size), parents (parent_id start_time end_time)
/ @param p none
/ @return the interval median per row, null where the window holds no trade
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_interval_median[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`trades`parents!(([] time:2026.09.17D10:00:10.000000000 2026.09.17D10:00:20.000000000 2026.09.17D10:00:40.000000000; sym:3#`EURUSD; price:1.1 1.2 9f; size:1e6 3e6 1e6);([] parent_id:enlist `p1; start_time:enlist 2026.09.17D10:00:00.000000000; end_time:enlist 2026.09.17D10:01:00.000000000));::]  -> ,1.2
.qf.exec.bench_interval_median:{[t;m;p]
    .qf.exec.bench_params[`interval_median;t;m;p];
    pr:.qf.exec.bench_parent_of[`interval_median;t;m];
    .qf.exec.bench_finish[`interval_median;t;.qf.exec.bench_tape_window[t;m;pr;`median]]};

/ The one series of an instrument's books, for the TWAP: the times, the mids and the running integral of the mid, in
/ time order, of the rows with a time and a mid.
/ @param book the books: time, sym and mid
/ @return a dictionary from instrument to (times; mids; integral), the integral in mid-nanoseconds at each time
/ @private
.qf.exec.bench_mid_series:{[book]
    / a zero or negative mid is no mid (mid_at_trade nulls it, #3538)
    usable:(not null book`time) and 0f<`float$book`mid;
    order:(iasc book`time) where usable iasc book`time;
    syms:distinct (book`sym) order;
    pack:{[book;order;s]
        r:order where ((book`sym) order)=s;
        tt:(book`time) r;
        mm:`float$(book`mid) r;
        gaps:`float$(1_tt)-(-1_tt);
        (tt;mm;0f,sums (-1_mm)*gaps)}[book;order] each syms;
    syms!pack};

/ The integral of a step-function mid from an instrument's first book to an instant: the running integral at the latest
/ book at or before the instant, plus that book's mid held to the instant. Null before the first book.
/ @param series one instrument's (times; mids; integral)
/ @param at the instant
/ @return a float, null before the first book
/ @private
.qf.exec.bench_mid_integral:{[series;at]
    j:(series 0) bin at;
    held:`float$at-(series 0) j;
    $[j<0; 0n; ((series 2) j)+(((series 1) j)*held)]};

/ The interval TWAP of the mid: the time-weighted average of the mid over the parent's window [start_time, end_time],
/ the mid being the step function of the instrument's books (each book's mid holds until the next book of any venue).
/ The book in force at the start must be no older than max_age (a window opening on a stale book is not read); inside
/ the window the last book simply holds until the next. A window of no length is the mid at the start.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id start_time end_time)
/ @param p max_age (the oldest the book at the start may be, default 5 seconds)
/ @return the interval TWAP of the mid per row, null where there is no fresh book at the start
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_interval_twap[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:40.000000000; sym:2#`EURUSD; mid:1.1 1.2);([] parent_id:enlist `p1; start_time:enlist 2026.09.17D10:00:00.000000000; end_time:enlist 2026.09.17D10:01:00.000000000));::]  -> ,1.133333
.qf.exec.bench_interval_twap:{[t;m;p]
    q:.qf.exec.bench_params[`interval_twap;t;m;p];
    max_age:.qf.util.param_span[`bench;`interval_twap;q;`max_age];
    pr:.qf.exec.bench_parent_of[`interval_twap;t;m];
    book:.qf.exec.bench_input[m;`book];
    if[0=count book; :.qf.exec.bench_finish[`interval_twap;t;.qf.exec.bench_null t]];
    by_sym:.qf.exec.bench_mid_series book;
    syms:t`sym;
    v:.qf.exec.bench_per_parent[.qf.exec.bench_parent_ids t;{[by_sym;max_age;pr;syms;rows]
        {[by_sym;max_age;ok;s;lo;hi]
            if[not ok and s in key by_sym; :0n];
            / a window with a null end is no window: the end-before-start test below would read the mid at the start (#3200)
            if[(null lo) or null hi; :0n];
            series:by_sym s;
            j:(series 0) bin lo;
            if[(j<0) or (lo-(series 0) j)>max_age; :0n];
            $[hi>lo;
                ((.qf.exec.bench_mid_integral[series;hi])-.qf.exec.bench_mid_integral[series;lo])%(`float$hi-lo);
                (series 1) j]
            }[by_sym;max_age]'[(pr`has) rows;syms rows;(pr`start_time) rows;(pr`end_time) rows]}[by_sym;max_age;pr;syms]];
    .qf.exec.bench_finish[`interval_twap;t;v]};

/ The VWAP of the first `need` of volume of a run of trades, the last trade counted only for the part needed. Null when
/ the run does not hold that much.
/ @param prices the trades' prices, in time order
/ @param sizes their sizes
/ @param need the volume to trade, positive
/ @return the VWAP of that volume, a float, null when the run is short of it
/ @private
.qf.exec.bench_pov_vwap:{[prices;sizes;need]
    reached:sums sizes;
    if[need>(last reached)*(1f+1e-9); :0n];
    k:((count reached)-1)&reached binr need;
    before:$[k=0; 0f; reached k-1];
    filled_cost:sum (prices til k)*sizes til k;
    last_part:(prices k)*(need-before);
    (filled_cost+last_part)%need};

/ The participation-weighted price: the average price a participation order would have got. An order of total_qty
/ taking `rate` of the market's volume needs total_qty / rate of market volume to complete; the benchmark is the VWAP of
/ the public trades from the parent's start_time until that volume has traded (the last trade counted only for the part
/ needed), and it must complete by the parent's end_time. Null when the market did not trade that much in the window -
/ the participation order would not have finished.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs trades (time sym price size), parents (parent_id start_time end_time total_qty)
/ @param p rate (the participation rate, a share of the market's volume in (0, 1]; required)
/ @return the participation-weighted price per row
/ @throws error when rate is null or not in (0, 1], or for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_pov_price[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`trades`parents!(([] time:2026.09.17D10:00:10.000000000 2026.09.17D10:00:20.000000000 2026.09.17D10:00:40.000000000; sym:3#`EURUSD; price:1.1 1.2 9f; size:1e6 3e6 1e6);([] parent_id:enlist `p1; start_time:enlist 2026.09.17D10:00:00.000000000; end_time:enlist 2026.09.17D10:01:00.000000000; total_qty:enlist 1e6));enlist[`rate]!enlist 0.25]  -> ,1.175
.qf.exec.bench_pov_price:{[t;m;p]
    q:.qf.exec.bench_params[`pov_price;t;m;p];
    rate:q`rate;
    if[not ((type rate) in -5 -6 -7 -8 -9h) and (rate>0f) and rate<=1f; '"bench_pov_price: param rate must be a share of the market's volume in (0, 1] (a null is refused)"];
    pr:.qf.exec.bench_parent_of[`pov_price;t;m];
    tape:.qf.exec.bench_input[m;`trades];
    if[0=count tape; :.qf.exec.bench_finish[`pov_price;t;.qf.exec.bench_null t]];
    by_sym:.qf.exec.bench_tape_by_sym tape;
    syms:t`sym;
    v:.qf.exec.bench_per_parent[.qf.exec.bench_parent_ids t;{[by_sym;rate;pr;syms;rows]
        {[by_sym;rate;ok;s;lo;hi;qty]
            if[not ok and (s in key by_sym) and qty>0f; :0n];
            tape:by_sym s;
            span:.qf.exec.bench_window_span[tape 0;lo;hi];
            if[0=span 1; :0n];
            picked:span[0]+til span 1;
            .qf.exec.bench_pov_vwap[(tape 1) picked;(tape 2) picked;qty%rate]
            }[by_sym;rate]'[(pr`has) rows;syms rows;(pr`start_time) rows;(pr`end_time) rows;(pr`total_qty) rows]}[by_sym;rate;pr;syms]];
    .qf.exec.bench_finish[`pov_price;t;v]};

\d .

/ The registry rows of the parent-level reference prices.
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`arrival_mid;`parent;`t.parent_id`parents.parent_id`parents.start_time`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`decision_price;`parent;`t.parent_id`parents.parent_id`parents.decision_time`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`arrival_far;`parent;`t.parent_id`parents.parent_id`parents.side`parents.start_time`book.time`book.sym`book.bid`book.ask;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`arrival_near;`parent;`t.parent_id`parents.parent_id`parents.side`parents.start_time`book.time`book.sym`book.bid`book.ask;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`arrival_micro;`parent;`t.parent_id`parents.parent_id`parents.start_time`book.time`book.sym`book.bid`book.ask`book.bid_size`book.ask_size;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`end_mid;`parent;`t.parent_id`parents.parent_id`parents.end_time`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`interval_vwap;`parent;`t.parent_id`parents.parent_id`parents.start_time`parents.end_time`trades.time`trades.sym`trades.price`trades.size;()!();`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`interval_median;`parent;`t.parent_id`parents.parent_id`parents.start_time`parents.end_time`trades.time`trades.sym`trades.price`trades.size;()!();`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`interval_twap;`parent;`t.parent_id`parents.parent_id`parents.start_time`parents.end_time`book.time`book.sym`book.mid;enlist[`max_age]!enlist .qf.mkt.reference_max_age;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`pov_price;`parent;`t.parent_id`parents.parent_id`parents.start_time`parents.end_time`parents.total_qty`trades.time`trades.sym`trades.price`trades.size;enlist[`rate]!enlist 0n;`price;`price);
