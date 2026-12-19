/ benchmarks_shortfall.q - the costs of a PARENT order (.qf.exec, #3067): the delay cost, the implementation shortfall
/ and each of its four parts, the permanent and the temporary impact, the missed-fill cost and the Almgren-Chriss
/ trajectory gap. Level `parent`, kind `cost`, so each is positive when it went against the trader. The contract is
/ benchmarks.q's; the reference prices these are measured from are benchmarks_parent.q's.
/ .
/ THE PARENT RULE (benchmarks.q): each is a quantity of the parent order, the same number on every child row of it. Unlike
/ the reference prices these read the parent's FILLS - the rows of t that carry its parent_id: their sizes, their
/ prices, the mid at each. t must hold all of a parent's fills for the number to be the parent's. A fill whose size or
/ price is null or not positive, or without a mid, leaves its parent null: a quantity built from some of the fills is not
/ the parent's. A parent that was filled for more than its total_qty is inconsistent and null. The fills are never
/ allocated across the children: every child of a parent reads the parent's.
/ .
/ IMPLEMENTATION SHORTFALL (Perold 1988), the whole order against the paper portfolio. With side s, decision price D (the
/ mid at decision_time), arrival mid A (at start_time), the fills' average price P and their size-weighted average mid X
/ (the mid at each fill's time), the end mid E (at end_time), Q_f the filled and Q_u the unfilled share of total_qty:
/ .
/   delay        Q_f * s * (A - D)            the market moved between the decision and the arrival
/   timing       Q_f * s * (X - A)            the market moved while the fills were working
/   impact       Q_f * s * (P - X)            what the fills paid beyond the mid of their own moment (spread and impact)
/   opportunity  Q_u * s * (E - D)            the part not filled, priced at the end of the order against the decision
/   total        the sum of the four = Q_f * s * (P - D) + Q_u * s * (E - D)
/ .
/ each over the decision-price value of the whole order (total_qty * D), in bps, so the four parts ADD to the total
/ (exactly: they are differences of the one cost function, .qf.exec.bench_cost). A filled order has no opportunity cost.
/ .
/ References: Perold, A. (1988), The Implementation Shortfall: Paper versus Reality, J. Portfolio Management 14(3);
/ Almgren, R. and Chriss, N. (2000), Optimal Execution of Portfolio Transactions, J. Risk 3(2); the permanent and the
/ temporary impact after Almgren, Thum, Hauptmann and Li (2005), Direct Estimation of Equity Market Impact, Risk 18(7).

\d .

/ The sum of a quantity over the rows of each parent, spread back to every row of it. A parent with a row that is not ok
/ (or no parent_id) is null: the sum of some of its rows is not its sum.
/ @param pid the parent_id of each row
/ @param values the quantity of each row
/ @param ok whether each row's value is usable
/ @return a float vector aligned to pid, the parent's sum on each of its rows, null where a row of it is not ok
/ @private
.qf.exec.bench_by_parent:{[pid;values;ok]
    if[0=count pid; :`float$()];
    has:.qf.exec.bench_has_id pid;
    parents:distinct pid where has;
    slot:parents?pid;
    summed:0!select total:sum v, unusable:sum bad by slot from ([] slot:slot; v:?[ok;`float$values;0f]; bad:`long$not ok) where has;
    totals:.qf.exec.bench_lookup[summed`slot;summed`total;slot];
    unusable:.qf.exec.bench_lookup[summed`slot;summed`unusable;slot];
    ?[unusable=0;totals;0n]};

/ What the fills of each row's parent amount to: the filled quantity, their average price and their size-weighted average
/ mid (the mid at each fill's own time, lag and max_age as the book params say).
/ @param t the child fills
/ @param m the market: needs book (time sym mid)
/ @param q the merged params: lag, max_age
/ @return a table filled, avg_price, avg_mid aligned to t; null where a fill of the parent is unusable
/ @private
.qf.exec.bench_parent_fills:{[t;m;q]
    pid:.qf.exec.bench_parent_ids t;
    size:`float$t`size;
    price:`float$t`price;
    mid:(.qf.exec.bench_asof[t;.qf.exec.bench_input[m;`book];enlist `sym;(t`time)-q`lag;enlist `mid;q`max_age])`mid;
    mid:?[mid>0f;mid;0n]; / a zero or negative mid is no mid, as mid_at_trade has it (#3538)
    ok:((not null size) and not null price) and (size>0f) and price>0f;
    filled:.qf.exec.bench_by_parent[pid;size;ok];
    notional:.qf.exec.bench_by_parent[pid;size*price;ok];
    mid_notional:.qf.exec.bench_by_parent[pid;size*mid;ok and not null mid];
    ([] filled:filled; avg_price:notional%filled; avg_mid:mid_notional%filled)};

/ The filled and the unfilled share of the parent's total_qty, null where either is unknown or the parent was
/ over-filled (by more than a part in a million: the fills do not belong to this order). A parent filled to within a part
/ in a million of its total_qty is filled in full: its unfilled share is 0f, whatever the float sum of its fills.
/ @param filled the filled quantity per row
/ @param total_qty the parent's quantity per row
/ @return a table filled_share, unfilled_share aligned to the rows
/ @private
.qf.exec.bench_shares:{[filled;total_qty]
    share:filled%total_qty;
    consistent:(total_qty>0f) and (not null share) and share<=1f+1e-6;
    filled_share:?[consistent;share;0n];
    / a share within the over-fill tolerance of 1 is the whole order: 10 fills of 0.1 sum to 0.9999999999999999
    unfilled:1f-share;
    unfilled_share:?[consistent;?[unfilled<=1e-6;0f;unfilled];0n];
    ([] filled_share:filled_share; unfilled_share:unfilled_share)};

/ The four parts of the implementation shortfall and their sum for every row, each in bps of the decision-price value of
/ the whole order. See the header for the definitions.
/ @param name the benchmark, for the message
/ @param t the child fills
/ @param m the market: needs book (time sym mid), parents
/ @param q the merged params: lag, max_age
/ @return a table delay, timing, impact, opportunity, total aligned to t
/ @throws error for a child whose side is not its parent's
/ @private
.qf.exec.bench_is_parts:{[name;t;m;q]
    pr:.qf.exec.bench_parent_of[name;t;m];
    mid_at:{[t;m;pr;q;c] (.qf.exec.bench_parent_book[t;m;pr;q;c;0D;enlist `mid])`mid}[t;m;pr;q];
    decision:mid_at `decision_time;
    arrival:mid_at `start_time;
    ending:mid_at `end_time;
    child_fills:.qf.exec.bench_parent_fills[t;m;q];
    shares:.qf.exec.bench_shares[child_fills`filled;pr`total_qty];
    cost:{[side;decision;x] .qf.exec.bench_cost[side;x;decision]}[pr`side;decision];
    at_arrival:cost arrival;
    at_mid:cost child_fills`avg_mid;
    at_price:cost child_fills`avg_price;
    filled_share:shares`filled_share;
    unfilled_share:shares`unfilled_share;
    delay:filled_share*at_arrival;
    timing:filled_share*(at_mid-at_arrival);
    impact:filled_share*(at_price-at_mid);
    unfilled_cost:unfilled_share*cost ending;
    opportunity:?[(unfilled_share=0f) and not null decision;0f;unfilled_cost];
    ([] delay:delay; timing:timing; impact:impact; opportunity:opportunity; total:((delay+timing)+impact)+opportunity)};

/ The delay cost of the order: how far the market moved against it between the decision and the arrival - the mid at the
/ parent's start_time against the mid at its decision_time, in bps of the decision price (.qf.exec.bench_cost). The cost of
/ the whole order, unscaled: the shortfall's delay part is this times the filled share.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side decision_time start_time)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the delay cost in bps per row, null for a row with no parent or no fresh book at either instant
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_delay_cost[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:10.000000000; sym:2#`EURUSD; mid:1.1000 1.1011);([] parent_id:enlist `p1; side:enlist 1; decision_time:enlist 2026.09.17D10:00:01.000000000; start_time:enlist 2026.09.17D10:00:11.000000000));::]  -> ,10f
.qf.exec.bench_delay_cost:{[t;m;p]
    q:.qf.exec.bench_params[`delay_cost;t;m;p];
    .qf.exec.bench_book_params[`delay_cost;q];
    pr:.qf.exec.bench_parent_of[`delay_cost;t;m];
    decision:(.qf.exec.bench_parent_book[t;m;pr;q;`decision_time;0D;enlist `mid])`mid;
    arrival:(.qf.exec.bench_parent_book[t;m;pr;q;`start_time;0D;enlist `mid])`mid;
    .qf.exec.bench_finish[`delay_cost;t;.qf.exec.bench_cost[pr`side;arrival;decision]]};

/ The delay part of the implementation shortfall: the delay cost over the filled share of the order, in bps of the
/ decision-price value of the whole order.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side decision_time start_time end_time total_qty)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the delay part in bps per row, null where its inputs are absent
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_is_delay[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1011; size:enlist 5e5; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:10.000000000; sym:2#`EURUSD; mid:1.1000 1.1011);([] parent_id:enlist `p1; side:enlist 1; decision_time:enlist 2026.09.17D10:00:01.000000000; start_time:enlist 2026.09.17D10:00:11.000000000; end_time:enlist 2026.09.17D10:01:00.000000000; total_qty:enlist 1e6));::]  -> ,5f
.qf.exec.bench_is_delay:{[t;m;p]
    q:.qf.exec.bench_params[`is_delay;t;m;p];
    .qf.exec.bench_book_params[`is_delay;q];
    .qf.exec.bench_finish[`is_delay;t;(.qf.exec.bench_is_parts[`is_delay;t;m;q])`delay]};

/ The timing part of the implementation shortfall: the move of the market while the fills were working - the
/ size-weighted mid at the fills' own times against the arrival mid - over the whole order's decision-price value, in bps.
/ Null if any fill of the parent has no fresh mid.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side decision_time start_time end_time total_qty)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the timing part in bps per row, null where its inputs are absent
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_is_timing[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1022; size:enlist 5e5; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:10.000000000 2026.09.17D10:00:30.000000000; sym:3#`EURUSD; mid:1.1000 1.1011 1.1022);([] parent_id:enlist `p1; side:enlist 1; decision_time:enlist 2026.09.17D10:00:01.000000000; start_time:enlist 2026.09.17D10:00:11.000000000; end_time:enlist 2026.09.17D10:01:00.000000000; total_qty:enlist 1e6));::]  -> ,5f
.qf.exec.bench_is_timing:{[t;m;p]
    q:.qf.exec.bench_params[`is_timing;t;m;p];
    .qf.exec.bench_book_params[`is_timing;q];
    .qf.exec.bench_finish[`is_timing;t;(.qf.exec.bench_is_parts[`is_timing;t;m;q])`timing]};

/ The impact part of the implementation shortfall: what the fills paid beyond the mid of their own moment - their average
/ price against their size-weighted mid (spread and the order's own impact) - over the whole order's decision-price
/ value, in bps. Null if any fill of the parent has no fresh mid.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side decision_time start_time end_time total_qty)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the impact part in bps per row, null where its inputs are absent
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_is_impact[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1027; size:enlist 5e5; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:10.000000000 2026.09.17D10:00:30.000000000; sym:3#`EURUSD; mid:1.1000 1.1011 1.1022);([] parent_id:enlist `p1; side:enlist 1; decision_time:enlist 2026.09.17D10:00:01.000000000; start_time:enlist 2026.09.17D10:00:11.000000000; end_time:enlist 2026.09.17D10:01:00.000000000; total_qty:enlist 1e6));::]  -> ,2.272727
.qf.exec.bench_is_impact:{[t;m;p]
    q:.qf.exec.bench_params[`is_impact;t;m;p];
    .qf.exec.bench_book_params[`is_impact;q];
    .qf.exec.bench_finish[`is_impact;t;(.qf.exec.bench_is_parts[`is_impact;t;m;q])`impact]};

/ The opportunity part of the implementation shortfall: the unfilled share of the order priced at the end of the order
/ against the decision price - the mid at end_time against the mid at decision_time - in bps of the whole order's
/ decision-price value. Zero for an order filled in full.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side decision_time start_time end_time total_qty)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the opportunity part in bps per row, null where its inputs are absent
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_is_opportunity[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1022; size:enlist 5e5; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:01:00.000000000; sym:2#`EURUSD; mid:1.1000 1.1033);([] parent_id:enlist `p1; side:enlist 1; decision_time:enlist 2026.09.17D10:00:01.000000000; start_time:enlist 2026.09.17D10:00:11.000000000; end_time:enlist 2026.09.17D10:01:00.000000000; total_qty:enlist 1e6));::]  -> ,15f
.qf.exec.bench_is_opportunity:{[t;m;p]
    q:.qf.exec.bench_params[`is_opportunity;t;m;p];
    .qf.exec.bench_book_params[`is_opportunity;q];
    .qf.exec.bench_finish[`is_opportunity;t;(.qf.exec.bench_is_parts[`is_opportunity;t;m;q])`opportunity]};

/ The implementation shortfall of the order: the delay, timing, impact and opportunity parts added - the filled share
/ at its average price and the unfilled share at the end-of-order mid, each against the decision price, in bps of the
/ whole order's decision-price value. Null if any part is null.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side decision_time start_time end_time total_qty)
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the implementation shortfall in bps per row, null where any of its parts is
/ @throws error for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_is_total[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1022; size:enlist 5e5; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:10.000000000 2026.09.17D10:00:30.000000000 2026.09.17D10:01:00.000000000; sym:4#`EURUSD; mid:1.1000 1.1000 1.1022 1.1033);([] parent_id:enlist `p1; side:enlist 1; decision_time:enlist 2026.09.17D10:00:01.000000000; start_time:enlist 2026.09.17D10:00:11.000000000; end_time:enlist 2026.09.17D10:01:00.000000000; total_qty:enlist 1e6));::]  -> ,25f
.qf.exec.bench_is_total:{[t;m;p]
    q:.qf.exec.bench_params[`is_total;t;m;p];
    .qf.exec.bench_book_params[`is_total;q];
    .qf.exec.bench_finish[`is_total;t;(.qf.exec.bench_is_parts[`is_total;t;m;q])`total]};

/ The permanent impact of the order: how far the mid had moved with the order, when the order's effect has settled - the
/ mid `after` past end_time against the arrival mid, in bps of the arrival mid (.qf.exec.bench_cost: positive when the
/ market moved in the direction the order pushed it, against the trader). It is the lasting move and not the part of
/ it the order caused: the market's own drift over [arrival, end + after] is in it, and without a control nothing
/ separates the two.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side start_time end_time)
/ @param p after (how long after end_time the market is read, default 5 minutes); lag (default 0D); max_age (default 5 seconds)
/ @return the permanent impact in bps per row, null where the book is absent at either instant
/ @throws error when after is not a positive timespan, or for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_perm_impact[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1004; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:10.000000000 2026.09.17D10:03:00.000000000; sym:2#`EURUSD; mid:1.1000 1.1022);([] parent_id:enlist `p1; side:enlist 1; start_time:enlist 2026.09.17D10:00:11.000000000; end_time:enlist 2026.09.17D10:01:00.000000000));enlist[`after]!enlist 0D00:02:00]  -> ,20f
.qf.exec.bench_perm_impact:{[t;m;p]
    q:.qf.exec.bench_params[`perm_impact;t;m;p];
    .qf.exec.bench_book_params[`perm_impact;q];
    after:.qf.util.param_span[`bench;`perm_impact;q;`after];
    pr:.qf.exec.bench_parent_of[`perm_impact;t;m];
    arrival:(.qf.exec.bench_parent_book[t;m;pr;q;`start_time;0D;enlist `mid])`mid;
    settled:(.qf.exec.bench_parent_book[t;m;pr;q;`end_time;after;enlist `mid])`mid;
    .qf.exec.bench_finish[`perm_impact;t;.qf.exec.bench_cost[pr`side;settled;arrival]]};

/ The temporary impact of the order: what the fills paid beyond the settled price - the fills' average price against the mid
/ `after` past end_time - in bps of the arrival mid. It is the part of the cost that did not last: with the permanent
/ impact it adds to the whole cost of the fills against the arrival mid (.qf.exec.bench_cost of their average price
/ against it), exactly. Null if any fill of the parent is unusable.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side start_time end_time)
/ @param p after (default 5 minutes); lag (default 0D); max_age (default 5 seconds)
/ @return the temporary impact in bps per row, null where its inputs are absent
/ @throws error when after is not a positive timespan, or for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_temp_impact[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1004; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:10.000000000 2026.09.17D10:03:00.000000000; sym:2#`EURUSD; mid:1.1000 1.1022);([] parent_id:enlist `p1; side:enlist 1; start_time:enlist 2026.09.17D10:00:11.000000000; end_time:enlist 2026.09.17D10:01:00.000000000));enlist[`after]!enlist 0D00:02:00]  -> ,-16.36364
.qf.exec.bench_temp_impact:{[t;m;p]
    q:.qf.exec.bench_params[`temp_impact;t;m;p];
    .qf.exec.bench_book_params[`temp_impact;q];
    after:.qf.util.param_span[`bench;`temp_impact;q;`after];
    pr:.qf.exec.bench_parent_of[`temp_impact;t;m];
    arrival:(.qf.exec.bench_parent_book[t;m;pr;q;`start_time;0D;enlist `mid])`mid;
    settled:(.qf.exec.bench_parent_book[t;m;pr;q;`end_time;after;enlist `mid])`mid;
    child_fills:.qf.exec.bench_parent_fills[t;m;q];
    whole:.qf.exec.bench_cost[pr`side;child_fills`avg_price;arrival];
    lasting:.qf.exec.bench_cost[pr`side;settled;arrival];
    .qf.exec.bench_finish[`temp_impact;t;whole-lasting]};

/ The cost of the part of the order that was not filled: the unfilled share of total_qty times how far the market moved
/ against the order after it ended - the mid `after` past end_time against the mid at end_time, in bps of the
/ end mid (.qf.exec.bench_cost), signed against the trader (positive when the price ran away, negative when missing
/ the fill turned out well). Zero for an order filled in full. The part of the shortfall's opportunity that comes after
/ the order, where the shortfall's own opportunity part is the move from the decision to the end.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs book (time sym mid), parents (parent_id side end_time total_qty)
/ @param p after (default 5 minutes); lag (default 0D); max_age (default 5 seconds)
/ @return the missed-fill cost in bps per row, null where its inputs are absent
/ @throws error when after is not a positive timespan, or for a bad t, m or param, or a child whose side is not its parent's
/ @eg .qf.exec.bench_missed_fill[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1004; size:enlist 5e5; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);`book`parents!(([] time:2026.09.17D10:00:58.000000000 2026.09.17D10:03:00.000000000; sym:2#`EURUSD; mid:1.1000 1.1022);([] parent_id:enlist `p1; side:enlist 1; end_time:enlist 2026.09.17D10:01:00.000000000; total_qty:enlist 1e6));enlist[`after]!enlist 0D00:02:00]  -> ,10f
.qf.exec.bench_missed_fill:{[t;m;p]
    q:.qf.exec.bench_params[`missed_fill;t;m;p];
    .qf.exec.bench_book_params[`missed_fill;q];
    after:.qf.util.param_span[`bench;`missed_fill;q;`after];
    pr:.qf.exec.bench_parent_of[`missed_fill;t;m];
    ending:(.qf.exec.bench_parent_book[t;m;pr;q;`end_time;0D;enlist `mid])`mid;
    settled:(.qf.exec.bench_parent_book[t;m;pr;q;`end_time;after;enlist `mid])`mid;
    shares:.qf.exec.bench_shares[(.qf.exec.bench_parent_fills[t;m;q])`filled;pr`total_qty];
    moved:.qf.exec.bench_cost[pr`side;settled;ending];
    unfilled_share:shares`unfilled_share;
    .qf.exec.bench_finish[`missed_fill;t;?[unfilled_share=0f;0f;unfilled_share*moved]]};

/ The Almgren-Chriss optimal trajectory in normalised units (the order is 1, its interval is 1, the price is 1): the share
/ still to trade after each of the `slices` equal slices, from 1 down to 0. x_j = sinh(kappa (1 - t_j)) / sinh(kappa)
/ with t_j = j / slices and kappa from cosh(kappa tau) = 1 + (kappa_tilde tau)^2 / 2, kappa_tilde^2 = risk * sigma^2 /
/ eta_net, tau = 1 / slices (the discrete solution of Almgren and Chriss 2000); a risk-neutral trader (kappa 0) trades
/ evenly. Written as exp(-kappa t_j) terms so a large kappa does not overflow.
/ @param risk the risk aversion, zero or more
/ @param sigma the volatility over the interval, a fraction
/ @param eta_net the temporary impact net of half the permanent impact over a slice, positive
/ @param slices the number of slices
/ @return slices + 1 holdings, 1 first and 0 last
/ @private
.qf.exec.bench_ac_holdings:{[risk;sigma;eta_net;slices]
    tau:1f%slices;
    scaled:(risk*sigma*sigma)%eta_net;
    c:1f+((0.5*scaled)*(tau*tau));
    root:sqrt (c*c)-1f;
    kappa:(log c+root)%tau;
    t_j:tau*til (1+slices);
    $[(kappa*tau)<1e-9;
        1f-t_j;
        ((exp neg kappa*t_j)-(exp neg kappa*(2f-t_j)))%(1f-(exp neg (2f*kappa)))]};

/ The Almgren-Chriss objective of a schedule, in fractions of the order's value: the temporary-impact cost plus the risk
/ term, eta_net * sum(n^2) / tau + risk * sigma^2 * tau * sum(x^2) over the slices (the permanent-impact term is the same
/ for any schedule that completes and drops out of a comparison).
/ @param risk the risk aversion
/ @param sigma the volatility over the interval, a fraction
/ @param eta_net the net temporary impact
/ @param slices the number of slices
/ @param traded the share traded in each slice
/ @return the objective
/ @private
.qf.exec.bench_ac_objective:{[risk;sigma;eta_net;slices;traded]
    tau:1f%slices;
    held:1f-sums traded;
    impact:eta_net*(sum traded*traded)%tau;
    variance:(risk*sigma*sigma*tau)*sum held*held;
    impact+variance};

/ The gap of one parent's fills to the optimal schedule, in bps: the objective of the schedule the fills made less that of
/ the optimal one. Null unless the fills completed the order inside its window.
/ @param times the fills' times
/ @param sizes their sizes
/ @param window the order's start, end and total quantity
/ @param model risk (the risk aversion), sigma (the volatility over the interval), eta_net (the net temporary impact) and slices
/ @return the gap in bps, null where the fills are not a complete schedule inside [start, end]
/ @private
.qf.exec.bench_ac_one:{[times;sizes;window;model]
    start:window 0;
    end:window 1;
    total:window 2;
    if[(null start) or (null end) or null total; :0n];
    width:`float$end-start;
    if[not width>0f; :0n];
    if[(any null sizes) or (any sizes<=0f) or (any times<start) or any times>end; :0n];
    if[(abs (sum sizes)-total)>1e-6*total; :0n];
    slices:model`slices;
    slot:(slices-1)&floor slices*(`float$times-start)%width;
    traded:{[slot;sizes;j] sum sizes where slot=j}[slot;sizes] each til slices;
    actual:traded%sum sizes;
    holdings:.qf.exec.bench_ac_holdings[model`risk;model`sigma;model`eta_net;slices];
    optimal:(-1_holdings)-1_holdings;
    actual_cost:.qf.exec.bench_ac_objective[model`risk;model`sigma;model`eta_net;slices;actual];
    optimal_cost:.qf.exec.bench_ac_objective[model`risk;model`sigma;model`eta_net;slices;optimal];
    10000f*(actual_cost-optimal_cost)};

/ The Almgren-Chriss trajectory gap: how much worse than the optimal schedule the order's own schedule was, in bps of the
/ order's value. The optimal schedule trades the order over [start_time, end_time] in `slices` equal slices so as to
/ minimise expected impact cost plus risk_aversion times the variance of the cost (Almgren and Chriss 2000); the
/ order's own schedule is what its fills did in each slice. The gap is the difference of the two objectives, so it is
/ zero for the optimal schedule, and positive (worse) for any other that completes - it prices the departure from the
/ efficient frontier in the trader's own risk aversion. Everything is normalised to the order: sigma is the volatility
/ of the price over the whole interval as a fraction, eta the temporary impact of trading the whole order evenly over
/ the interval (the price concession as a fraction), gamma the permanent impact of the whole order as a fraction, and
/ the net temporary impact over a slice is eta - gamma * tau / 2 (tau the slice's share of the interval). Defined for an
/ order that completed inside its window: null when the fills do not add up to total_qty or one lies outside
/ [start_time, end_time] - the unfilled part is the opportunity cost's, not a schedule's.
/ @param t the child fills judged, level parent: carry parent_id
/ @param m the market: needs parents (parent_id start_time end_time total_qty)
/ @param p risk_aversion (zero or more; required); sigma (positive fraction; required); eta (positive fraction; required); gamma (zero or more, default 0); slices (a whole number of at least 1, default 10)
/ @return the gap to the optimal schedule in bps per row, null where the order did not complete in its window
/ @throws error when a parameter is null or out of range, or eta is not above gamma * tau / 2, or for a bad t, m or a child whose side is not its parent's
/ @eg .qf.exec.bench_ac_gap[([] time:2026.09.17D10:00:25.000000000 2026.09.17D10:01:15.000000000; sym:2#`EURUSD; venue:2#`a; price:2#1.1; size:2#5e5; side:2#1; level:2#`parent; parent_id:2#`p1);enlist[`parents]!enlist ([] parent_id:enlist `p1; start_time:enlist 2026.09.17D10:00:00.000000000; end_time:enlist 2026.09.17D10:01:40.000000000; total_qty:enlist 1e6);`risk_aversion`sigma`eta`slices!(1000f;0.004;0.002;2)]  -> 10 10f
.qf.exec.bench_ac_gap:{[t;m;p]
    q:.qf.exec.bench_params[`ac_gap;t;m;p];
    risk:q`risk_aversion;
    gamma:q`gamma;
    slices:q`slices;
    if[not ((type risk) in -5 -6 -7 -8 -9h) and risk>=0f; '"bench_ac_gap: param risk_aversion must be a number, zero or more (a null is refused)"];
    if[not ((type gamma) in -5 -6 -7 -8 -9h) and gamma>=0f; '"bench_ac_gap: param gamma must be a number, zero or more"];
    slices_ok:$[(type slices) in -5 -6 -7 -8 -9h; (slices>=1) and slices=floor slices; 0b];
    if[not slices_ok; '"bench_ac_gap: param slices must be a whole number, at least 1"];
    slices:`long$slices;
    sigma:.qf.util.param_positive[`bench;`ac_gap;q;`sigma];
    eta:.qf.util.param_positive[`bench;`ac_gap;q;`eta];
    eta_net:eta-((0.5*gamma)%slices);
    if[not eta_net>0f; '"bench_ac_gap: param eta must exceed gamma over twice the slices (the temporary impact net of the permanent one is not positive)"];
    pr:.qf.exec.bench_parent_of[`ac_gap;t;m];
    pid:.qf.exec.bench_parent_ids t; by_parent:group pid;
    model:`risk`sigma`eta_net`slices!(risk;sigma;eta_net;slices);
    / by_parent: one grouping of the fills, not a scan of every row per parent (O(fills), not O(parents*fills))
    v:.qf.exec.bench_per_parent[pid;{[t;pid;by_parent;pr;model;rows]
        {[t;pid;by_parent;pr;model;r]
            if[not pr[`has] r; :0n];
            mine:by_parent pid r;
            window:((pr`start_time) r;(pr`end_time) r;(pr`total_qty) r);
            .qf.exec.bench_ac_one[(t`time) mine;`float$(t`size) mine;window;model]
            }[t;pid;by_parent;pr;model] each rows}[t;pid;by_parent;pr;model]];
    .qf.exec.bench_finish[`ac_gap;t;v]};

\d .

/ The registry rows of the parent-level costs.
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`delay_cost;`parent;`t.parent_id`parents.parent_id`parents.side`parents.decision_time`parents.start_time`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`is_delay;`parent;`t.parent_id`parents.parent_id`parents.side`parents.decision_time`parents.start_time`parents.end_time`parents.total_qty`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`is_timing;`parent;`t.parent_id`parents.parent_id`parents.side`parents.decision_time`parents.start_time`parents.end_time`parents.total_qty`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`is_impact;`parent;`t.parent_id`parents.parent_id`parents.side`parents.decision_time`parents.start_time`parents.end_time`parents.total_qty`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`is_opportunity;`parent;`t.parent_id`parents.parent_id`parents.side`parents.decision_time`parents.start_time`parents.end_time`parents.total_qty`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`is_total;`parent;`t.parent_id`parents.parent_id`parents.side`parents.decision_time`parents.start_time`parents.end_time`parents.total_qty`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`perm_impact;`parent;`t.parent_id`parents.parent_id`parents.side`parents.start_time`parents.end_time`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults,enlist[`after]!enlist 0D00:05;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`temp_impact;`parent;`t.parent_id`parents.parent_id`parents.side`parents.start_time`parents.end_time`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults,enlist[`after]!enlist 0D00:05;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`missed_fill;`parent;`t.parent_id`parents.parent_id`parents.side`parents.end_time`parents.total_qty`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults,enlist[`after]!enlist 0D00:05;`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`ac_gap;`parent;`t.parent_id`parents.parent_id`parents.start_time`parents.end_time`parents.total_qty;`risk_aversion`sigma`eta`gamma`slices!(0n;0n;0n;0f;10);`bps;`cost);
