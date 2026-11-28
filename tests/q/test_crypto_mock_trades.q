/ test_crypto_mock_trades.q - the public trades the crypto mock prints onto crypto_public_trades
/ (.qpipe.job.crypto_mock.trade_rows, #3013). The draws are arguments, so each expectation is worked by hand.

/ A six-row market: three syms on two venues, every mid at 10000 so a price is read off the half spread.
.qt.qpipe.job.crypto_mock.market:{[]
    ([] venue:6#`binance_spot`bybit_spot; sym:`$("BTC-USDT";"BTC-USDT";"ETH-USDT";"ETH-USDT";"BTC-USDC";"BTC-USDC");
        mid:6#10000f; toxicity:6#0f)}

.qt.qpipe.job.crypto_mock.test_a_trade_is_a_buy_at_the_ask_a_sell_at_the_bid_or_unsigned_at_the_mid:{[t]
    / draws: aggressor 0.05 is below unknown_share (0.1): no aggressor; 0.3 is below buy_above (0.55): a sell; 0.9 a buy
    r:.qpipe.job.crypto_mock.trade_rows[.qt.qpipe.job.crypto_mock.market[];(6#1b;0.05 0.3 0.9 0.3 0.9 0.05;6#0.5);("a1";"b1";"c1";"d1";"e1";"f1")];
    .qunit.assertEquals[r 3;0 -1 1 -1 1 0;"the aggressor as a signed long, never a direction guessed for a trade with none"];
    hs:.qpipe.job.crypto_mock.half_spread;
    .qt.support.assertApprox[r 4;10000*1+0 -1 1 -1 1 0*hs;1e-9;"a buy prints at the ask, a sell at the bid, an unsigned trade at the mid"]};

.qt.qpipe.job.crypto_mock.test_the_rows_are_the_recorders_shape_and_the_id_a_string:{[t]
    r:.qpipe.job.crypto_mock.trade_rows[.qt.qpipe.job.crypto_mock.market[];(6#1b;6#0.9;6#0.5);("a1";"b1";"c1";"d1";"e1";"f1")];
    .qunit.assertEquals[count r;7;"source_time, venue, sym, side, price, size, trade_id: no time, the plant stamps it"];
    .qunit.assertEquals[type each 6#r;12 11 11 7 9 9h;"timestamp, symbol, symbol, long, float, float"];
    .qunit.assertTrue[all 6=count each r;"a row per printing market"];
    .qunit.assertTrue[all 10h=type each r 6;"trade_id is a list of strings"];
    .qunit.assertTrue[.qtorq.is_columns r;"the list-of-columns form the tickerplant takes"];
    p:.qetl.plant.problems[`crypto_public_trades;flip (cols .qetl.plant.published `crypto_public_trades)!r];
    .qunit.assertEquals[count p;0;"and the plant table's own columns, order and types"]};

.qt.qpipe.job.crypto_mock.test_only_the_printing_markets_print:{[t]
    r:.qpipe.job.crypto_mock.trade_rows[.qt.qpipe.job.crypto_mock.market[];(110000b;6#0.9;6#0.5);("a1";"b1")];
    .qunit.assertEquals[(r 1;r 2);(`binance_spot`bybit_spot;`$("BTC-USDT";"BTC-USDT"));"the first two markets"];
    .qunit.assertEquals[count first .qpipe.job.crypto_mock.trade_rows[.qt.qpipe.job.crypto_mock.market[];(6#0b;6#0.9;6#0.5);()];0;"none printing, none sent"]};

.qt.qpipe.job.crypto_mock.test_a_tick_prints_unique_string_ids:{[t]
    ids:{[x] .qpipe.job.crypto_mock.next_trade_id `binance_spot} each til 3;
    .qunit.assertEquals[count distinct ids;3;"one id per print"];
    .qunit.assertTrue[all 10h=type each ids;"a string, never a symbol"];
    .qunit.assertTrue[all ids like\: "binance_spot-t*";"venue-scoped, as a venue's own ids are"]};
