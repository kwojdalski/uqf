/ benchmarks_market.q - the price benchmarks read off the public tape and the book (.qf.exec, #3067): the previous
/ trade, the mid at the trade, the session and the volume-bucket VWAP, the fixing and the next open. Level `market`:
/ each is computable for any trade, our own or someone else's, from the market alone. Every one has kind `price` and
/ returns a price; turn it into a cost with .qf.exec.bench_cost_vs. The contract is benchmarks.q's.
/ .
/ HINDSIGHT. A benchmark is a yardstick for a trade already done, so the session VWAP, the bucket VWAP, the fixing and
/ the next open read prices AFTER the trade. That is what they are for (a trader judged against the day's VWAP is judged
/ by the whole day) and none of them is a forecast; the session VWAP has a `causal` mode for the one that has a causal
/ reading. The previous trade and the mid at the trade read nothing after the trade (lag moves the read earlier still).
/ .
/ References: the VWAP benchmark and the previous-price (tick) rules are the standard transaction-cost yardsticks, see
/ Kissell, R. (2013), The Science of Algorithmic Trading and Portfolio Management, ch. 4; the fixing as a benchmark
/ after Evans, M. (2018), Forex Trading and the WMR Fix, J. Banking and Finance 87.

\d .

/ The previous public trade: the price of the latest tape trade of the same instrument strictly before the trade, no
/ older than max_age. Strictly before, so a public print is never its own benchmark; a trade at the same instant
/ is not before it.
/ @param t the trades judged
/ @param m the market: needs trades (time sym venue price)
/ @param p max_age (the oldest the previous trade may be, default 5 seconds); same_venue (read only trades of the trade's venue, default 0b)
/ @return the previous trade's price per trade, null with none inside max_age
/ @throws error for a bad t, m or param
/ @eg .qf.exec.bench_prev_trade[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);enlist[`trades]!enlist ([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:01.000000000; sym:2#`EURUSD; venue:2#`a; price:1.0999 1.1002);::]  -> ,1.0999
.qf.exec.bench_prev_trade:{[t;m;p]
    q:.qf.exec.bench_params[`prev_trade;t;m;p];
    .qf.util.param_span[`bench;`prev_trade;q;`max_age];
    tape:.qf.exec.bench_input[m;`trades];
    if[0=count tape; :.qf.exec.bench_finish[`prev_trade;t;.qf.exec.bench_null t]];
    key_cols:$[q`same_venue; `sym`venue; enlist `sym];
    tape:.qf.exec.bench_trade_prints tape;
    found:.qf.exec.bench_asof[t;tape where (tape`price)>0f;key_cols;(t`time)-1;enlist `price;q`max_age];
    .qf.exec.bench_finish[`prev_trade;t;found`price]};

/ The mid at the trade: the mid of the latest book of the instrument at or before the trade (less lag), no older than
/ max_age. With one book per venue it is the latest book of any venue; consolidated_mid is the cross-venue mid.
/ @param t the trades judged
/ @param m the market: needs book (time sym mid)
/ @param p lag (read the book this long before the trade, default 0D: a book stamped at the trade counts); max_age (default 5 seconds)
/ @return the mid per trade, null with no fresh book
/ @throws error for a bad t, m or param
/ @eg .qf.exec.bench_mid_at_trade[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);enlist[`book]!enlist ([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; mid:enlist 1.1);::]  -> ,1.1
.qf.exec.bench_mid_at_trade:{[t;m;p]
    q:.qf.exec.bench_params[`mid_at_trade;t;m;p];
    .qf.exec.bench_book_params[`mid_at_trade;q];
    found:.qf.exec.bench_asof[t;.qf.exec.bench_input[m;`book];enlist `sym;(t`time)-q`lag;enlist `mid;q`max_age];
    / a zero, negative or infinite mid is no mid: null, not the benchmark (#3538, hunt 1220 execbench #1)
    mid:found`mid;
    .qf.exec.bench_finish[`mid_at_trade;t;?[(mid>0f) and mid<0w;mid;0n]]};

/ The session VWAP: the size-weighted average price of every public trade of the instrument in the session the trade
/ sits in (.qf.exec.vwap over the prints with a positive price and a positive size, the rule of every VWAP here). A session is the calendar day,
/ or the trading day that rolls at session_start. A hindsight benchmark - the whole session, before and after the trade
/ - unless causal, which reads only the trades before it (the VWAP so far).
/ @param t the trades judged
/ @param m the market: needs trades (time sym price size)
/ @param p session_start (the time of day a session starts at, default 0D); session_tz (the zone session_start is read in: UTC, Europe/London or America/New_York, default UTC); causal (only trades before the trade, default 0b)
/ @return the session VWAP per trade, null where the session has no trade
/ @throws error for a bad t, m or param
/ @eg .qf.exec.bench_session_vwap[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);enlist[`trades]!enlist ([] time:2026.09.17D09:00:00.000000000 2026.09.17D11:00:00.000000000; sym:2#`EURUSD; price:1.1 1.2; size:1e6 3e6);::]  -> ,1.175
.qf.exec.bench_session_vwap:{[t;m;p]
    q:.qf.exec.bench_params[`session_vwap;t;m;p];
    start:.qf.exec.bench_session_start[`session_vwap;q];
    tape:.qf.exec.bench_input[m;`trades];
    if[0=count tape; :.qf.exec.bench_finish[`session_vwap;t;.qf.exec.bench_null t]];
    tape_key:.qf.exec.bench_group_key (tape`sym;.qf.exec.bench_zoned_session[tape`time;start]);
    t_key:.qf.exec.bench_group_key (t`sym;.qf.exec.bench_zoned_session[t`time;start]);
    v:$[q`causal;
        (.qf.exec.bench_peer_vwap[tape_key;tape;t_key;t`time;2D])`vwap;
        .qf.exec.bench_group_vwap[tape_key;tape;t_key]];
    .qf.exec.bench_finish[`session_vwap;t;v]};

/ Which prints of the public tape count as volume: a time, a size, and a size that is not negative. A negative size is
/ a correction, not a trade, and a null one is no volume. The one rule the session volume and the volume clock share, so
/ the hindsight and the pre-trade volume of one session agree (#3266: the session sum counted a correction the clock
/ dropped).
/ @param tape the public trades: time and size
/ @return a boolean per print
/ @private
.qf.exec.bench_volume_prints:{[tape] (not null tape`time) and (not null tape`size) and (`float$tape`size)>=0f};

/ The prints of the public tape that are trades, for a benchmark that reads a print's price (the previous trade, the
/ fixing and the next open from trades): a correction - a negative size - is no trade, as bench_volume_prints has it. A
/ print with a null size is a price with no reported size, and stays (q orders a null below 0, so `0>size` alone dropped it).
/ Those benchmarks do not need a size, so a tape without one is taken whole.
/ @param tape the public trades, or () for none
/ @return the tape without its corrections
/ @private
.qf.exec.bench_trade_prints:{[tape] $[not 98h=type tape; tape; not `size in cols tape; tape; tape where not (not null s) and 0f>s:`float$tape`size]};

/ The volume the tape had traded in each instrument before each instant: its cumulative size, counting only trades
/ strictly before. The volume clock the bucket VWAP reads.
/ @param tape the public trades: time, sym and size
/ @param q_sym the instrument of each query
/ @param q_time the instant of each query
/ @return a list of two float vectors: the volume before each tape trade, and the volume before each query; a query of an instrument the tape never traded is null
/ @private
.qf.exec.bench_volume_clock:{[tape;q_sym;q_time]
    before_tape:(count tape)#0n;
    before_query:(count q_sym)#0n;
    usable:.qf.exec.bench_volume_prints tape;
    order:iasc tape`time;
    order:order where usable order;
    / one grouping of the tape and of the queries, not a scan of each per instrument (#3102 item 29)
    tg:group (tape`sym) order;
    qg:group q_sym;
    ks:key qg;
    i:0;
    do[count ks;
        k:ks i;
        rows:$[k in key tg; order tg k; `long$()];
        if[count rows;
            tt:(tape`time) rows;
            size:`float$(tape`size) rows;
            running:0f,sums size;
            before_tape[rows]:running[til count rows];
            qi:qg k;
            / a null time sits before nothing: bin of a null is -1, which read as the volume 0 of the first bucket
            before_query[qi]:?[null q_time qi;0n;running (tt bin (q_time qi)-1)+1]];
        i+:1];
    (before_tape;before_query)};

/ The volume-bucketed VWAP: the tape's trades of the instrument are cut into buckets of `bucket` traded size (the
/ first bucket is the first `bucket` of volume of the window, the next the following, ...), and a trade is judged
/ against the VWAP of the bucket its volume-time falls in, the bucket holding the size traded before it. Time is
/ volume time, so a quiet hour and a busy minute weigh the same. A trade at the very end of the tape sits in a bucket
/ that is still partial, and its VWAP is that of what has traded - when the tape's volume ends exactly on a boundary,
/ the last bucket that has prints.
/ @param t the trades judged
/ @param m the market: needs trades (time sym price size)
/ @param p bucket (the traded size per bucket; required, positive)
/ @return the VWAP of the trade's bucket per trade, null where the instrument has no tape
/ @throws error when bucket is null or not positive, or for a bad t, m or param
/ @eg .qf.exec.bench_bucket_vwap[([] time:enlist 2026.09.17D10:00:03.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1f; side:enlist 1);enlist[`trades]!enlist ([] time:2026.09.17D10:00:00.000000000+1000000000*til 4; sym:4#`EURUSD; price:1.0 2.0 3.0 4.0; size:4#1f);enlist[`bucket]!enlist 2f]  -> ,3.5
.qf.exec.bench_bucket_vwap:{[t;m;p]
    q:.qf.exec.bench_params[`bucket_vwap;t;m;p];
    bucket:.qf.util.param_positive[`bench;`bucket_vwap;q;`bucket];
    tape:.qf.exec.bench_input[m;`trades];
    if[0=count tape; :.qf.exec.bench_finish[`bucket_vwap;t;.qf.exec.bench_null t]];
    clock:.qf.exec.bench_volume_clock[tape;t`sym;t`time];
    tape_bucket:.qf.mkt.complete_buckets[clock 0;bucket];
    t_bucket:.qf.mkt.complete_buckets[clock 1;bucket];
    tape_key:.qf.exec.bench_group_key (tape`sym;tape_bucket);
    t_key:.qf.exec.bench_group_key (t`sym;t_bucket);
    v:.qf.exec.bench_group_vwap[tape_key;tape;t_key];
    / A trade after a tape whose volume ends on a bucket boundary, or inside a print larger than a bucket, falls
    / in a bucket with no prints yet: the last bucket that has any is then the one it is judged against.
    / Only a usable print (bench_group_vwap's rule: a price and a positive size) makes a bucket one that has prints.
    px:`float$tape`price;
    sz:`float$tape`size;
    has_print:(px>0f) and (not null sz) and sz>0f;
    last_bucket:0!select last_bucket:max tape_bucket by sym from ([] sym:tape`sym; tape_bucket:tape_bucket) where has_print;
    cap:.qf.exec.bench_lookup[last_bucket`sym;last_bucket`last_bucket;t`sym];
    fallback:?[null cap;t_bucket;t_bucket&cap];
    earlier:.qf.exec.bench_group_vwap[tape_key;tape;.qf.exec.bench_group_key (t`sym;fallback)];
    v:?[null v;earlier;v];
    .qf.exec.bench_finish[`bucket_vwap;t;?[null clock 1;0n;v]]};

/ The price of the instrument at the fixing of the trade's day: the latest mid (source mid) or trade price (source
/ trade) at or before the fixing instant, no older than max_age, so a fix with no data behind it is null. The fixing
/ is a time of day on the clock of fixing_tz, read on the trade's calendar date there; a close is the fixing at the
/ session's end. The London 4pm fix is fixing 0D16:00 with fixing_tz Europe/London: 16:00 UTC in winter and 15:00 UTC in
/ summer, where a UTC time of day was an hour off for half the year (#3430). A hindsight benchmark when the fix is after
/ the trade.
/ @param t the trades judged
/ @param m the market: needs book (time sym mid) for source mid, trades (time sym price) for source trade
/ @param p fixing (the time of day, a timespan from midnight, e.g. 0D16:00; required); fixing_tz (the zone the fixing is read in: UTC, Europe/London or America/New_York, default UTC); source (mid or trade, default mid); max_age (default 5 seconds)
/ @return the price at the fixing per trade, null where there was nothing fresh to read
/ @throws error when fixing is not a time of day, fixing_tz is not a known zone or a trade predates its daylight rule, source is not mid or trade, or for a bad t, m or param
/ @eg .qf.exec.bench_fixing[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);enlist[`book]!enlist ([] time:enlist 2026.09.17D15:59:58.000000000; sym:enlist `EURUSD; mid:enlist 1.1050);enlist[`fixing]!enlist 0D16:00]  -> ,1.105
.qf.exec.bench_fixing:{[t;m;p]
    q:.qf.exec.bench_params[`fixing;t;m;p];
    fixing:q`fixing;
    if[not $[-16h=type fixing; (fixing>=0D) and fixing<1D; 0b]; '"bench_fixing: param fixing must be a time of day, a timespan from midnight such as 0D16:00 (a null is refused)"];
    source:.qf.util.param_choice[`bench;`fixing;q;`source;`mid`trade];
    .qf.util.param_span[`bench;`fixing;q;`max_age];
    tz:.qf.exec.bench_zone_param[`fixing;q;`fixing_tz];
    instants:.qf.exec.bench_zone_utc["bench_fixing";tz;(`timestamp$`date$.qf.exec.bench_zone_local["bench_fixing";tz;t`time])+fixing];
    found:$[source=`mid;
        (.qf.exec.bench_asof[t;.qf.exec.bench_input[m;`book];enlist `sym;instants;enlist `mid;q`max_age])`mid;
        (.qf.exec.bench_asof[t;.qf.exec.bench_trade_prints .qf.exec.bench_input[m;`trades];enlist `sym;instants;enlist `price;q`max_age])`price];
    / a zero or negative price is no price: null, as mid_at_trade (#3538)
    .qf.exec.bench_finish[`fixing;t;?[found>0f;found;0n]]};

/ The first value of a reference table at or after each target instant, per instrument, when it comes within late_limit
/ of the open of the session it falls in - an opening price is the first print of a session, and a print an hour late
/ is not the open. The session is the first print's own, not the target's: a session with no print at all (a weekend
/ for a currency) is passed over to the next one that traded, where reading the target's session made every Friday's
/ next open null (#3200).
/ @param t the trades, holding sym
/ @param refs the reference rows: time, sym and the value column
/ @param value_col the column to read
/ @param targets the instant to read from, one per trade
/ @param start the session start and its zone (bench_session_start)
/ @param late_limit how late after its session's open the first row may be
/ @return a float vector aligned to t, null where there is none in time
/ @private
.qf.exec.bench_first_after:{[t;refs;value_col;targets;start;late_limit]
    out:(count t)#0n;
    if[(0=count t) or 0=count refs; :out];
    / a zero or negative price is no price (mid_at_trade nulls it, #3538), so such a row is no first print
    refs:refs where (not null refs`time) and 0f<`float$refs value_col;
    refs:`time xasc refs;
    groups:distinct t`sym;
    i:0;
    do[count groups;
        k:groups i;
        rows:where (refs`sym)=k;
        if[count rows;
            tt:(refs`time) rows;
            vv:`float$(refs value_col) rows;
            qi:where (t`sym)=k;
            target:targets qi;
            first_at:(tt bin target-1)+1;
            idx:first_at&(count tt)-1;
            late:(tt idx)-.qf.exec.bench_zoned_open[.qf.exec.bench_zoned_session[tt idx;start];start];
            ok:((first_at<count tt) and not null target) and late<=late_limit;
            out[qi]:?[ok;vv idx;0n]];
        i+:1];
    out};

/ The next open: the first price of the next session AFTER the one the trade sits in that traded - the first mid (source
/ mid) or trade (source trade) at or after the next session's start, if it comes within open_within of the open of the
/ session it falls in. A session with no data (a weekend) is passed over, so a Friday's next open is Monday's. A
/ hindsight benchmark.
/ @param t the trades judged
/ @param m the market: needs book (time sym mid) for source mid, trades (time sym price) for source trade
/ @param p session_start (the time of day a session starts at, default 0D); session_tz (the zone session_start is read in, as session_vwap's, default UTC); source (trade or mid, default trade); open_within (how late the first price may be and still be the open, default 5 minutes)
/ @return the next open per trade, null where the next session has not opened in the data
/ @throws error when source is not trade or mid, or for a bad t, m or param
/ @eg .qf.exec.bench_next_open[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);enlist[`trades]!enlist ([] time:2026.09.18D00:00:30.000000000 2026.09.18D00:01:00.000000000; sym:2#`EURUSD; price:1.1010 1.1020);::]  -> ,1.101
.qf.exec.bench_next_open:{[t;m;p]
    q:.qf.exec.bench_params[`next_open;t;m;p];
    start:.qf.exec.bench_session_start[`next_open;q];
    source:.qf.util.param_choice[`bench;`next_open;q;`source;`mid`trade];
    late_limit:.qf.util.param_span[`bench;`next_open;q;`open_within];
    opens:.qf.exec.bench_zoned_open[1+.qf.exec.bench_zoned_session[t`time;start];start];
    found:$[source=`mid;
        .qf.exec.bench_first_after[t;.qf.exec.bench_input[m;`book];`mid;opens;start;late_limit];
        .qf.exec.bench_first_after[t;.qf.exec.bench_trade_prints .qf.exec.bench_input[m;`trades];`price;opens;start;late_limit]];
    .qf.exec.bench_finish[`next_open;t;found]};

\d .

/ The registry rows of the price benchmarks read off the tape and the book.

.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`prev_trade;`market;`trades.time`trades.sym`trades.venue`trades.price;`max_age`same_venue!(.qf.mkt.reference_max_age;0b);`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`mid_at_trade;`market;`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`session_vwap;`market;`trades.time`trades.sym`trades.price`trades.size;`session_start`session_tz`causal!(0D;`UTC;0b);`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`bucket_vwap;`market;`trades.time`trades.sym`trades.price`trades.size;enlist[`bucket]!enlist 0n;`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`fixing;`market;`book.time`book.sym`book.mid`trades.time`trades.sym`trades.price;`fixing`fixing_tz`source`max_age!(0Nn;`UTC;`mid;.qf.mkt.reference_max_age);`price;`price);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`next_open;`market;`book.time`book.sym`book.mid`trades.time`trades.sym`trades.price;`session_start`session_tz`source`open_within!(0D;`UTC;`trade;0D00:05);`price;`price);
