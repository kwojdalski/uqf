/ reference_library.q - the transforms and combines a reference variant is built from, beyond the flat `top` and `best` (.qetl.reference, #2289).
/ .
/ A variant is SELECT x TRANSFORM x COMBINE (reference_variant.q). The transforms here read a book's DEPTH, so
/ they run over the gathered slice (variant_run.q) - the few books the variants matched, with their ladders - and
/ never over the market. Each is a pure function of one book:
/ .
/   micro      the micro-price, (bid x ask size + ask x bid size) / (bid size + ask size) at level 0: the mid
/              leaned toward the thinner side. bid and ask are both the micro-price; the weight is the size quoted.
/   vwap       the price of filling `qty` into each side: the bid side sells it down the bid ladder, the ask
/              side buys it up the ask ladder. A side whose ladder is thinner than `qty` is null - it cannot be filled.
/   mid_sized  the level-0 bid and ask, weighted by the size quoted at level 0 on both sides.
/   topn_w     the size-weighted average price of the first `n` levels of each side, weighted by the size
/              of those levels.
/ .
/ A combine is a pure function of the books matched to ONE instant across venues:
/ .
/   median     the median of each side and of the books' mids.
/   wmean      the mean of each side and of the books' mids, weighted by the transform's `w`.
/ .
/ Two PARAMETERISED combines weight the venues rather than the books (#3017); each declares what it reads (reference_variant.q,
/ add_combine) and takes its own `params`:
/ .
/   venue_wmean  a fixed weight per venue, `other` split among the live venues the weights do not name; renormalised over the live
/                venues while the declared weight that is live is at least min_weight, else null.
/   anti_spoof   a weight per venue from the volume that TRADED there in a trailing window, decayed by how long ago (below).
/ .
/ A transform returns the table bid, ask and optionally w; the combine receives it with the book's clock. A null side
/ is a side no one quotes: it is left out of a side's mean and median, and a book with either side null has no mid.
/ .
/ Q TRAP. `n#x` WRAPS when x is shorter than n (3#1 2 is 1 2 1): every "first n levels" here is `n sublist`.

\d .

/ A table a transform that reads depth may read: it carries the columns the transform declares, and its `rid` is its own row index.
/ @param variant the variant, for the message
/ @param needs the columns the transform declares it reads
/ @param tob the table
/ @return tob
/ @throws error naming the variant and the columns tob lacks, or when its rid is not 0, 1, 2, ...
/ @eg count .qetl.reference.require_slice[`eg;`bid_sizes;([] bid_sizes:(); rid:`long$())]  ->  0
.qetl.reference.require_slice:{[variant;needs;tob]
    need:distinct needs,`rid;
    if[count miss:need where not need in cols tob; '"reference: ",string[variant]," reads ",(", " sv string needs),", so the books must carry ",(", " sv string miss)," - read them with .qetl.variant.read"];
    if[not (tob`rid)~til count tob; '"reference: ",string[variant]," reads depth, so the books' rid must be their row index (.qetl.variant.slice)"];
    tob}

/ The weight of a book: the size quoted at level 0 of both sides, a missing side counting for nothing.
/ @param slice books with bid_sizes and ask_sizes
/ @return a float per book
/ @eg .qetl.reference.top_size[([] bid_sizes:enlist 1 2f; ask_sizes:enlist 3 4f)]  ->  enlist 4f
.qetl.reference.top_size:{[slice]
    side:{[s] 0f^{$[count x; first x; 0n]} each s};
    (side slice`bid_sizes)+side slice`ask_sizes}

/ The levels of one side of one ladder someone could deal at, by .qf.mkt.level_ok - the ONE rule (#1021), as
/ .qf.mkt.sweep_price skips them (#1146): a null or non-positive price or size is no level (#3337).
/ @param who the caller, for the message
/ @param prices the ladder's prices, best first
/ @param sizes the ladder's sizes
/ @return (prices;sizes) of the usable levels, best first, as floats
/ @throws error naming the caller when prices and sizes differ in length
/ @eg .qetl.reference.usable_levels["eg";100 0n 102f;100 100 100f]  ->  (100 102f;100 100f)
.qetl.reference.usable_levels:{[who;prices;sizes]
    if[(count prices)<>count sizes; '"reference: ",who," - the ladder's prices and sizes must be the same length"];
    ok:.qf.mkt.level_ok[p:"f"$prices;s:"f"$sizes];
    (p where ok;s where ok)}

/ The price of filling a quantity into one side of one ladder: the first levels, to the quantity, volume-weighted.
/ @param qty the quantity to fill, positive
/ @param prices the ladder's prices, best first
/ @param sizes the ladder's sizes
/ @return the volume-weighted price over the usable levels (usable_levels), null when they hold less than the quantity
/ @throws error when prices and sizes differ in length
/ @eg .qetl.reference.fill_price[150f;100 101 102f;100 100 100f]  ->  100.33333333333333
.qetl.reference.fill_price:{[qty;prices;sizes]
    lv:.qetl.reference.usable_levels["fill_price";prices;sizes];
    prices:first lv; sizes:last lv;
    if[qty>sum sizes; :0n];
    behind:sums[sizes]-sizes;
    taken:0f|sizes&qty-behind;
    (sum taken*prices)%qty}

/ The size-weighted price of the first n levels of one side of one ladder.
/ @param n how many levels
/ @param prices the ladder's prices, best first
/ @param sizes the ladder's sizes
/ @return the size-weighted price of the first n usable levels (usable_levels), null when there are none
/ @throws error when prices and sizes differ in length
/ @eg .qetl.reference.level_price[2;100 101 102f;100 300 500f]  ->  100.75
.qetl.reference.level_price:{[n;prices;sizes]
    lv:.qetl.reference.usable_levels["level_price";prices;sizes];
    p:n sublist first lv;
    s:n sublist last lv;
    $[0f<sum s; (sum p*s)%sum s; 0n]}

.qetl.reference.add_transform[`micro;`bid`ask`bid_sizes`ask_sizes;(`symbol$())!();{[slice;unused_params]
    bs:{$[count x; first x; 0n]} each slice`bid_sizes;
    as:{$[count x; first x; 0n]} each slice`ask_sizes;
    live:(not null slice`bid) & (not null slice`ask) & (not null bs) & (not null as) & 0f<bs+as;
    px:?[live; ((slice[`bid]*as)+(slice[`ask]*bs))%(bs+as); 0n];
    ([] bid:px; ask:px; w:.qetl.reference.top_size slice)}];

.qetl.reference.add_transform[`vwap;`bid_prices`bid_sizes`ask_prices`ask_sizes;enlist[`qty]!enlist 1000000f;{[slice;params]
    q:params`qty;
    if[not q>0f; '"vwap: qty must be positive"];
    ([] bid:.qetl.reference.fill_price[q]'[slice`bid_prices;slice`bid_sizes]; ask:.qetl.reference.fill_price[q]'[slice`ask_prices;slice`ask_sizes])}];

.qetl.reference.add_transform[`mid_sized;`bid`ask`bid_sizes`ask_sizes;(`symbol$())!();{[slice;unused_params]
    ([] bid:slice`bid; ask:slice`ask; w:.qetl.reference.top_size slice)}];

.qetl.reference.add_transform[`topn_w;`bid_prices`bid_sizes`ask_prices`ask_sizes;enlist[`n]!enlist 3;{[slice;params]
    k:params`n;
    if[not k>0; '"topn_w: n must be positive"];
    b:.qetl.reference.level_price[k]'[slice`bid_prices;slice`bid_sizes];
    a:.qetl.reference.level_price[k]'[slice`ask_prices;slice`ask_sizes];
    sz:{[k;s] sum k sublist s};
    ([] bid:b; ask:a; w:(sz[k] each slice`bid_sizes)+sz[k] each slice`ask_sizes)}];

/ A promoted variant's transform: the price its transform stored, flat, beside the book (.qetl.variant.promote).
.qetl.reference.add_transform[`stored;`bid`ask`w;(`symbol$())!();{[rows;unused_params] ([] bid:rows`bid; ask:rows`ask; w:rows`w)}];

/ The median of each side and of the books' mids, per instant; null where no book has the side.
.qetl.reference.combines[`median]:{[tid;px;n]
    / a non-positive side (an empty book written 0 or -1) is no price: null, as `best` reads it
    bid:?[px[`bid]>0f;px`bid;0n]; ask:?[px[`ask]>0f;px`ask;0n];
    t:([] tid:tid; bid:bid; ask:ask; mid:?[(null bid)|null ask;0n;0.5*(bid+ask)]);
    / med does not skip nulls (they sort first and count toward the middle): take the median of the live values only
    live_med:{[x] $[count v:x where not null x; med v; 0n]};
    g:0!select b:live_med bid, a:live_med ask, m:live_med mid by tid from t;
    ([] bid:@[n#0n;g`tid;:;g`b]; ask:@[n#0n;g`tid;:;g`a]; mid:@[n#0n;g`tid;:;g`m])};

/ The weighted mean of each side and of the books' mids, per instant; a book without the side adds neither weight nor price to it.
.qetl.reference.combines[`wmean]:{[tid;px;n]
    w:$[`w in cols px; px`w; (count tid)#1f];
    / a non-positive side (an empty book written 0 or -1) is no price: null, as `best` reads it
    bid:?[px[`bid]>0f;px`bid;0n]; ask:?[px[`ask]>0f;px`ask;0n];
    mid:?[(null bid)|null ask;0n;0.5*(bid+ask)];
    t:([] tid:tid; bid:bid; ask:ask; mid:mid; w:w);
    g:0!select b:(sum w*bid)%sum w*not null bid, a:(sum w*ask)%sum w*not null ask, m:(sum w*mid)%sum w*not null mid by tid from t;
    ([] bid:@[n#0n;g`tid;:;g`b]; ask:@[n#0n;g`tid;:;g`a]; mid:@[n#0n;g`tid;:;g`m])};


/ VENUE WEIGHTS. The weighted mean a venue combine takes: each book's price, weighted, over the books that have one.
/ @param tid the instant each book belongs to
/ @param v the price of each book, null where the book has none
/ @param w the weight of each book
/ @param n the number of instants
/ @return a dictionary num, den: the sum of weight x price and the sum of weights, over the books with a price, per instant (0 where none)
/ @eg .qetl.reference.blend[0 0;1 3f;1 1f;1]`num  ->  enlist 4f
.qetl.reference.blend:{[tid;v;w;n]
    g:0!select num:sum w*v, den:sum w by tid from ([] tid:tid; v:v; w:w) where not null v;
    `num`den!(@[n#0f;g`tid;:;g`num];@[n#0f;g`tid;:;g`den])}

/ The three prices of a venue combine: each side and the mid, from the weight a function gives each book of a side.
/ @param px the combine's table: bid, ask, and the columns the weights need
/ @param tid the instant each book belongs to
/ @param n the number of instants
/ @param weights {[live;tid;px] ...} - the weight of each book given which of them have the price (a boolean per book) and the instant each belongs to
/ @param enough {[den] ...} - a boolean per instant given the weight that was live: is it enough to price
/ @return table bid, ask, mid: one row per instant, null where the floor is not met or nothing was live
/ @eg (.qetl.reference.venue_prices[([] bid:enlist 1f; ask:enlist 2f);enlist 0;1;{[live;tid;px] live*1f};{[den] den>0}])`mid  ->  enlist 1.5
.qetl.reference.venue_prices:{[px;tid;n;weights;enough]
    mid:?[(null px`bid)|null px`ask;0n;0.5*((px`bid)+px`ask)];
    one:{[tid;n;weights;enough;px;v]
        w:weights[not null v;tid;px];
        b:.qetl.reference.blend[tid;v;w;n];
        ?[(enough b`den) & 0f<b`den; (b`num)%b`den; 0n]}[tid;n;weights;enough;px];
    flip `bid`ask`mid!one each (px`bid;px`ask;mid)}

/ Refuse a venue weight dictionary unless it is a positive weight per venue, `other` allowed, adding to 1.
/ @param who the variant, for the message
/ @param weights the dictionary
/ @return weights
/ @throws error when the weights are not floats keyed by venue, not all positive, or do not sum to 1
/ @eg .qetl.reference.require_weights[`eg;(`a`other)!0.6 0.4]  ->  `a`other!0.6 0.4
.qetl.reference.require_weights:{[who;weights]
    if[not (99h=type weights) and (11h=type key weights) and 9h=type value weights; '"reference: ",string[who],"'s weights must be a dictionary of venue to a float weight"];
    if[0=count weights; '"reference: ",string[who],"'s weights name no venue"];
    if[not all (value weights)>0f; '"reference: ",string[who],"'s weights must all be positive, not ",", " sv string value weights];
    if[1e-9<abs 1f-sum value weights; '"reference: ",string[who],"'s weights must sum to 1, not ",string sum value weights];
    weights}

/ Refuse a share that is not in (0;1].
/ @param who the variant, for the message
/ @param what the parameter's name
/ @param x the value
/ @return x
/ @throws error unless x is a float above 0 and at most 1
/ @eg .qetl.reference.require_share[`eg;`cap;0.5]  ->  0.5
.qetl.reference.require_share:{[who;what;x]
    if[not (-9h=type x) and (x>0f) and x<=1f; '"reference: ",string[who],"'s ",string[what]," must be above 0 and at most 1, not ",string x];
    x}

.qetl.reference.add_combine[`venue_wmean;enlist `venue;`weights`min_weight!(enlist[`other]!enlist 1f;1f);
    {[who;params]
        .qetl.reference.require_weights[who;params`weights];
        .qetl.reference.require_share[who;`min_weight;params`min_weight]};
    {[tid;px;n;params]
        named:`other _ params`weights;
        other:0f^(params`weights)`other;
        enough:{[m;den] den>=m-1e-9}[params`min_weight];
        / a named venue weighs what is declared; `other` is split equally among the live venues that are not named
        weights:{[named;other;live;tid;px]
            isn:(px`venue) in key named;
            unnamed:live & not isn;
            k:exec sum unnamed by tid from ([] tid:tid; unnamed:unnamed);
            kind:k tid;
            live*?[isn; 0f^named px`venue; other%1|kind]}[named;other];
        .qetl.reference.venue_prices[px;tid;n;weights;enough]}];

/ The decayed volume one partition of the trades holds in each row's window: size x exp(-(at - trade time) / half_life) over the trades in
/ [at - window, at]. The partition is read in its declared sort (sym, venue, ..., clock) by two bisections per row - the first trade in
/ the window and the first after it - and only the window's own rows are indexed: no where clause, no column copy, so the heap grows
/ with the window and never with the table.
/ @param tb one partition of the trades, arranged
/ @param o the trades' declared sort
/ @param window how far back from each instant a trade counts
/ @param half_life the age at which a trade's weight has fallen by a factor e: the decay is exp(-age / half_life)
/ @param sy the sym of each row
/ @param venue the venue of each row
/ @param at the instant of each row
/ @return a float per row, 0 where the venue traded nothing in the partition's part of the window
/ @eg .qetl.reference.partition_volume[0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); size:`float$());`sym`venue`source_time;0D00:01;0D00:01;enlist `a;enlist `x;enlist 2026.09.17D10:00:00]  ->  enlist 0f
.qetl.reference.partition_volume:{[tb;o;window;half_life;sy;venue;at]
    k:count at;
    if[(0=count tb) or 0=k; :k#0f];
    ks:-1_o;
    run:(ks xkey .qetl.mapped.runs[o;tb;distinct sy]) flip ks!(sy;venue);
    lo0:0^run`lo;
    hi0:0^run`hi;
    col:tb last o;
    / the first trade at or after the window's start, and the first after the instant: [lo;hi) is the window
    lo:.qetl.mapped.after[col;lo0;hi0;(at-window)-1];
    hi:.qetl.mapped.after[col;lo0;hi0;at];
    cnt:0|hi-lo;
    idx:raze lo+'til each cnt;
    own:(til k) where cnt;
    age:(at own)-.qetl.mapped.plain col idx;
    decayed:0f^((tb`size) idx)*exp neg age%half_life;
    g:exec sum decayed by own from ([] own:own; decayed:decayed);
    @[k#0f;key g;:;value g]}

/ The trades must be sorted on the clock of the instant that is priced. The window ends at a book's as-of time (its source_time, the
/ venue's own clock), so a table bisected on another column - the plant's receipt time - would cut the window short by the venue's latency
/ and say nothing. Refused rather than corrected: declare the trades sorted (sym, venue, <that clock>).
/ @param who the variant, for the message
/ @param name the trades table's name
/ @return the table's declared sort
/ @throws error when the sort is not an equality key pair then the market's as-of column
/ @eg .qetl.reference.require_trades_clock[`eg;`market_data]  ->  `sym`venue`source_time
.qetl.reference.require_trades_clock:{[who;name] .qetl.reference.require_clock[who;name;"trades"]}

/ A table read by two bisections per (sym, venue) must be sorted on the clock of the instants priced: what require_trades_clock holds the trades
/ to, for any table a combine reads in a window (the trades; the books anti_spoof_persistent reads).
/ @param who the variant, for the message
/ @param name the table's name
/ @param noun what the table holds, for the message: "trades" or "books"
/ @return the table's declared sort
/ @throws error when the sort is not an equality key pair then the market's as-of column
/ @eg .qetl.reference.require_clock[`eg;`market_data;"books"]  ->  `sym`venue`source_time
.qetl.reference.require_clock:{[who;name;noun]
    o:.qetl.mapped.order_of name;
    clock:last .qetl.mapped.market_order[];
    if[(3<>count o) or clock<>last o;
        '"reference: ",string[who]," prices on the clock ",string[clock]," and reads the ",noun," on the same clock, but ",string[name]," is sorted by ",(", " sv string o)," - declare it sorted (sym, venue, ",string[clock],")"];
    o}

/ How many days either side of a time's date a row may be stored (#3197). A partition is the plant's RECEIPT date and a window is cut on
/ the source's clock, so a trade at 23:59:58 by the venue's clock received after midnight sits in the next date's partition: a window
/ reads every registered partition within this many days of the dates it touches. And a window is priced only when every date from its
/ first through this many days after its last is registered (.qetl.reference.held, #3342): with the next date's partition absent, a venue
/ whose late trades sit there read as having traded nothing.
.qetl.reference.skew:1

/ Is each window's every partition registered: each date from its first through .qetl.reference.skew days after its last (#3342 TIME3-3).
/ A row is stored under its receipt date, up to the skew after its source date, so the dates a window touches are not all it needs.
/ @param have the registered dates
/ @param first_day the first date of each window
/ @param last_day the last date of each window
/ @return a boolean per window
/ @eg .qetl.reference.held[2026.12.05 2026.12.06;enlist 2026.12.05;enlist 2026.12.05]  ->  enlist 1b
.qetl.reference.held:{[have;first_day;last_day] {[have;a;b] all (a+til 1+b-a) in have}[have]'[first_day;last_day+.qetl.reference.skew]}

/ The decayed volume that traded on each (sym, venue) in the window ending at each instant, over the trades' date partitions: each
/ registered date within .qetl.reference.skew of a date the window touches is read as one partition (partition_volume) and the volumes add. A window whose dates are not ALL registered
/ - through the skew after its last, where its late receipts are (.qetl.reference.held) - is not priced: its volume is null, never the part of it
/ that is held. A window cut by midnight must not look like a quiet venue.
/ @param who the variant, for the message
/ @param name the trades table's name
/ @param window how far back from each instant a trade counts
/ @param half_life the age at which a trade's weight has fallen by a factor e
/ @param sy the sym of each row
/ @param venue the venue of each row
/ @param at the instant of each row
/ @return a float per row: the decayed volume, 0 where the venue traded nothing, null where a date the window needs is not registered
/ @throws error when the table is not registered, is not sorted on the clock of the instants, lacks size, or is not arranged
/ @eg {e:([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); size:`float$()); .qetl.reference.add_trades[`eg_trades;;e] each 2026.09.17 2026.09.18; `.qetl.plant.sort_rules upsert ([] table:3#`eg_trades; column:`sym`venue`source_time; att:`p``); .qetl.reference.traded_volume[`eg;`eg_trades;0D00:01;0D00:01;enlist `a;enlist `x;enlist 2026.09.17D10:00:00]}[]  ->  enlist 0f
.qetl.reference.traded_volume:{[who;name;window;half_life;sy;venue;at]
    parts:.qetl.reference.trades_partitions[who;name];
    o:.qetl.reference.require_trades_clock[who;name];
    first_day:`date$at-window;
    last_day:`date$at;
    held:.qetl.reference.held[key parts;first_day;last_day];
    c:`parts`o`window`half_life`sy`venue`at`first_day`last_day`held!(parts;o;window;half_life;sy;venue;at;first_day;last_day;held);
    got:{[c;d] .qetl.reference.day_volume[c;d]}[c] each key parts;
    {[out;g] @[out;g 0;+;g 1]}/[?[held;(count at)#0f;0n];got]}

/ Private: one registered date's part of every window that touches it, as (rows; volumes).
/ @private
.qetl.reference.day_volume:{[c;d]
    tb:(c`parts) d;
    if[not `size in cols tb; '"reference: the trades need a size column, and the partition of ",string[d]," has none"];
    i:where (c`held) & ((c`first_day)<=d+.qetl.reference.skew) & (c`last_day)>=d-.qetl.reference.skew;
    if[0<count tb; .qetl.mapped.require_arranged[`trades;c`o;tb]];
    (i;.qetl.reference.partition_volume[tb;c`o;c`window;c`half_life;(c`sy) i;(c`venue) i;(c`at) i])}

/ Register one date's partition of a trades table. The table is the date-only select of a mapped partition (or a table in memory), arranged by its
/ declared sort. A window is priced only when every date it touches, and the .qetl.reference.skew after, is registered.
/ @param name the trades table's name, as the combine's `trades` parameter
/ @param date the partition's date
/ @param tb the partition
/ @return name
/ @eg .qetl.reference.add_trades[`eg_trades;2026.09.17;([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); size:`float$())]  ->  `eg_trades
.qetl.reference.add_trades:{[name;date;tb]
    if[not (-14h=type date) and 98h=type tb; '"reference: add_trades takes a date and the partition's table"];
    held:$[name in key .qetl.reference.tables; first .qetl.reference.tables name; (`date$())!()];
    held[date]:tb;
    .qetl.reference.tables[name]:enlist held;
    name}

/ Take a trades table's partitions back out.
/ @param name the trades table's name
/ @return name
/ @eg .qetl.reference.drop_trades `eg_trades  ->  `eg_trades
.qetl.reference.drop_trades:{[name] .qetl.reference.tables:(enlist name) _ .qetl.reference.tables; name}

/ The partitions registered for a trades table: date -> table.
/ @param who the variant, for the message
/ @param name the table's name
/ @return the dictionary
/ @throws error when none is registered
/ @eg {.qetl.reference.add_trades[`eg_trades;2026.09.17;([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); size:`float$())]; count .qetl.reference.trades_partitions[`eg;`eg_trades]}[]  ->  1
.qetl.reference.trades_partitions:{[who;name]
    if[not name in key .qetl.reference.tables; '"reference: ",string[who]," reads the trades table ",string[name],", but no partition of it is registered - .qetl.reference.add_trades[name;date;table], one per date a window can touch or its rows be received on"];
    first .qetl.reference.tables name}

/ The trades tables a run hands the combines that read them: name -> the dictionary of date -> partition (add_trades). A partition is
/ `select <columns> from <table> where date = d`, the date and nothing else, so the columns stay mapped.
.qetl.reference.tables:(`symbol$())!()

/ Refuse a trailing window or a decay that is not a positive span.
/ @param who the variant, for the message
/ @param what the parameter's name
/ @param x the value
/ @return x
/ @throws error unless x is a timespan above zero
/ @eg .qetl.reference.require_span[`eg;`window;0D00:05]  ->  0D00:05:00.000000000
.qetl.reference.require_span:{[who;what;x]
    if[not (-16h=type x) and x>0D; '"reference: ",string[who],"'s ",string[what]," must be a timespan above zero"];
    x}

/ Cap each venue's share at `cap`, the excess going to the venues below it in proportion to their weight.
/ @param tid the instant each book belongs to
/ @param w the weight of each book (zero for a book with no price on the side)
/ @param cap the most one venue may weigh, in (0;1]
/ @return the shares: per instant they add to 1, no one above cap - or null for an instant whose live books are too few for the cap to hold (fewer than 1 / cap)
/ @eg .qetl.reference.capped[0 0 0;3 1 1f;0.5]  ->  0.5 0.25 0.25
.qetl.reference.capped:{[tid;w;cap]
    t:([] tid:tid; w:w; live:w>0f);
    t:update k:sum live by tid from t;
    t:update capped:0b from t;
    done:0b;
    while[not done;
        / what the capped venues leave, shared out among the others by weight
        t:update room:1f-(cap*sum capped), open:live & not capped by tid from t;
        t:update s:?[capped; cap; ?[open; w*room%sum w*open; 0f]] by tid from t;
        t:update more:live & (not capped) & s>cap+1e-12 from t;
        done:not any t`more;
        t:update capped:capped|more from t];
    / a instant that cannot be capped: its books together hold less than a whole at the cap
    ?[(cap*t`k)<1f-1e-9; 0n; t`s]}

/ Refuse an anti_spoof parameter set that is not acceptable, in words: the trades, the span of the window and of the decay, the volume floor, the cap,
/ and the clock of a trades table the plant declares. Shared by every combine that weights venues by traded volume (anti_spoof_persistent too).
/ @param who the variant, for the message
/ @param params the completed parameters: trades, window, half_life, min_volume, cap
/ @return ::
/ @throws error naming the variant and the parameter
/ @eg .qetl.reference.check_volume_params[`eg;`trades`window`half_life`min_volume`cap!(`crypto_public_trades;0D00:05;0D00:01;0f;1f)]  ->  ::
.qetl.reference.check_volume_params:{[who;params]
    if[not -11h=type params`trades; '"reference: ",string[who],"'s trades must be the name of a table"];
    .qetl.reference.require_span[who;`window;params`window];
    .qetl.reference.require_span[who;`half_life;params`half_life];
    if[not (-9h=type params`min_volume) and params[`min_volume]>=0f; '"reference: ",string[who],"'s min_volume must be a float of zero or more"];
    .qetl.reference.require_share[who;`cap;params`cap];
    / a table the plant declares is held to the clock now; any other, when it is first read
    if[(params`trades) in exec table from .qetl.plant.sort_rules; .qetl.reference.require_trades_clock[who;params`trades]]}

/ The books a venue-weighted price is taken over, the venues weighted by the volume that TRADED on them (anti_spoof's whole price, and the weights of
/ anti_spoof_persistent): each venue's bid, ask and mid are in px, a venue weighs its decayed traded volume, capped at `cap` of the whole, and a venue
/ below min_volume makes the price null. A window with a date the trades were not registered for is not priced, and the run says why in .qetl.reference.unpriced.
/ @param who the variant, for the message
/ @param tid the instant each book belongs to
/ @param px the books: bid, ask, venue, sym, at
/ @param n the number of instants
/ @param params the completed parameters
/ @return table bid, ask, mid: one row per instant
/ @eg {.qetl.reference.add_trades[`eg_trades;2026.09.17;([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); size:`float$())]; `.qetl.plant.sort_rules upsert ([] table:3#`eg_trades; column:`sym`venue`source_time; att:`p``); count .qetl.reference.volume_priced[`eg;enlist 0;([] bid:enlist 1f; ask:enlist 2f; venue:enlist `x; sym:enlist `a; at:enlist 2026.09.17D10:00:00);1;`trades`window`half_life`min_volume`cap!(`eg_trades;0D00:05;0D00:01;0f;1f)]}[]  ->  1
.qetl.reference.volume_priced:{[who;tid;px;n;params]
    vol:.qetl.reference.traded_volume[who;params`trades;params`window;params`half_life;px`sym;px`venue;px`at];
    cap:params`cap;
    min_volume:params`min_volume;
    / a venue weighs the volume that traded there, never the size it shows; capped, the excess goes to the others
    weights:{[vol;cap;live;tid;unused_px]
        w:live*0f^vol;
        total:(exec sum w by tid from ([] tid:tid; w:w)) tid;
        / the shares add to 1 per instant; scaled by the volume behind them, so the volume is what min_volume is held against
        0f^total*.qetl.reference.capped[tid;w;cap]}[vol;cap];
    ok:{[m;den] den>=m}[min_volume];
    r:.qetl.reference.venue_prices[px;tid;n;weights;ok];
    / a window with a date it needs the trades were not registered for is not priced, and the run says why: .qetl.reference.unpriced
    unheld:null vol;
    .qetl.reference.unpriced:([] sym:(px`sym) where unheld; at:(px`at) where unheld; reason:(count where unheld)#enlist "a date the window needs is not registered for ",string[params`trades]," - one it touches, or one up to .qetl.reference.skew after, where its late receipts are");
    bad:tid where unheld;
    r:update bid:?[i in bad;0n;bid], ask:?[i in bad;0n;ask], mid:?[i in bad;0n;mid] from r;
    r}

.qetl.reference.add_combine[`anti_spoof;`venue`sym`at;
    `trades`window`half_life`min_volume`cap!(`crypto_public_trades;0D00:05:00;0D00:01:00;0f;1f);
    .qetl.reference.check_volume_params;
    {[tid;px;n;params] .qetl.reference.volume_priced[`anti_spoof;tid;px;n;params]}];

/ Why the last anti_spoof pricing left a window unpriced: the sym and instant, and the reason. Empty when every window was held.
.qetl.reference.unpriced:([] sym:`symbol$(); at:`timestamp$(); reason:())

\d .
