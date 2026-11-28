/ crypto_mock.q - a stand-in for cryptorust, publishing what its two kdb
/ recorders publish (.qpipe.job.crypto_mock).
/ .
/ WHY. The stack declares crypto_book and crypto_trades, and cryptorust's
/ kdb-market-data-recorder and kdb-fills-recorder fill them - but only when
/ cryptorust is running, with an OMS attached, against a live venue. Without
/ all three the tables stay empty, and an empty table cannot say whether the
/ wiring is wrong or the publisher is idle. This job makes the crypto half of
/ the stack demonstrable with nothing but q, the way fx_feed and
/ fx_trades_feed already make the FX half demonstrable.
/ .
/ WHAT IT MIMICS, and how closely. The wire shape is the recorder's row for
/ row - see build_real_upd_message in cryptorust's
/ src/bin/kdb_fills_recorder.rs: one message per fill, every column a
/ ONE-ELEMENT typed vector, side as a signed long, fee in the quote
/ currency, a unique exchange_fill_id, the venue's fill time as source_time
/ right after the `time` the plant stamps (and the mock never sends).
/ The fill model is that repository's QuoteFillSimulator
/ (src/components/fill/fill_simulator.rs): the maker's bid and ask each fill
/ with a probability, positive toxicity lifts the ask side and negative hits
/ the bid, and a fill takes a Beta-distributed fraction of the quoted size,
/ capped. Per-venue fill hazards and maker fees are the values in that
/ repository's config/default.yaml.
/ .
/ PUBLIC TRADES (#3013). It also prints the market's own flow onto crypto_public_trades, as
/ cryptorust's kdb-market-data-recorder does when its `trades_table` names that table: per tick, per
/ market, a trade or none, an aggressor of +1 (buy, at the ask), -1 (sell, at the bid) or - one in ten -
/ 0, an aggressor the venue did not report, priced at the mid, because a trade with no direction has no
/ side of the spread to be at. They are independent of the fills above: public flow is everyone's, a fill is ours.
/ .
/ WHAT IT DOES NOT EMIT. crypto_sim_fills. That table is the paper
/ strategy's own artifact - fills against a probabilistic model, carrying no
/ venue and no exchange id - and a position engine must never consume it.
/ tests/q/test_stack_tables.q already refuses to let the two fill tables
/ collapse into one; this file does not publish the one that would tempt it.
/ .
/ It is a SIMULATION, and crude where cruder is clearer: a symmetric random
/ walk for each sym's mid, a fixed ladder, a toxicity that drifts rather than
/ being derived from flow. Nothing here is a market model.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at a tickerplant
/ (the runner) or at a recorder (a test).
.qpipe.job.crypto_mock.publish:.qetl.job.stream.unwired `crypto_mock;

/ --------------------------------------------------------------- MARKET

/ The venues this mock trades on, and each one's maker fee in basis points
/ and fill hazard at the touch in fills per second - cryptorust's own
/ config/default.yaml values for venue_fees_bps and base_hazard_per_s.
.qpipe.job.crypto_mock.venues:`binance_spot`bybit_spot
.qpipe.job.crypto_mock.maker_fee_bps:10 8f
.qpipe.job.crypto_mock.hazard_per_s:1.5 1.5

/ The symbols, spelled the way cryptorust spells them - BASE-QUOTE with a
/ hyphen, not the FX-style EURUSD. The quote currency after the hyphen is
/ what a fee is charged in.
.qpipe.job.crypto_mock.syms:`$("BTC-USDT";"ETH-USDT";"BTC-USDC")

/ Starting mid per symbol, in syms order.
.qpipe.job.crypto_mock.mid0:62000 2450 61990f

/ The size the maker quotes at, in base units, per symbol - half a bitcoin,
/ five ether. Float, matching the schema.
.qpipe.job.crypto_mock.quote_size:0.5 5 0.5

/ Half the spread the maker quotes, as a fraction of mid: one basis point.
.qpipe.job.crypto_mock.half_spread:0.0001

/ Ladder depth and the spacing between levels, as a fraction of mid.
.qpipe.job.crypto_mock.n_levels:3
.qpipe.job.crypto_mock.level_step:0.0001

/ How often the maker is actually at the touch. A market maker is outquoted
/ more often than not, and a mock that filled every tick on every side
/ would flood the position table with a row per fill faster than anyone
/ could read it.
.qpipe.job.crypto_mock.quote_share:0.3

/ Beta parameters for the fraction of a quote that fills, and the cap on
/ it. Symmetric around a half: a partial fill is the ordinary case.
.qpipe.job.crypto_mock.fill_alpha:2
.qpipe.job.crypto_mock.fill_beta:2
.qpipe.job.crypto_mock.max_fill_fraction:0.8

/ How strongly toxicity skews the two sides' fill probabilities -
/ QuoteFillSimulator's toxicity_factor.
.qpipe.job.crypto_mock.toxicity_factor:0.5

/ ---------------------------------------------------------------- STATE

/ The one walked mid per sym, shared by every venue (#2562). Each venue
/ walking its own drifted them hundreds of bps apart within minutes, and
/ last_value then published a crossed BTC-USDC reference - bid on one venue
/ above ask on the other - that crypto_markout scored fills against.
.qpipe.job.crypto_mock.sym_mid:.qpipe.job.crypto_mock.mid0

/ How far a venue's mid may sit from the shared one, as a fraction of mid: a
/ quarter of half_spread, so two venues' mids are never more than half a
/ half-spread apart and their books never cross each other.
.qpipe.job.crypto_mock.venue_jitter:0.25*.qpipe.job.crypto_mock.half_spread

/ The current mid per (venue; sym): the shared sym mid, jittered per venue
/ every tick. One row per pair of them.
.qpipe.job.crypto_mock.n_market:(count .qpipe.job.crypto_mock.venues)*count .qpipe.job.crypto_mock.syms
.qpipe.job.crypto_mock.market:([] venue:raze (count .qpipe.job.crypto_mock.syms)#/:.qpipe.job.crypto_mock.venues; sym:.qpipe.job.crypto_mock.n_market#.qpipe.job.crypto_mock.syms; mid:.qpipe.job.crypto_mock.n_market#.qpipe.job.crypto_mock.mid0; toxicity:.qpipe.job.crypto_mock.n_market#0f)

/ The last fill id issued, per venue - monotonic within a process.
/ .
/ Fill ids are `<venue>-<run>-<n>` (#2566), as fx_trades_feed's are (#1080):
/ the run is this process's start, so a restarted mock - counters back at
/ zero - cannot reissue an id crypto_markout still remembers as scored or
/ pending, or one the HDB already holds.
.qpipe.job.crypto_mock.run_id:`long$.z.p
.qpipe.job.crypto_mock.last_id:.qpipe.job.crypto_mock.venues!(count .qpipe.job.crypto_mock.venues)#0

/ The last public trade id issued, per venue, and the share of a tick's markets that print a public trade,
/ the share of those with no aggressor, the aggressor draw above which a trade is a buy, and the size of a
/ print as a fraction of the quote size (scaled by a draw, so prints differ).
.qpipe.job.crypto_mock.last_trade_id:.qpipe.job.crypto_mock.venues!(count .qpipe.job.crypto_mock.venues)#0
.qpipe.job.crypto_mock.trade_share:0.6
.qpipe.job.crypto_mock.unknown_share:0.1
.qpipe.job.crypto_mock.buy_above:0.55
.qpipe.job.crypto_mock.print_fraction:0.1

/ ----------------------------------------------------------- FILL MODEL

/ A Beta(a;b) draw for integer a and b, with no special function: the a-th
/ smallest of a+b-1 uniforms IS Beta(a;b). Two lines, and exact.
/ @param a the first shape parameter, a positive integer
/ @param b the second, likewise
/ @return one draw in [0;1]
/ @eg (.qpipe.job.crypto_mock.beta_draw[2;2]) within 0 1f -> 1b
.qpipe.job.crypto_mock.beta_draw:{[a;b] (asc (a+b-1)?1f) a-1}

/ A hazard rate over a horizon, as a probability: 1-exp(-hazard*horizon),
/ which is what "expected fills per second at the touch" means once the
/ question is "did it fill this tick".
/ @param hazard fills per second
/ @param horizon seconds
/ @return the probability of at least one fill
/ @eg .qpipe.job.crypto_mock.hazard_to_prob[0;1] -> 0f
.qpipe.job.crypto_mock.hazard_to_prob:{[hazard;horizon] 1-(exp neg hazard*horizon)}

/ The two sides' fill probabilities under a given toxicity - the exact
/ skew QuoteFillSimulator applies: positive toxicity is buy-heavy flow,
/ which lifts the ASK more; negative is sell-heavy and hits the BID.
/ @param p the unskewed probability
/ @param tox flow toxicity in [-1;1]
/ @return (bid probability; ask probability), each clipped to [0;1]
/ @eg .qpipe.job.crypto_mock.skewed[0.5;0f] -> 0.5 0.5
.qpipe.job.crypto_mock.skewed:{[p;tox]
    f:.qpipe.job.crypto_mock.toxicity_factor;
    1&0|(p*(1+(f*0|neg tox)); p*(1+(f*0|tox)))}

/ Each market row's mid this tick: its sym's shared mid, moved by at most
/ venue_jitter either way.
/ @param mkt the market table
/ @param mids the shared mid per sym, in syms order
/ @return one mid per market row
/ @eg count .qpipe.job.crypto_mock.venue_mids[.qpipe.job.crypto_mock.market;.qpipe.job.crypto_mock.mid0] -> 6
.qpipe.job.crypto_mock.venue_mids:{[mkt;mids]
    m:mids .qpipe.job.crypto_mock.syms?mkt`sym;
    m*(1+(.qpipe.job.crypto_mock.venue_jitter*(-1+(2*(count m)?1f))))}

/ Walk one mid: the same symmetric random walk .qf.demo uses for FX, +/-5bp.
/ @param m the current mid
/ @return the next
.qpipe.job.crypto_mock.walk:{[m] .qf.demo.drift_one m}

/ Drift one toxicity reading: pulled back toward zero and nudged, so it
/ wanders in [-1;1] and changes sign every so often rather than sitting on
/ one side. A stand-in for the flow-derived figure cryptorust computes.
/ @param toxicity the current toxicity
/ @return the next, clipped to [-1;1]
/ @eg (.qpipe.job.crypto_mock.drift_toxicity 0f) within -1 1f -> 1b
.qpipe.job.crypto_mock.drift_toxicity:{[toxicity] 1&-1|(0.9*toxicity)+(0.1*(-1+(2*rand 1f)))}

/ ------------------------------------------------------------ THE BOOK

/ One tick's crypto_book rows from the current market: a ladder each side,
/ level-0-first, the shape .qf.mkt and the frontend consume.
/ .
/ Takes the market as an argument and returns rows, so a tick's shape is
/ checkable with no tickerplant. Every column is a vector as long as the
/ market has rows; the four ladder columns are lists of vectors.
/ `source_time` is .z.p, one instant for the whole tick: the mock has no
/ venue to be stamped by, and a healthy live feed is one where the venue's
/ stamp and the plant's are milliseconds apart. It is emitted rather than
/ left out because .u.upd takes columns POSITIONALLY - a publisher one column
/ short of its plant table misaligns every column after the gap, silently,
/ and no contract test covers a feed.
/ @param mkt the market table
/ @return the rows: source_time, venue, sym, bid_prices, bid_sizes, ask_prices, ask_sizes
/ @eg count first .qpipe.job.crypto_mock.book_rows[.qpipe.job.crypto_mock.market] 3 -> 3
.qpipe.job.crypto_mock.book_rows:{[mkt]
    n:.qpipe.job.crypto_mock.n_levels;
    unit:.qpipe.job.crypto_mock.quote_size .qpipe.job.crypto_mock.syms?mkt`sym;
    step:.qpipe.job.crypto_mock.level_step*mkt`mid;
    (count[mkt]#.z.p; mkt`venue; mkt`sym;
        .qf.demo.levels_one[;;-1;n] .' flip (mkt`mid;step);
        {[u;n] u*(1+til n)}[;n] each unit;
        .qf.demo.levels_one[;;1;n] .' flip (mkt`mid;step);
        {[u;n] u*(1+til n)}[;n] each unit)}

/ ------------------------------------------------------------ THE FILLS

/ The maker's quote for one market row, as (bid; ask) prices.
/ @param mid the mid
/ @return (bid; ask)
/ @eg .qpipe.job.crypto_mock.touch 10000f -> 9999 10001f
.qpipe.job.crypto_mock.touch:{[mid] mid*(1-.qpipe.job.crypto_mock.half_spread;1+.qpipe.job.crypto_mock.half_spread)}

/ The quote currency of a symbol: what comes after the hyphen.
/ @param s a symbol like `$"BTC-USDT"
/ @return `USDT
/ @eg .qpipe.job.crypto_mock.quote_ccy `$"BTC-USDT" -> `USDT
.qpipe.job.crypto_mock.quote_ccy:{[s] `$last "-" vs string s}

/ One fill's rows, in the recorder's exact wire shape.
/ .
/ Every column is a ONE-ELEMENT VECTOR, never a bare atom - the same shape
/ build_real_upd_message sends, and the shape a tickerplant needs to take a
/ row count from. Fee is size*price*bps, in the quote currency, because
/ that is what a spot venue charges a maker. source_time is .z.p, the venue's
/ stamp as the mock has it (see book_rows): the real recorder sends the venue's
/ own fill time (cryptorust#1062), so the fill is on the venue clock like the book.
/ @param venue the venue
/ @param s the symbol
/ @param side 1 for a buy (the bid filled), -1 for a sell (the ask filled)
/ @param price the fill price
/ @param size the filled size, base units
/ @param id the exchange fill id
/ @return the rows: source_time, sym, venue, side, trade_price, size, fee, fee_currency, exchange_fill_id
/ @eg count .qpipe.job.crypto_mock.fill_rows[`binance_spot;`$"BTC-USDT";1;62000f;0.25;`x] -> 9
.qpipe.job.crypto_mock.fill_rows:{[venue;s;side;price;size;id]
    bps:.qpipe.job.crypto_mock.maker_fee_bps .qpipe.job.crypto_mock.venues?venue;
    (enlist .z.p; enlist s; enlist venue; enlist side; enlist price; enlist size;
        enlist size*price*bps%10000; enlist .qpipe.job.crypto_mock.quote_ccy s; enlist id)}

/ Decide the fills for one market row this tick, given the draws.
/ .
/ The draws are ARGUMENTS - (at touch?; bid uniform; ask uniform; bid
/ fraction; ask fraction) - so this function is deterministic and its
/ decisions can be asserted; on_timer supplies the randomness. Returns a
/ list of (side; price; size) triples, empty when nothing filled.
/ @param row one market row: venue, sym, mid, toxicity
/ @param horizon the tick length in seconds
/ @param draws (at_touch; u_bid; u_ask; frac_bid; frac_ask)
/ @return zero, one or two (side; price; size) triples
/ @eg count .qpipe.job.crypto_mock.decide[first .qpipe.job.crypto_mock.market;1;(1b;0f;0f;0.5;0.5)] -> 2
.qpipe.job.crypto_mock.decide:{[row;horizon;draws]
    if[not draws 0; :()];
    h:.qpipe.job.crypto_mock.hazard_per_s .qpipe.job.crypto_mock.venues?row`venue;
    p:.qpipe.job.crypto_mock.skewed[.qpipe.job.crypto_mock.hazard_to_prob[h;horizon];row`toxicity];
    q:.qpipe.job.crypto_mock.quote_size .qpipe.job.crypto_mock.syms?row`sym;
    bidask:.qpipe.job.crypto_mock.touch[row`mid];
    cap:.qpipe.job.crypto_mock.max_fill_fraction;
    out:();
    if[(draws 1)<p 0; out,:enlist (1;bidask 0;q*cap&draws 3)];
    if[(draws 2)<p 1; out,:enlist (-1;bidask 1;q*cap&draws 4)];
    out}

/ Private: the draws for one market row.
/ @private
.qpipe.job.crypto_mock.draws:{[]
    (rand[1f]<.qpipe.job.crypto_mock.quote_share; rand 1f; rand 1f;
        .qpipe.job.crypto_mock.beta_draw[.qpipe.job.crypto_mock.fill_alpha;.qpipe.job.crypto_mock.fill_beta];
        .qpipe.job.crypto_mock.beta_draw[.qpipe.job.crypto_mock.fill_alpha;.qpipe.job.crypto_mock.fill_beta])}

/ Private: issue the next fill id for a venue - `<venue>-<run>-<n>`, unique
/ across runs the way an exchange's are unique within a venue.
/ @private
.qpipe.job.crypto_mock.next_id:{[venue]
    n:1+.qpipe.job.crypto_mock.last_id venue;
    .qpipe.job.crypto_mock.last_id[venue]:n;
    `$string[venue],"-",string[.qpipe.job.crypto_mock.run_id],"-",string n}

/ Private: publish every fill decided for one market row.
/ @private
.qpipe.job.crypto_mock.publish_fills:{[horizon;row]
    decided:.qpipe.job.crypto_mock.decide[row;horizon;.qpipe.job.crypto_mock.draws[]];
    {[row;f]
        .qpipe.job.crypto_mock.publish[`crypto_trades;
            .qpipe.job.crypto_mock.fill_rows[row`venue;row`sym;f 0;f 1;f 2;
                .qpipe.job.crypto_mock.next_id[row`venue]]]}[row] each decided;
    count decided}

/ Public trade ids are the venue's own text, `<venue>-t<run>-<n>`, unique across runs. A STRING (#3010).
/ @private
.qpipe.job.crypto_mock.next_trade_id:{[venue]
    n:1+.qpipe.job.crypto_mock.last_trade_id venue;
    .qpipe.job.crypto_mock.last_trade_id[venue]:n;
    string[venue],"-t",string[.qpipe.job.crypto_mock.run_id],"-",string n}

/ One tick's public trades from the market, given the draws: the shape cryptorust's recorder sends - one
/ message of vectors, a row per trade, no `time`.
/ .
/ The draws are ARGUMENTS so a tick's rows can be asserted: (does this market print; an aggressor draw;
/ a size draw), each one per market row. A draw below unknown_share is a trade with no aggressor (side 0, at
/ the mid); otherwise a draw above buy_above is a buy at the ask, else a sell at the bid.
/ @param mkt the market table
/ @param draws (prints; aggressor; size), each as long as mkt
/ @param ids one trade id string per printing market row, in order
/ @return the rows: source_time, venue, sym, side, price, size, trade_id - none when nothing printed
/ @eg count .qpipe.job.crypto_mock.trade_rows[.qpipe.job.crypto_mock.market;(6#1b;6#0.9;6#0.5);6#enlist "x"] -> 7
.qpipe.job.crypto_mock.trade_rows:{[mkt;draws;ids]
    m:mkt where draws 0;
    u:(draws 1) where draws 0;
    f:(draws 2) where draws 0;
    dir:-1+(2*u>=.qpipe.job.crypto_mock.buy_above);
    side:`long$(u>=.qpipe.job.crypto_mock.unknown_share)*dir;
    skew:side*.qpipe.job.crypto_mock.half_spread;
    px:(m`mid)*(1+skew);
    unit:.qpipe.job.crypto_mock.quote_size .qpipe.job.crypto_mock.syms?m`sym;
    sz:unit*.qpipe.job.crypto_mock.print_fraction*(0.5+f);
    (count[m]#.z.p; m`venue; m`sym; side; px; sz; ids)}

/ Print this tick's public trades onto crypto_public_trades, one message.
/ @private
.qpipe.job.crypto_mock.publish_trades:{[]
    n:count .qpipe.job.crypto_mock.market;
    prints:(n?1f)<.qpipe.job.crypto_mock.trade_share;
    if[not any prints; :0];
    ids:.qpipe.job.crypto_mock.next_trade_id each (.qpipe.job.crypto_mock.market`venue) where prints;
    .qpipe.job.crypto_mock.publish[`crypto_public_trades;.qpipe.job.crypto_mock.trade_rows[.qpipe.job.crypto_mock.market;(prints;n?1f;n?1f);ids]];
    count ids}

/ The timer period, written once: the declaration below uses it, and
/ tick_seconds is derived from it, so changing the period cannot leave the
/ fill hazards converted over a different horizon (which would silently change
/ the simulated fill rate).
.qpipe.job.crypto_mock.period:0D00:00:01.000

/ The tick length, in seconds - the horizon the fill hazards are converted over.
.qpipe.job.crypto_mock.tick_seconds:(`float$.qpipe.job.crypto_mock.period)%1e9

/ Walk the market, publish its book, then the fills against it.
/ .
/ The book goes out first: a fill at a price the book has not yet shown is
/ a fill nobody can explain from the tape.
.qpipe.job.crypto_mock.on_timer:{[]
    `.qpipe.job.crypto_mock.sym_mid set .qpipe.job.crypto_mock.walk each .qpipe.job.crypto_mock.sym_mid;
    `.qpipe.job.crypto_mock.market set update mid:.qpipe.job.crypto_mock.venue_mids[.qpipe.job.crypto_mock.market;.qpipe.job.crypto_mock.sym_mid],
        toxicity:.qpipe.job.crypto_mock.drift_toxicity each toxicity from .qpipe.job.crypto_mock.market;
    .qpipe.job.crypto_mock.publish[`crypto_book;.qpipe.job.crypto_mock.book_rows[.qpipe.job.crypto_mock.market]];
    .qpipe.job.crypto_mock.publish_fills[.qpipe.job.crypto_mock.tick_seconds] each .qpipe.job.crypto_mock.market;
    .qpipe.job.crypto_mock.publish_trades[];
    }

\d .

.qetl.job.stream.define[`crypto_mock;`procname`subscribe_to`outputs`period`on_timer`note`state`ephemeral!(
    `cryptomock1;
    `symbol$();
    `crypto_book`crypto_trades`crypto_public_trades;
    .qpipe.job.crypto_mock.period;
    .qpipe.job.crypto_mock.on_timer;
    "stands in for cryptorust's kdb recorders. startwithall:0: start it INSTEAD of them, never as well as - it publishes onto the same tables (crypto_book, crypto_trades and crypto_public_trades), and an invented ladder, fill or print must not interleave with a real one";
    `last_id`last_trade_id;
    "a demo feed's fill-id and trade-id counters: a restart counts from zero again under a new run_id, so no id is reissued")];
