/ crypto_trade_markout_outputs.q - the markout dataset of PUBLIC crypto trades: its scoring and the
/ predicates the live job and its bounded twin share (.qpipe.transform.crypto_trade_markout_outputs, #3013).
/ .
/ WHAT THIS IS. crypto_markout_outputs.q scores OUR fills. This file scores what the market printed:
/ every row of crypto_public_trades, at every horizon of the SAME spec (crypto_markout_outputs.job_spec -
/ one grid, one policy, one configuration snapshot), against the same market_data, through the same
/ core and the same crypto domain. A public trade is reshaped into the executions the core takes
/ (as_executions) and nothing else about the calculation is restated here, so a number from this
/ dataset and one from crypto_markout differ by their inputs and by nothing in how they are computed.
/ .
/ WHAT DIFFERS FROM A FILL, each choice and why:
/   side       the AGGRESSOR: +1 a buy lifted the offer and was marked as a buy, -1 a sell hit the bid. Positive
/              markout_bps then means the market moved the way the aggressor leaned, which is what flow
/              segmentation reads
/   fee        none: a public trade carries no fee of ours, so fee_quote and fee_bps are 0 and the net
/              figure equals the gross one
/   clock      `venue always: only a trade carrying the venue's own source_time is scored (see keep). A trade
/              without one would be on the receipt clock and, against venue books, only ever a clock_mismatch
/              row; it stays in crypto_public_trades and out of this dataset
/   side 0     the venue did not report the aggressor. The trade is NOT given a direction. Its rows exist -
/              one per horizon and component, like any trade's, so a count of trades is a count of
/              trades - but carry side 0 and null move, amounts and bps. A row the core priced takes status
/              `unknown_side; one it could not price keeps the core's status (`unavailable, `clock_mismatch),
/              which says the reference is missing, not just the sign (#3147). The references stay: the mid at
/              the trade and at each horizon is true whatever the aggressor was
/   redelivery a trade delivered more than once - with and without an aggressor among them - is scored as its LAST
/              delivery, as the core scores a redelivered fill: one identity (venue; sym; trade_id) is one set of rows,
/              never a signed and an unsigned set that contradict each other under one key (#3147)
/ .
/ THE ID. A public trade's id is a string (#3010) and so is the output's fill_id: the core takes the
/ executions' fill_id as it comes and nothing here converts it.
/ .
/ The live job (src/etl/streaming/crypto_trade_markout.q) and the twin
/ (src/etl/workers/hdb_crypto_trade_markout_backfill.q) both apply the transform declared here, so a live row
/ and a refilled one are produced by the same call.

\d .

/ The crypto_public_trades columns scoring reads.
.qpipe.transform.crypto_trade_markout_outputs.trades_in:.qetl.plant.columns[`crypto_public_trades;`source_time`venue`sym`side`price`size`trade_id]

/ The live output: the plant table, without `time`.
.qpipe.transform.crypto_trade_markout_outputs.out:.qetl.plant.published `crypto_trade_markout

/ The status of a row whose trade has no aggressor to sign it with.
.qpipe.transform.crypto_trade_markout_outputs.unknown_status:`unknown_side

/ Public trades as the executions the core scores: the id, no fee, the venue clock, and a side of +1 or -1
/ - an unknown aggressor is given +1 HERE ONLY so the core prices its references; rows() blanks every
/ figure that sign touched, and keeps the trade apart from the signed ones.
/ @param trades crypto_public_trades rows, as trades_in
/ @return executions rows: source_time, venue, sym, side, size, price, fee, fee_ccy, fill_id, clock
/ @eg count .qpipe.transform.crypto_trade_markout_outputs.as_executions 0#.qpipe.transform.crypto_trade_markout_outputs.trades_in  ->  0
.qpipe.transform.crypto_trade_markout_outputs.as_executions:{[trades]
    select source_time, venue, sym, side:1-(2*side=-1), size, price, fee:0f, fee_ccy:`, fill_id:trade_id, clock:`venue from trades}

/ What the horizon kind keeps of a batch of either table: trades the core can score - on a venue clock and a
/ priced pair - and the books crypto_markout keeps (the books of the pairs it prices from). Trades and books
/ are told apart by `trade_id`.
/ @param x a batch of crypto_public_trades or of market_data
/ @return a boolean per row
/ @eg .qpipe.transform.crypto_trade_markout_outputs.keep[([] sym:enlist `$"BTC-USDT"; source:enlist `a)]  ->  ,1b
.qpipe.transform.crypto_trade_markout_outputs.keep:{[x]
    if[`trade_id in cols x;
        :(not null x`source_time) and .qpipe.transform.crypto_markout_outputs.keep .qpipe.transform.crypto_trade_markout_outputs.as_executions x];
    .qpipe.transform.crypto_markout_outputs.keep x}

/ Each pending trade's legs: the reference keys readiness waits on.
/ @param pending the pending crypto_public_trades
/ @return a list of symbol lists
/ @eg .qpipe.transform.crypto_trade_markout_outputs.legs[.qpipe.transform.crypto_trade_markout_outputs.sample_trades[]]  ->  2#enlist enlist `$"BTC-USDT"
.qpipe.transform.crypto_trade_markout_outputs.legs:{[pending]
    .qpipe.transform.crypto_markout_outputs.legs .qpipe.transform.crypto_trade_markout_outputs.as_executions pending}

/ Private: some trades scored through the crypto core.
/ @private
.qpipe.transform.crypto_trade_markout_outputs.scored:{[trades;md]
    .qpipe.transform.crypto_markout.score[.qpipe.transform.crypto_markout_outputs.job_spec;.qpipe.transform.crypto_trade_markout_outputs.as_executions trades;md]}

/ Private: scored rows of trades with no aggressor, stripped of everything the sign decided. A row the core could not
/ price keeps its status: `unknown_side would read as priced but unsigned (#3147).
/ @private
.qpipe.transform.crypto_trade_markout_outputs.unsigned:{[r]
    if[0=count r; :r];
    update side:0, move:0n, quote_amount:0n, report_amount:0n, markout_bps:0n, markout_net_bps:0n, markout_mid:0n, markout_spread:0n, markout_vol:0n,
        measure_status:?[measure_status=`ok;.qpipe.transform.crypto_trade_markout_outputs.unknown_status;measure_status],
        status:?[status=`ok;.qpipe.transform.crypto_trade_markout_outputs.unknown_status;status] from r}

/ The plant table's rows for some public trades and the books around them: the core's rows and the crypto
/ measures, with the core's own `time`. Trades of another market's venue are not scored.
/ @param trades crypto_public_trades, as trades_in
/ @param md market_data, as crypto_markout_outputs.market_data_in
/ @return crypto_trade_markout's rows, `time` first: the signed trades', then the unsigned trades'
/ @eg count .qpipe.transform.crypto_trade_markout_outputs.rows[0#.qpipe.transform.crypto_trade_markout_outputs.trades_in;0#.qpipe.transform.crypto_markout_outputs.market_data_in]  ->  0
.qpipe.transform.crypto_trade_markout_outputs.rows:{[trades;md]
    trades:select from trades where .qetl.venue.in_market[`crypto;venue];
    / a string, never a symbol: every public trade's id interned into the symbol table for good (#3263, #3016)
    ident:{[v;s;i] (string v),'"|",'(string s),'"|",'i};
    / a redelivered identity (venue; sym; trade_id) - a venue numbers its trades per symbol (#3149) - is its last
    / delivery, whether or not that one carries the aggressor (#3147)
    if[count trades; trades:trades asc last each value group ident[trades`venue;trades`sym;trades`trade_id]];
    / as_executions maps side 0 to +1, so signed and unsigned trades go through the core in ONE run (#3102), and the
    / unsigned trades' rows are then stripped of the sign
    r:.qpipe.transform.crypto_trade_markout_outputs.scored[trades;md];
    u:(ident[r`venue;r`sym;r`fill_id]) in ident[trades`venue;trades`sym;trades`trade_id] where not (trades`side) in 1 -1;
    (cols .qetl.plant.shape `crypto_trade_markout)#(r where not u),.qpipe.transform.crypto_trade_markout_outputs.unsigned r where u}

/ The live job's scoring: the rows without `time`, which the plant stamps on publication.
/ @param trades crypto_public_trades, as trades_in
/ @param md market_data, as crypto_markout_outputs.market_data_in
/ @return the live output's rows
/ @eg count .qpipe.transform.crypto_trade_markout_outputs.live[0#.qpipe.transform.crypto_trade_markout_outputs.trades_in;0#.qpipe.transform.crypto_markout_outputs.market_data_in]  ->  0
.qpipe.transform.crypto_trade_markout_outputs.live:{[trades;md]
    (cols .qpipe.transform.crypto_trade_markout_outputs.out)#.qpipe.transform.crypto_trade_markout_outputs.rows[trades;md]}

/ ------------------------------------------------ THE EXAMPLES' INPUTS AND ROWS
/ .
/ Worked by hand; none is read back from the function it checks. The books are crypto_markout's own.

/ Two BTC-USDT trades at 10:00:00 on venue a: t1 a buy of 0.25 at 62000, t2 of 0.1 at 62000 whose aggressor the
/ venue did not report.
/ @private
.qpipe.transform.crypto_trade_markout_outputs.sample_trades:{[]
    ([] source_time:2#2026.09.17D10:00:00; venue:2#`a; sym:2#`$"BTC-USDT"; side:1 0;
        price:2#62000f; size:0.25 0.1; trade_id:("t1";"t2"))}

/ Their rows: t1's total and execution components at each horizon (crypto_markout's sample, without the fee), then t2's
/ with no sign: the same references, a side of 0, and nothing the sign would have decided.
/ @private
.qpipe.transform.crypto_trade_markout_outputs.sample_rows:{[]
    h:0D00:00:01 0D00:00:01 0D00:00:10 0D00:00:10;
    k:`total`execution`total`execution;
    mv:6 6 15 6f;
    n:4;
    base:([] time:n#2026.09.17D10:00:10; source_time:n#2026.09.17D10:00:00; clock:n#`venue; venue:n#`a;
        sym:n#`$"BTC-USDT"; horizon:h; kind:k; step:n#0; price:n#62000f; quote_ccy:n#`USDT; ref_t0:n#62006f;
        ref_t1:62006 62006 62015 62015f; rate:n#1f; rate_source:n#`fixed; rate_sym:n#`; rate_time:n#0Np;
        config_id:n#.qpipe.transform.crypto_markout_outputs.config_id; crossed_ref:n#0b; fee_quote:n#0f; fee_bps:n#0f);
    t1:update fill_id:n#enlist "t1", side:n#1, size:n#0.25, move:mv, quote_amount:0.25*mv, report_amount:0.25*mv, status:n#`ok, markout_mid:0 0 9 9f, markout_spread:3 3 7.5 7.5, markout_vol:n#0n, measure_status:n#`ok,
        markout_bps:10000*mv%62000, markout_net_bps:(10000*6%62000;0n;10000*15%62000;0n) from base;
    t2:update fill_id:n#enlist "t2", side:n#0, size:n#0.1, move:n#0n, quote_amount:n#0n, report_amount:n#0n, status:n#`unknown_side, markout_mid:n#0n, markout_spread:n#0n, markout_vol:n#0n, measure_status:n#`unknown_side,
        markout_bps:n#0n, markout_net_bps:n#0n from base;
    (cols .qetl.plant.shape `crypto_trade_markout)#t1,t2}

\d .

/ ------------------------------------------------------------- THE EXAMPLES
/ .
/ t1 is a buy of 0.25 BTC at 62000 against crypto_markout_outputs' two venues (see its worked example): the mid across
/ venues at the trade is 62006, at +1s the same, at +10s 62015 (only a's book is young enough). The moves are 6 and 15 on
/ the total and 6 on the execution component; markout_bps is 10000*move%62000, and with no fee the net figure on the
/ total row is the gross one (the execution rows carry none). Money: USDT is declared worth 1 USD, so the
/ amounts are size*move. t2 is the same trade with no aggressor: its rows' side, move, amounts and bps are 0 and
/ null, its status `unknown_side, and the references are t1's.
.qetl.transform.define[`crypto_trade_markout_score;`inputs`output`fn`examples!(
    `crypto_public_trades`market_data!(.qpipe.transform.crypto_trade_markout_outputs.trades_in;.qpipe.transform.crypto_markout_outputs.market_data_in);
    .qpipe.transform.crypto_trade_markout_outputs.out;
    .qpipe.transform.crypto_trade_markout_outputs.live;
    enlist `inputs`expected!(
        `crypto_public_trades`market_data!(.qpipe.transform.crypto_trade_markout_outputs.sample_trades[];.qpipe.transform.crypto_markout_outputs.sample_books[]);
        delete time from .qpipe.transform.crypto_trade_markout_outputs.sample_rows[]))];
