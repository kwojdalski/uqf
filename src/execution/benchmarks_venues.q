/ benchmarks_venues.q - the price benchmarks read across venues and across similar flow (.qf.exec, #3067): the best
/ price at the time, the consolidated mid, the peer-flow price and the same-flow-segment price. Level `market`, kind
/ `price`. The contract is benchmarks.q's.
/ .
/ The venue benchmarks reuse the cross-venue rule markouts are priced by (.qf.mkt.best_across_venues): per venue the
/ latest top of book at or before the instant, dropped when older than max_age, then the highest bid and the lowest ask
/ over the venues left. The peer benchmarks are VWAPs of the public trades that came BEFORE the trade (strictly before,
/ so a print is never its own peer): what similar flow was paying in the minutes just ahead.

\d .

/ The best price at the time: the price the trader's own side could have had at the touch of the best venue - the
/ lowest ask over the live venues for a buy, the highest bid for a sell - at the trade's instant (less lag). A venue's
/ book older than max_age does not count. A trade is judged against the market's touch, not the touch of its own venue.
/ A crossed consolidated book (one venue's bid above another's ask) still gives each side its touch: that ask could be
/ bought, which is the question this benchmark asks; consolidated_mid, whose answer would be no price, is null there.
/ @param t the trades judged
/ @param m the market: needs book (time sym venue bid ask), one book stream per venue
/ @param p lag (read the books this long before the trade, default 0D); max_age (default 5 seconds)
/ @return the best price available to the trade's side, null when no venue has a live book on that side
/ @throws error for a bad t, m or param
/ @eg .qf.exec.bench_best_venue[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);enlist[`book]!enlist ([] time:2#2026.09.17D10:00:00.000000000; sym:2#`EURUSD; venue:`a`b; bid:1.0999 1.1000; ask:1.1003 1.1002);::]  -> ,1.1002
.qf.exec.bench_best_venue:{[t;m;p]
    q:.qf.exec.bench_params[`best_venue;t;m;p];
    .qf.exec.bench_book_params[`best_venue;q];
    best:.qf.exec.bench_cross_venue[t;m;q];
    .qf.exec.bench_finish[`best_venue;t;?[(t`side)>0;best`ask;best`bid]]};

/ The consolidated cross-venue mid: the middle of the best bid and the best ask over the venues with a live book, at
/ the trade's instant (less lag). The mid of the market as a whole, where mid_at_trade is the mid of whichever book
/ spoke last.
/ @param t the trades judged
/ @param m the market: needs book (time sym venue bid ask), one book stream per venue
/ @param p lag (default 0D); max_age (default 5 seconds)
/ @return the consolidated mid, null when either side has no live venue, or when the venues' books cross (the best bid
/   above the best ask, #3145 REF-18): the middle of a crossed consolidated book is no market mid
/ @throws error for a bad t, m or param
/ @eg .qf.exec.bench_consolidated_mid[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);enlist[`book]!enlist ([] time:2#2026.09.17D10:00:00.000000000; sym:2#`EURUSD; venue:`a`b; bid:1.0999 1.1000; ask:1.1003 1.1002);::]  -> ,1.1001
.qf.exec.bench_consolidated_mid:{[t;m;p]
    q:.qf.exec.bench_params[`consolidated_mid;t;m;p];
    .qf.exec.bench_book_params[`consolidated_mid;q];
    best:.qf.exec.bench_cross_venue[t;m;q];
    .qf.exec.bench_finish[`consolidated_mid;t;?[best[`bid]>best`ask;0n;best`mid]]};

/ The best bid, best ask and mid across venues at each trade: .qf.mkt.best_across_venues over the book rows in m,
/ priced at the trade's instant less lag. Null (all three) when m holds no book.
/ @param t the trades
/ @param m the market
/ @param q the merged params of a benchmark that declares lag and max_age
/ @return a table bid, ask, mid aligned to t
/ @private
.qf.exec.bench_cross_venue:{[t;m;q]
    book:.qf.exec.bench_input[m;`book];
    if[0=count book; :([] bid:.qf.exec.bench_null t; ask:.qf.exec.bench_null t; mid:.qf.exec.bench_null t)];
    tob:`time`sym`venue`bid`ask#book;
    targets:([] sym:t`sym; time:(t`time)-q`lag);
    .qf.mkt.best_across_venues[tob;targets;q`max_age]};

/ The peer-flow benchmark: the VWAP of the public trades that look like this one - the same instrument, the same
/ side and the same size bucket - in the window before it. How much similar flow was paying just ahead, which is what
/ a trade of this kind should expect. The size buckets are the intervals between size_edges (a size below the first
/ edge is its own bucket). Null with fewer than min_peers peers: a price from one print is no benchmark.
/ @param t the trades judged
/ @param m the market: needs trades (time sym price size side)
/ @param p window (how far back the peers reach, default 5 minutes); size_edges (ascending bucket edges in the size unit, default 0, 1m, 5m, 25m, 100m); min_peers (the fewest peers, default 3)
/ @return the peers' VWAP per trade, null with too few peers
/ @throws error when window is not positive, size_edges is not ascending or min_peers is below 1, or for a bad t, m or param
/ @eg .qf.exec.bench_peer_flow[([] time:enlist 2026.09.17D10:00:10.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 2e6; side:enlist 1);enlist[`trades]!enlist ([] time:2026.09.17D10:00:01.000000000 2026.09.17D10:00:02.000000000 2026.09.17D10:00:03.000000000; sym:3#`EURUSD; venue:3#`a; price:1.0 2.0 9.0; size:2e6 2e6 2e6; side:1 1 -1);`min_peers`window!(2;0D00:01)]  -> ,1.5
.qf.exec.bench_peer_flow:{[t;m;p]
    q:.qf.exec.bench_params[`peer_flow;t;m;p];
    window:.qf.util.param_span[`bench;`peer_flow;q;`window];
    min_peers:.qf.exec.bench_min_peers[`peer_flow;q];
    edges:.qf.exec.bench_edges[`peer_flow;q];
    tape:.qf.exec.bench_input[m;`trades];
    if[0=count tape; :.qf.exec.bench_finish[`peer_flow;t;.qf.exec.bench_null t]];
    tape_key:.qf.exec.bench_group_key (tape`sym;tape`side;edges bin `float$tape`size);
    t_key:.qf.exec.bench_group_key (t`sym;t`side;edges bin `float$t`size);
    peers:.qf.exec.bench_peer_vwap[tape_key;tape;t_key;t`time;window];
    .qf.exec.bench_finish[`peer_flow;t;?[(peers`peers)>=min_peers;peers`vwap;0n]]};

/ The fewest peers a peer benchmark may be built from, refused when below one.
/ @param name the benchmark
/ @param q its merged params
/ @return min_peers
/ @throws error when min_peers is not a whole number of at least one (an integral float, 3f, counts as 3: bench_type_ok lets any numeric stand for a numeric default)
/ @private
.qf.exec.bench_min_peers:{[name;q]
    k:q`min_peers;
    ok:$[(type k) in -5 -6 -7 -8 -9h; (k>=1) and k=floor k; 0b];
    if[not ok; '("bench_",string[name],": param min_peers must be a whole number, one or more")];
    k};

/ The ascending size-bucket edges of the peer benchmark, refused when empty or not ascending.
/ @param name the benchmark
/ @param q its merged params
/ @return the edges as floats
/ @throws error when size_edges is empty or not strictly ascending
/ @private
.qf.exec.bench_edges:{[name;q]
    edges:(),`float$q`size_edges;
    if[(0=count edges) or not all (1_ edges)>-1_ edges; '("bench_",string[name],": param size_edges must be a strictly ascending list of sizes")];
    edges};

/ The key of a fill in the segment rows: its identity, (venue; sym; fill_id) as positions.q's fill_identity has it,
/ as one .qf.exec.bench_group_key symbol. Two symbols' fills may share an id on one venue (#3312), so the id alone is
/ not one. The columns are spelled here: execution does not depend on portfolio.
/ @param x a table with venue, sym and fill_id
/ @return a symbol per row, `venue|sym|fill_id`
/ @private
.qf.exec.bench_fill_key:{[x] .qf.exec.bench_group_key x`venue`sym`fill_id};

/ The segment each fill (venue; sym; fill id) was assigned: the latest row of the flow-segment table for each, as a
/ dictionary from the key of .qf.exec.bench_fill_key to the segment.
/ @param segments the flow-segment rows: time, venue, sym, fill_id, segment
/ @return a dictionary from `venue|sym|fill_id` to the segment (a long)
/ @private
.qf.exec.bench_segment_map:{[segments]
    ordered:`time xasc segments;
    keyed:([] segment_key:.qf.exec.bench_fill_key ordered; segment:ordered`segment);
    latest:0!select last segment by segment_key from keyed;
    (latest`segment_key)!latest`segment};

/ Private: every (judged trade; tape trade in its window) pair - the tape trades of the same sym at times in
/ [time - window, time) - found by one binary search per judged trade on its sym's sorted times.
/ @param tape the usable tape, sorted `sym`time xasc
/ @param t the judged trades (time sym)
/ @param judged the rows of t to pair
/ @param window a positive timespan
/ @return a list of two aligned long vectors: the judged row of t, the tape row
/ @private
.qf.exec.bench_window_pairs:{[tape;t;judged;window]
    tg:group tape`sym;
    pair_q:();
    pair_j:();
    jsyms:distinct t[`sym] judged;
    k:0;
    do[count jsyms;
        s:jsyms k;
        qi:judged where s=t[`sym] judged;
        rows:$[s in key tg; tg s; `long$()];
        if[count rows;
            tt:tape[`time] rows;
            hi:tt bin (t[`time] qi)-1;
            lo:tt bin ((t[`time] qi)-window)-1;
            cnt:0|hi-lo;
            pair_q,:raze cnt#'qi;
            pair_j,:raze rows lo+1+til each cnt];
        k+:1];
    ("j"$pair_q;"j"$pair_j)};

/ Private: the VWAP and the number of the peers of the same segment before each judged trade, each peer's segment
/ read AS IT WAS KNOWN AT THE JUDGED TRADE'S TIME (#3145): the latest segment row for the peer at or before that
/ instant. A segment is assigned from a trade's post-trade markout curve, so a row stamped after the judged trade -
/ or a later re-segmentation - is information the trade could not have been judged against, and is not used.
/ @param tape the public trades (time sym venue price size fill_id)
/ @param segments the flow-segment rows (time venue sym fill_id segment)
/ @param t the judged trades (time sym)
/ @param t_segment the segment of each judged trade, a long, null for none
/ @param window a positive timespan: peers at times in [time - window, time)
/ @return a table vwap, peers aligned to t; vwap is null with no peer
/ @private
.qf.exec.bench_segment_peers:{[tape;segments;t;t_segment;window]
    n:count t;
    vwap:n#0n;
    peers:n#0;
    usable:((not null tape`time) and ((`float$tape`price)>0f)) and (not null tape`size) and (`float$tape`size)>0f;
    tape:tape where usable;
    judged:where not null t_segment;
    if[(0=count tape) or 0=count judged; :([] vwap:vwap; peers:peers)];
    tape:`sym`time xasc tape;
    pair_q:first pairs:.qf.exec.bench_window_pairs[tape;t;judged;window];
    pair_j:last pairs;
    if[0=count pair_q; :([] vwap:vwap; peers:peers)];
    / each peer's segment as of its judged trade's time: the shared as-of rule, no tolerance
    seg_refs:([] segment_key:.qf.exec.bench_fill_key segments; time:segments`time; segment:segments`segment);
    probe:([] segment_key:.qf.exec.bench_fill_key tape pair_j; time:t[`time] pair_q);
    known:.qf.mkt.lookup[seg_refs;probe;`keys`ref_time`event_time`attach`tolerance!(enlist `segment_key;`time;`time;enlist[`segment]!enlist `segment;0Nn)];
    same:where (`ok=known`status) and (known`segment)=t_segment pair_q;
    if[0=count same; :([] vwap:vwap; peers:peers)];
    hit_j:pair_j same;
    agg:0!select notional:sum px*sz, volume:sum sz, peers:count i by judged_row from ([] judged_row:pair_q same; px:`float$tape[`price] hit_j; sz:`float$tape[`size] hit_j);
    qs:exec judged_row from agg;
    vwap[qs]:exec notional%volume from agg;
    peers[qs]:exec peers from agg;
    ([] vwap:vwap; peers:peers)};

/ The same-flow-segment benchmark: the VWAP of the public trades of the same flow segment - the segment the flow
/ segmentation (#3014) assigned the trade, the same instrument - in the window before it. How flow of the same
/ kind (informed, noise, fast-reverting, ...) was paying just ahead. NO LOOK-AHEAD (#3145): a peer counts in the
/ segment it had AS OF THE JUDGED TRADE'S TIME - the latest segment row for it stamped at or before that instant - so
/ a peer segmented only afterwards, or re-segmented later, does not change the benchmark of a trade already past.
/ The judged trade's own segment is the label being evaluated, and is its latest row. A trade or a peer without a
/ segment row is left out, and no segment rows at all is a null for every trade: the segments are an input that may
/ not exist yet.
/ @param t the trades judged: with fill_id, the id the segment rows carry
/ @param m the market: needs trades (time sym venue price size fill_id) and segments (time sym venue fill_id segment)
/ @param p window (how far back the peers reach, default 5 minutes); min_peers (the fewest peers, default 3)
/ @return the VWAP of the same segment's recent trades per trade, null with no segments or too few peers
/ @throws error when window is not positive or min_peers is below 1, or for a bad t, m or param
/ @eg .qf.exec.bench_segment_flow[([] time:enlist 2026.09.17D10:00:10.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1e6; side:enlist 1; fill_id:enlist `t4);`trades`segments!(([] time:2026.09.17D10:00:01.000000000 2026.09.17D10:00:02.000000000 2026.09.17D10:00:03.000000000; sym:3#`EURUSD; venue:3#`a; price:1.0 2.0 9.0; size:3#1e6; fill_id:`t1`t2`t3);([] time:2026.09.17D10:00:05.000000000 2026.09.17D10:00:05.000000000 2026.09.17D10:00:05.000000000 2026.09.17D10:00:20.000000000; sym:4#`EURUSD; venue:4#`a; fill_id:`t1`t2`t3`t4; segment:1 1 2 1));`min_peers`window!(2;0D00:01)]  -> ,1.5
.qf.exec.bench_segment_flow:{[t;m;p]
    q:.qf.exec.bench_params[`segment_flow;t;m;p];
    window:.qf.util.param_span[`bench;`segment_flow;q;`window];
    min_peers:.qf.exec.bench_min_peers[`segment_flow;q];
    tape:.qf.exec.bench_input[m;`trades];
    segments:.qf.exec.bench_input[m;`segments];
    if[(0=count tape) or 0=count segments; :.qf.exec.bench_finish[`segment_flow;t;.qf.exec.bench_null t]];
    by_id:.qf.exec.bench_segment_map segments;
    t_segment:.qf.exec.bench_lookup[key by_id;value by_id;.qf.exec.bench_fill_key t];
    peers:.qf.exec.bench_segment_peers[tape;segments;t;t_segment;window];
    .qf.exec.bench_finish[`segment_flow;t;?[((peers`peers)>=min_peers) and not null t_segment;peers`vwap;0n]]};

\d .

/ The registry rows of the venue and peer benchmarks.
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`best_venue;`market;`book.time`book.sym`book.venue`book.bid`book.ask;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`consolidated_mid;`market;`book.time`book.sym`book.venue`book.bid`book.ask;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`peer_flow;`market;`trades.time`trades.sym`trades.price`trades.size`trades.side;`window`size_edges`min_peers!(0D00:05;0 1000000 5000000 25000000 100000000f;3);`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`segment_flow;`market;`trades.time`trades.sym`trades.venue`trades.price`trades.size`trades.fill_id`segments.time`segments.sym`segments.venue`segments.fill_id`segments.segment`t.fill_id;`window`min_peers!(0D00:05;3);`price;`price);
