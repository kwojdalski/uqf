// test_positions.q - tests for src/portfolio/positions.q. Load src/portfolio/risk.q,
// src/portfolio/positions.q, tests/lib/qunit.q and tests/lib/support.q before this
// file.


/ A two-sym trades table: one buy, one sell, a millisecond apart.
/ .
/ Shared with the @eg examples for apply_fills and reconcile_trades, which
/ bind it as `trades`, so the documented calls run against the same rows the
/ reconciliation test proves balance.
.qt.qf.port.positions.mk_trades:{[]
    ([] sym:`EURUSD`GBPUSD; size:1000000 500000f; price:1.1000 1.2500; side:1 -1;
        time:2026.01.01D09:00:00.000000000+0D 0D00:00:00.001)}

.qt.qf.port.positions.test_empty_book_is_empty:{[t] .qunit.assertEmpty[.qf.port.empty_book[];"empty_book starts with no rows"]};

.qt.qf.port.positions.test_apply_fill_opens_from_flat:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    row:b`EURUSD;
    .qt.support.assertApprox[row`qty;1000000f;1e-9;"opening buy sets qty"];
    .qt.support.assertApprox[row`avg_price;1.1000;1e-9;"opening buy sets avg_price to the fill price"];
    .qt.support.assertApprox[row`realized_pnl;0f;1e-9;"opening a position realizes nothing"]};

.qt.qf.port.positions.test_apply_fill_opens_short:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;-1];
    row:b`EURUSD;
    .qt.support.assertApprox[row`qty;-1000000f;1e-9;"opening sell sets negative qty"];
    .qt.support.assertApprox[row`avg_price;1.1000;1e-9;"avg_price is still the fill price"]};

.qt.qf.port.positions.test_apply_fill_adds_same_direction_weighted_average:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    b:.qf.port.apply_fill[b;`EURUSD;1000000;1.2000;1];
    row:b`EURUSD;
    .qt.support.assertApprox[row`qty;2000000f;1e-9;"two same-direction buys add up"];
    .qt.support.assertApprox[row`avg_price;1.1500;1e-9;"equal-size fills average to the midpoint"];
    .qt.support.assertApprox[row`realized_pnl;0f;1e-9;"adding to a position realizes nothing"]};

.qt.qf.port.positions.test_apply_fill_partial_reduce_realizes_pnl_avg_price_unchanged:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    b:.qf.port.apply_fill[b;`EURUSD;400000;1.1050;-1];
    row:b`EURUSD;
    .qt.support.assertApprox[row`qty;600000f;1e-9;"partial sell reduces qty, same direction"];
    .qt.support.assertApprox[row`avg_price;1.1000;1e-9;"avg_price of the remaining position is unchanged"];
    .qt.support.assertApprox[row`realized_pnl;2000f;1e-6;"400000 closed at a 50-pip gain -> 2000"]};

.qt.qf.port.positions.test_apply_fill_exact_close_realizes_full_pnl_and_flattens:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    b:.qf.port.apply_fill[b;`EURUSD;1000000;1.0950;-1];
    row:b`EURUSD;
    .qt.support.assertApprox[row`qty;0f;1e-9;"fully closed -> flat"];
    .qt.support.assertApprox[row`avg_price;0f;1e-9;"avg_price resets to 0 once flat"];
    .qt.support.assertApprox[row`realized_pnl;-5000f;1e-6;"1,000,000 closed at a 50-pip loss -> -5000"]};

.qt.qf.port.positions.test_apply_fill_flip_realizes_old_and_reopens_at_fill_price:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    b:.qf.port.apply_fill[b;`EURUSD;1500000;1.1050;-1];
    row:b`EURUSD;
    .qt.support.assertApprox[row`qty;-500000f;1e-9;"oversized sell flips long to short"];
    .qt.support.assertApprox[row`avg_price;1.1050;1e-9;"the new (short) side opens at the flipping fill's price"];
    .qt.support.assertApprox[row`realized_pnl;5000f;1e-6;"the whole old 1,000,000 long realizes at the flip price: 50 pips * 1mm"]};

.qt.qf.port.positions.test_apply_fill_zero_qty_fill_is_noop:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    b:.qf.port.apply_fill[b;`EURUSD;0;1.5000;1];
    row:b`EURUSD;
    .qt.support.assertApprox[row`qty;1000000f;1e-9;"zero-size fill leaves qty unchanged"];
    .qt.support.assertApprox[row`avg_price;1.1000;1e-9;"zero-size fill leaves avg_price unchanged"]};

/ #2380: a null size or side nets to a null quantity, which is_flat used to
/ read as flat, so the whole long closed at this fill's price.
.qt.qf.port.positions.test_apply_fill_refuses_a_null_size_or_side:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1;1];
    .qunit.assertThrows[.qf.port.apply_fill[b;`EURUSD;;1.105;-1];0n;"apply_fill: a fill with a null size*";"a null size is refused, not read as a full close"];
    .qunit.assertThrows[.qf.port.apply_fill[b;`EURUSD;400000;1.105;];0N;"apply_fill: a fill with a null size*";"a null side is refused"];
    .qunit.assertThrows[.qf.port.apply_fill[b;`EURUSD;400000;;-1];0n;"apply_fill: a fill with a null size*";"a null price is refused"];
    .qunit.assertThrows[.qf.port.apply_fill[b;`EURUSD;400000;1.105;];2;"apply_fill: side must be 1 or -1, got 1 other";"a side outside 1 / -1 is refused"]};

/ #2533: a negative size netted as the opposite direction, while allocate
/ dropped the same trade - the two engines disagreed.
.qt.qf.port.positions.test_apply_fill_refuses_a_negative_size:{[t]
    .qunit.assertThrows[.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;;1.1;1];-1000000;"apply_fill: size must not be negative*";"a buy of -1e6 does not open a short"];
    tr:([] time:2026.01.01D09:00 2026.01.01D10:00; sym:`EURUSD`EURUSD; size:-1e6 -1e6; price:1.0 1.2; side:1 -1);
    .qunit.assertThrows[.qf.port.apply_fills[.qf.port.empty_book[];];tr;"apply_fill: size must not be negative*";"nor do apply_fills book -200000"]};

.qt.qf.port.positions.test_apply_fill_tracks_multiple_syms_independently:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    b:.qf.port.apply_fill[b;`GBPUSD;500000;1.2500;-1];
    .qt.support.assertApprox[(b`EURUSD)`qty;1000000f;1e-9;"EURUSD row unaffected by the GBPUSD fill"];
    .qt.support.assertApprox[(b`GBPUSD)`qty;-500000f;1e-9;"GBPUSD row set independently"]};

.qt.qf.port.positions.test_unrealized_pnl_long_position:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    .qt.support.assertApprox[.qf.port.unrealized_pnl[b;`EURUSD;1.1100];10000f;1e-6;"long 1mm, price up 100 pips -> +10000"]};

.qt.qf.port.positions.test_unrealized_pnl_short_position:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;-1];
    .qt.support.assertApprox[.qf.port.unrealized_pnl[b;`EURUSD;1.1050];-5000f;1e-6;"short 1mm, price up 50 pips -> -5000"]};

.qt.qf.port.positions.test_unrealized_pnl_zero_for_flat_sym:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    b:.qf.port.apply_fill[b;`EURUSD;1000000;1.1050;-1];
    .qt.support.assertApprox[.qf.port.unrealized_pnl[b;`EURUSD;1.5000];0f;1e-9;"flat position has no unrealized P&L regardless of market price"]};

.qt.qf.port.positions.test_unrealized_pnl_zero_for_unknown_sym:{[t]
    .qt.support.assertApprox[.qf.port.unrealized_pnl[.qf.port.empty_book[];`USDJPY;150.00];0f;1e-9;"a sym never traded has no unrealized P&L"]};

.qt.qf.port.positions.test_total_pnl_combines_realized_and_unrealized:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    b:.qf.port.apply_fill[b;`EURUSD;400000;1.1050;-1];  / realizes 2000, 600000 left open @ 1.1000
    expected:2000f+.qf.port.pnl[600000;1.1000;1.1100;1];
    .qt.support.assertApprox[.qf.port.total_pnl[b;`EURUSD;1.1100];expected;1e-6;"total = realized + mark-to-market on what's left open"]};

.qt.qf.port.positions.test_apply_fills_folds_a_trades_table_in_time_order:{[t]
    / A SUPERSET of the four columns apply_fills needs, carrying trade_id
    / and order_id it has no use for - the point being that it ignores
    / them. Deliberately out of time order here, to check apply_fills sorts
    / before folding rather than trusting row order.
    trades:([]
        trade_id:1 2 3; order_id:1 2 3;
        time:2026.01.01D09:00:00.200 2026.01.01D09:00:00.000 2026.01.01D09:00:00.100;
        sym:`EURUSD`EURUSD`EURUSD;
        side:-1 1 1;
        price:1.1050 1.1000 1.1020;
        size:400000 1000000 200000f;
        pip_factor:10000 10000 10000);
    b:.qf.port.apply_fills[.qf.port.empty_book[];trades];
    row:b`EURUSD;
    / applied in time order: buy 1mm@1.1000, buy 200k@1.1020 (avg weighted),
    / sell 400k@1.1050 (partial reduce) - same arithmetic as apply_fill's
    / own weighted-average/partial-reduce tests, just via the folded path.
    expected:.qf.port.apply_fill[.qf.port.apply_fill[.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];`EURUSD;200000;1.1020;1];`EURUSD;400000;1.1050;-1];
    exp_row:expected`EURUSD;
    .qt.support.assertApprox[row`qty;exp_row`qty;1e-9;"apply_fills' final qty matches folding apply_fill by hand, in time order"];
    .qt.support.assertApprox[row`avg_price;exp_row`avg_price;1e-9;"apply_fills' final avg_price matches the hand-folded sequence"];
    .qt.support.assertApprox[row`realized_pnl;exp_row`realized_pnl;1e-6;"apply_fills' final realized_pnl matches the hand-folded sequence"]};

.qt.qf.port.positions.test_apply_fills_on_an_empty_trades_table_is_a_noop:{[t]
    trades:0#([] sym:`symbol$(); side:`long$(); price:`float$(); size:`float$(); time:`timestamp$());
    b:.qf.port.apply_fills[.qf.port.empty_book[];trades];
    .qunit.assertEmpty[b;"no trades -> book stays empty"]};

.qt.qf.port.positions.test_reconcile_trades_flags_no_breaks_when_book_matches_trades:{[t]
    trades:.qt.qf.port.positions.mk_trades[];
    reference:.qf.port.apply_fills[.qf.port.empty_book[];trades];
    r:.qf.port.reconcile_trades[reference;trades;0f;1e-9];
    .qunit.assertEquals[exec status from r;`match`match;"reference book built from the same trades matches exactly, no breaks"]};

.qt.qf.port.positions.test_reconcile_trades_flags_a_qty_break:{[t]
    trades:([] sym:enlist `EURUSD; size:enlist 1000000f; price:enlist 1.1000; side:enlist 1; time:enlist 2026.01.01D09:00:00.000000000);
    / broker shows 900000, not the 1,000,000 trades imply - a missed fill or booking error
    reference:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;900000;1.1000;1];
    r:.qf.port.reconcile_trades[reference;trades;0f;1e-9];
    row:first r;
    .qunit.assertTrue[row`qty_break;"900000 (reference) vs 1000000 (computed from trades) exceeds qty_tol -> break"];
    .qt.support.assertApprox[row`qty_diff;100000f;1e-6;"qty_diff is computed - reference"];
    .qunit.assertEquals[row`status;`break;"a qty break marks the row `break"]};

.qt.qf.port.positions.test_reconcile_trades_qty_tol_absorbs_small_diffs:{[t]
    trades:([] sym:enlist `EURUSD; size:enlist 1000000f; price:enlist 1.1000; side:enlist 1; time:enlist 2026.01.01D09:00:00.000000000);
    reference:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;999999.5;1.1000;1];
    r:.qf.port.reconcile_trades[reference;trades;1;1e-9];
    .qunit.assertEquals[first exec status from r;`match;"a 0.5-unit qty diff is within qty_tol=1 -> not a break"]};

.qt.qf.port.positions.test_reconcile_trades_flags_an_avg_price_break_when_both_sides_open:{[t]
    trades:([] sym:enlist `EURUSD; size:enlist 1000000f; price:enlist 1.1000; side:enlist 1; time:enlist 2026.01.01D09:00:00.000000000);
    / same qty, but the broker's avg_price disagrees with what these trades imply
    reference:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1010;1];
    r:.qf.port.reconcile_trades[reference;trades;0f;1e-6];
    row:first r;
    .qunit.assertTrue[not row`qty_break;"qty matches exactly -> no qty break"];
    .qunit.assertTrue[row`avg_price_break;"avg_price disagrees beyond price_tol while both sides are open -> break"];
    .qunit.assertEquals[row`status;`break;"an avg_price break alone still marks the row `break"]};

/ #2621: avg_price was compared only on positions larger than qty_tol, so a
/ 1.10 vs 1.30 break on two 5000-unit longs read `match under qty_tol 10000.
.qt.qf.port.positions.test_reconcile_trades_compares_avg_price_below_qty_tol:{[t]
    ref:`sym xkey ([] sym:enlist `EURUSD; qty:enlist 5000f; avg_price:enlist 1.30; realized_pnl:enlist 0f);
    tr:([] time:enlist 2026.01.01D09:00; sym:enlist `EURUSD; size:enlist 5000f; price:enlist 1.10; side:enlist 1);
    .qunit.assertEquals[exec first status from .qf.port.reconcile_trades[ref;tr;10000f;1e-6];`break;
        "a small open position is still open: its avg_price break is a break"]};

.qt.qf.port.positions.test_reconcile_trades_does_not_flag_avg_price_when_one_side_is_flat:{[t]
    / trades fully close the EURUSD position (flat, avg_price resets to 0
    / by convention) but the broker's reference book still shows it open -
    / that's a real qty break, but avg_price comparison would be
    / meaningless (0 vs a real rate) and must not double-count as its own break.
    trades:([]
        sym:`EURUSD`EURUSD;
        size:1000000 1000000f;
        price:1.1000 1.1050;
        side:1 -1;
        time:2026.01.01D09:00:00.000000000+0D 0D00:00:00.001);
    reference:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.1000;1];
    r:.qf.port.reconcile_trades[reference;trades;0f;1e-9];
    row:first r;
    .qunit.assertTrue[row`qty_break;"computed is flat (0) vs reference's still-open 1000000 -> a real qty break"];
    .qunit.assertTrue[not row`avg_price_break;"one side flat -> avg_price isn't compared, no separate break"]};

.qt.qf.port.positions.test_reconcile_trades_includes_a_sym_missing_from_either_side:{[t]
    / GBPUSD only exists in trades (reference never booked it) - and
    / AUDUSD only exists in reference (no trades at all, e.g. a manual
    / adjustment) - both must still show up as rows, not get silently dropped.
    trades:([] sym:enlist `GBPUSD; size:enlist 500000f; price:enlist 1.2500; side:enlist 1; time:enlist 2026.01.01D09:00:00.000000000);
    reference:.qf.port.apply_fill[.qf.port.empty_book[];`AUDUSD;200000;0.6500;1];
    r:.qf.port.reconcile_trades[reference;trades;0f;1e-9];
    syms:exec sym from r;
    .qunit.assertTrue[`GBPUSD in syms;"a sym only in trades still appears in the reconciliation"];
    .qunit.assertTrue[`AUDUSD in syms;"a sym only in the reference book still appears in the reconciliation"];
    gbpusd_row:first select from r where sym=`GBPUSD;
    .qt.support.assertApprox[gbpusd_row`reference_qty;0f;1e-9;"GBPUSD has no reference qty -> defaults to 0"];
    audusd_row:first select from r where sym=`AUDUSD;
    .qt.support.assertApprox[audusd_row`computed_qty;0f;1e-9;"AUDUSD has no trades -> computed qty defaults to 0"]};

.qt.qf.port.positions.test_ccy_legs_splits_pair_into_base_and_quote:{[t]
    legs:.qf.port.ccy_legs[`EURAUD;1000000;1.6000];
    .qunit.assertEquals[exec ccy from legs;`EUR`AUD;"legs are base then quote"];
    amounts:exec amount from legs;
    .qt.support.assertApprox[amounts[0];1000000f;1e-9;"base currency leg is +qty"];
    .qt.support.assertApprox[amounts[1];-1600000f;1e-9;"quote currency leg is -(qty*avg_price)"]};

.qt.qf.port.positions.test_ccy_exposure_nets_across_pairs_sharing_a_currency:{[t]
    / EURAUD short-AUD leg and AUDUSD long-AUD leg both touch AUD - a real
    / book nets them into one number rather than reporting two disconnected
    / per-pair legs.
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURAUD;1000000;1.6000;1];  / +EUR 1mm, -AUD 1.6mm
    b:.qf.port.apply_fill[b;`AUDUSD;500000;0.6500;1];  / +AUD 500k, -USD 325k
    exposure:.qf.port.ccy_exposure[b];
    .qt.support.assertApprox[first exec amount from exposure where ccy=`AUD;-1100000f;1e-6;"AUD nets the EURAUD short leg and the AUDUSD long leg: -1,600,000+500,000"];
    .qt.support.assertApprox[first exec amount from exposure where ccy=`EUR;1000000f;1e-9;"EUR leg from the EURAUD position"];
    .qt.support.assertApprox[first exec amount from exposure where ccy=`USD;-325000f;1e-6;"USD leg from the AUDUSD position"]};

.qt.qf.port.positions.test_ccy_exposure_counts_realised_pnl_in_the_quote_currency:{[t]
    / Bought 1mm EURUSD at 1.10, sold half at 1.11: the open half is +EUR 500k
    / and -USD 550k at cost, and the half sold back brought in USD 555k - net
    / USD cash is -545,000, not the open leg's -550,000 (#805).
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.10;1];
    b:.qf.port.apply_fill[b;`EURUSD;500000;1.11;-1];
    exposure:.qf.port.ccy_exposure[b];
    .qt.support.assertApprox[first exec amount from exposure where ccy=`EUR;500000f;1e-6;"EUR is the open half"];
    .qt.support.assertApprox[first exec amount from exposure where ccy=`USD;-545000f;1e-6;"USD includes the 5,000 realised: -1,100,000 + 555,000"]};

.qt.qf.port.positions.test_ccy_exposure_of_a_book_closed_at_a_profit_is_its_realised_cash:{[t]
    / Flat again after selling the rest at 1.12: no open position, but the
    / book made 15,000 USD, and that is USD it holds.
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000000;1.10;1];
    b:.qf.port.apply_fill[b;`EURUSD;500000;1.11;-1];
    b:.qf.port.apply_fill[b;`EURUSD;500000;1.12;-1];
    exposure:.qf.port.ccy_exposure[b];
    .qt.support.assertApprox[first exec amount from exposure where ccy=`EUR;0f;1e-6;"no EUR left once flat"];
    .qt.support.assertApprox[first exec amount from exposure where ccy=`USD;15000f;1e-6;"the realised 15,000 USD stays an exposure"]};

.qt.qf.port.positions.test_ccy_exposure_of_an_empty_book_is_an_empty_table:{[t]
    / Every book starts empty; its exposure report threw 'type (#2624).
    exposure:.qf.port.ccy_exposure .qf.port.empty_book[];
    .qunit.assertEquals[exposure;([] ccy:`symbol$(); amount:`float$());"no rows, the same columns and types a filled book gives"];
    quotes:([] time:`timestamp$(); sym:`symbol$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:());
    revalued:.qf.port.ccy_exposure_in[.qf.port.empty_book[];quotes;`USD;.z.p];
    .qunit.assertEquals[revalued;([] ccy:`symbol$(); amount:`float$(); reporting_amount:`float$(); quote_time:`timestamp$(); fully_filled:`boolean$());"the revalued report of an empty book is empty and typed too"]};

.qt.qf.port.positions.test_ccy_exposure_agrees_with_the_desk_book_on_the_same_fills:{[t]
    / Two books, one question: the average-cost book here and .qf.port's netted
    / cash book must report the same exposure per currency for the same fills,
    / part way through and once flat.
    deals:([] sym:`EURUSD`USDJPY`EURUSD`USDJPY`EURUSD; side:1 -1 -1 1 -1;
        size:1000000 2000000 500000 2000000 500000f; price:1.10 150.0 1.11 149.5 1.12);
    times:2026.10.07D10:00:00+(0D00:00:01*til count deals);
    pos_trades:update price:price, time:times from deals;
    agree:{[pos_trades;deals;n]
        p:.qf.port.ccy_exposure .qf.port.apply_fills[.qf.port.empty_book[];n#pos_trades];
        d:.qf.port.desk_ccy_exposure[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];n#pos_trades];()];
        pe:exec ccy!amount from p;
        de:exec ccy!amount from d;
        .qunit.assertEquals[asc key pe;asc key de;"the same currencies after ",string[n]," fill(s)"];
        .qt.support.assertApprox[pe asc key pe;de asc key pe;1e-6;"the same amount per currency after ",string[n]," fill(s)"]};
    agree[pos_trades;deals;] each 1+til count deals};

/ Shared 3-pair quotes table (AUDUSD, EURUSD, EURPLN), mirroring
/ test_forwards.q's mk_quotes_table fixture - PLN is only quoted against
/ EUR here, so converting a PLN exposure into USD forces
/ ccy_exposure_in to chain through EUR, exactly the multi-leg bridging
/ (e.g. AUDPLN needing AUD->USD->EUR->PLN) cross_book_at itself already
/ handles for pricing a single pair.
.qt.qf.port.positions.mk_quotes_table:{[dummy]
    mk_book:{[spot]
        `bid_prices`bid_sizes`ask_prices`ask_sizes!(
            spot-0 0.0001;1000000 2000000;spot+0.0001 0.0002;1000000 2000000)};
    time:2026.01.01D00:00:00.000000000+0D 0D00:00:00.001 0D00:00:00.002;
    unsorted:([] time;sym:`AUDUSD`EURUSD`EURPLN),'(mk_book each 0.6550 1.0850 4.2500);
    `sym`time xasc unsorted};

.qt.qf.port.positions.test_ccy_exposure_in_values_a_book_with_a_flat_position:{[t]
    / Bought and sold back: the flat row stays in the book, and pricing it at
    / size 0 threw 'sweep_price: size must be positive.
    quotes:.qt.qf.port.positions.mk_quotes_table[::];
    b:.qf.port.apply_fill[.qf.port.empty_book[];`AUDUSD;1000000;0.6550;1];
    b:.qf.port.apply_fill[b;`AUDUSD;1000000;0.6560;-1];
    r:.qf.port.ccy_exposure_in[b;quotes;`USD;2026.01.02D00:00:00.000000000];
    .qunit.assertEquals[exec reporting_amount from r where ccy=`AUD;enlist 0f;"a flat currency reports zero, not an error"]};

.qt.qf.port.positions.test_ccy_exposure_in_direct_pair_converts_at_the_chains_own_mid:{[t]
    quotes:.qt.qf.port.positions.mk_quotes_table[::];
    b:.qf.port.apply_fill[.qf.port.empty_book[];`AUDUSD;1000000;0.6550;1];
    at:2026.01.02D00:00:00.000000000;
    r:.qf.port.ccy_exposure_in[b;quotes;`USD;at];
    aud_amount:first exec amount from r where ccy=`AUD;
    aud_reporting:first exec reporting_amount from r where ccy=`AUD;
    expected_mid:first exec mid from .qf.mkt.cross_book_at[quotes;`AUDUSD;at;enlist aud_amount;enlist `mid];
    .qt.support.assertApprox[aud_reporting;aud_amount*expected_mid;1e-6;"AUD leg converts to USD at AUDUSD's own chain mid"]};

.qt.qf.port.positions.test_ccy_exposure_in_reporting_currency_converts_at_one:{[t]
    quotes:.qt.qf.port.positions.mk_quotes_table[::];
    b:.qf.port.apply_fill[.qf.port.empty_book[];`AUDUSD;1000000;0.6550;1];
    at:2026.01.02D00:00:00.000000000;
    r:.qf.port.ccy_exposure_in[b;quotes;`USD;at];
    usd_amount:first exec amount from r where ccy=`USD;
    usd_reporting:first exec reporting_amount from r where ccy=`USD;
    .qt.support.assertApprox[usd_reporting;usd_amount;1e-9;"reporting_ccy's own row converts at 1 (unchanged)"]};

.qt.qf.port.positions.test_ccy_exposure_in_chains_through_a_bridge_currency:{[t]
    / PLN has no direct USD quote in this fixture (only EURPLN and EURUSD
    / are quoted) - the same 3-pair chaining
    / test_cross_book_at_chains_through_available_pairs exercises for
    / pricing a single AUDPLN pair must kick in here too.
    quotes:.qt.qf.port.positions.mk_quotes_table[::];
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURPLN;500000;4.2500;1];
    at:2026.01.02D00:00:00.000000000;
    r:.qf.port.ccy_exposure_in[b;quotes;`USD;at];
    pln_amount:first exec amount from r where ccy=`PLN;
    pln_reporting:first exec reporting_amount from r where ccy=`PLN;
    expected_mid:first exec mid from .qf.mkt.cross_book_at[quotes;`PLNUSD;at;enlist abs pln_amount;enlist `mid];
    .qt.support.assertApprox[pln_amount;-2125000f;1e-6;"PLN leg from the EURPLN position, at cost"];
    .qt.support.assertApprox[pln_reporting;pln_amount*expected_mid;1e-6;"PLN leg converts to USD by chaining through the EUR bridge"]};

/ Fractional fills that net to zero only up to float residue (#1278).
.qt.qf.port.positions.mk_residue_trades:{[sizes;sides]
    n:count sizes;
    ([] time:2026.10.13D10:00:00.000000000+(0D00:01*til n); sym:n#`BTCUSD; side:sides;
        size:sizes; price:60000f+(1000f*til n))}

.qt.qf.port.positions.test_fractional_close_leaves_a_flat_book_when_selling_in_pieces:{[t]
    b:.qf.port.apply_fills[.qf.port.empty_book[];.qt.qf.port.positions.mk_residue_trades[0.3 0.1 0.2;1 -1 -1]];
    .qunit.assertEquals[(b`BTCUSD)`qty; 0f; "buy 0.3, sell 0.1 and 0.2 is flat, not a 2.8e-17 short"];
    .qunit.assertEquals[(b`BTCUSD)`avg_price; 0f; "a flat position carries no average price"];
    .qt.support.assertApprox[(b`BTCUSD)`realized_pnl; 500f; 1e-6; "0.1*(61000-60000)+0.2*(62000-60000) = 100+400"]};

.qt.qf.port.positions.test_fractional_close_leaves_a_flat_book_when_buying_in_pieces:{[t]
    b:.qf.port.apply_fills[.qf.port.empty_book[];.qt.qf.port.positions.mk_residue_trades[0.1 0.2 0.3;1 1 -1]];
    .qunit.assertEquals[(b`BTCUSD)`qty; 0f; "buy 0.1 and 0.2, sell 0.3 is flat, not a 5.6e-17 long"];
    .qunit.assertEquals[(b`BTCUSD)`avg_price; 0f; "a flat position carries no average price"]};

.qt.qf.port.positions.test_reconcile_trades_matches_a_fractionally_closed_position:{[t]
    ref:([sym:enlist `BTCUSD] qty:enlist 0f; avg_price:enlist 0f; realized_pnl:enlist 0f);
    r:.qf.port.reconcile_trades[ref;.qt.qf.port.positions.mk_residue_trades[0.3 0.1 0.2;1 -1 -1];0f;1e-6];
    .qunit.assertEquals[first exec status from r; `match; "a closed position reconciles against a flat reference"]};

.qt.qf.port.positions.test_a_real_position_below_one_unit_is_not_called_flat:{[t]
    b:.qf.port.apply_fill[.qf.port.empty_book[];`BTCUSD;1e-6;60000f;1];
    .qunit.assertEquals[(b`BTCUSD)`qty; 1e-6; "1e-6 is above the flat tolerance"]};

/ #3201: a zero-size fill on a flat book set an average price on a flat row.
.qt.qf.port.positions.test_a_zero_size_fill_on_a_flat_book_sets_no_average_price:{[t]
    r:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;0;1.10;1];
    .qunit.assertEquals[r[`EURUSD]`qty;0f;"still flat"];
    .qunit.assertEquals[r[`EURUSD]`avg_price;0f;"and a flat row carries no average price"]};

/ #3201: the revaluation used the latest quote however old, and a mid swept past
/ the book's depth, and said neither. Each row now carries both.
.qt.qf.port.positions.test_ccy_exposure_in_reports_quote_age_and_partial_sweeps:{[t]
    quotes:`sym`time xasc ([] time:2026.01.01D10:00 2026.01.01D09:00; sym:`EURUSD`USDJPY;
        bid_prices:(enlist 1.10;enlist 150f); bid_sizes:(enlist 1e7;enlist 1e6);
        ask_prices:(enlist 1.1002;enlist 150.02); ask_sizes:(enlist 1e7;enlist 1e6));
    b:.qf.port.apply_fill[.qf.port.empty_book[];`EURJPY;5e6;160f;1];
    r:`ccy xkey .qf.port.ccy_exposure_in[b;quotes;`USD;2027.01.01D10:00];
    .qunit.assertEquals[r[`EUR]`quote_time;2026.01.01D10:00;"the EUR rate came from a year-old quote, and says so"];
    .qunit.assertTrue[r[`EUR]`fully_filled;"5mm EUR fills on a 10mm book"];
    .qunit.assertEquals[r[`JPY]`quote_time;2026.01.01D09:00;"the JPY leg's own quote time"];
    .qunit.assertFalse[r[`JPY]`fully_filled;"800mm JPY swept a 1mm USDJPY book: a partial mid, flagged"];
    u:`ccy xkey .qf.port.ccy_exposure_in[b;quotes;`EUR;2027.01.01D10:00];
    .qunit.assertTrue[null u[`EUR]`quote_time;"the reporting currency converts at 1, from no quote"];
    .qunit.assertTrue[u[`EUR]`fully_filled;"and nothing to fill"]};

/ #3266 (#811): closing a desk-size fractional position left -6e-8, over the
/ absolute floor, so the book stayed open.
.qt.qf.port.positions.test_a_position_closed_at_desk_size_is_flat:{[t]
    f:([] time:2026.01.01D09:00:00 2026.01.01D09:01:00 2026.01.01D09:02:00; sym:3#`EURUSD; side:1 1 -1;
        size:100000000.1 200000000.2 300000000.3; price:1.1 1.2 1.15);
    pos:.qf.port.apply_fills[.qf.port.empty_book[];f];
    .qunit.assertEquals[pos[`EURUSD;`qty];0f;"closed is flat, not -6e-8"]};

/ A fill's identity is (venue; sym; fill_id): a venue numbers its fills per
/ symbol, so another symbol's fill with the same id is not a redelivery (#3312).
.qt.qf.port.positions.same_id_fills:{[]
    ([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02; venue:3#`fx; sym:`EURUSD`GBPUSD`EURUSD;
        fill_id:("123";"123";"123"))}

.qt.qf.port.positions.test_redelivered_keys_on_sym_too:{[t]
    f:.qt.qf.port.positions.same_id_fills[];
    .qunit.assertEquals[.qf.port.redelivered[f;.qf.port.fill_identity];001b;"only the EURUSD fill's second delivery repeats"];
    .qunit.assertEquals[.qf.port.redelivered[update fill_id:3#enlist "" from f;.qf.port.fill_identity];000b;"an empty id is never a repeat"];
    .qunit.assertEquals[.qf.port.redelivered[0#f;.qf.port.fill_identity];`boolean$();"nothing in, nothing out"]};

.qt.qf.port.positions.test_first_deliveries_keeps_a_same_id_fill_of_another_sym:{[t]
    f:.qt.qf.port.positions.same_id_fills[];
    r:.qf.port.first_deliveries[.qf.port.no_fills_applied[];f;1D];
    .qunit.assertEquals[r`repeat;001b;"one batch: the GBPUSD fill is a first delivery"];
    a:.qf.port.first_deliveries[.qf.port.no_fills_applied[];1#f;1D];
    b:.qf.port.first_deliveries[a`seen;1_f;1D];
    .qunit.assertEquals[b`repeat;01b;"across batches too: the GBPUSD fill is new, the EURUSD redelivery is not"]};

.qt.qf.port.positions.test_apply_fills_names_a_tape_that_spells_price_the_other_way:{[t]
    / every fill table reads price (#3088):
    / a tape with only the old trade_price was refused as a fill with a null price
    tape:([] time:2026.01.01D09 2026.01.01D10; sym:`EURUSD`EURUSD; side:1 -1; size:2#1e6; trade_price:1.0 2.0);
    .qunit.assertThrows[.qf.port.apply_fills[.qf.port.empty_book[]];tape;
        "apply_fills: the fills carry trade_price but not price - a fill's price is spelled price*";
        "the spelling is named"]};

.qt.qf.port.positions.test_reconcile_trades_does_not_match_a_reference_with_a_null_quantity_or_price:{[t]
    trades:([] time:1#.z.p; sym:`EURUSD; size:1e6; price:1.1; side:1);
    null_qty:.qf.port.reconcile_trades[([sym:1#`EURUSD] qty:1#0n; avg_price:1#1.1);trades;1f;1e-5];
    .qunit.assertEquals[null_qty`status;enlist `break;"a null reference quantity is a break"];
    .qunit.assertEquals[null_qty`qty_break;enlist 1b;"in the quantity"];
    null_px:.qf.port.reconcile_trades[([sym:1#`EURUSD] qty:1#1e6; avg_price:1#0n);trades;1f;1e-5];
    .qunit.assertEquals[null_px`status;enlist `break;"a null reference price on an open position is a break"];
    .qunit.assertEquals[null_px`avg_price_break;enlist 1b;"in the price"];
    ok:.qf.port.reconcile_trades[([sym:1#`EURUSD] qty:1#1e6; avg_price:1#1.1);trades;1f;1e-5];
    .qunit.assertEquals[ok`status;enlist `match;"a supplied reference that agrees still matches"]};

.qt.qf.port.positions.test_apply_fill_takes_an_integer_or_float32_price_and_size_as_floats:{[t]
    reference:.qf.port.apply_fill[.qf.port.empty_book[];`USDJPY;1000000f;150f;1];
    .qunit.assertEquals[.qf.port.apply_fill[.qf.port.empty_book[];`USDJPY;1000000;150;1];reference;"long size and price"];
    .qunit.assertEquals[.qf.port.apply_fill[.qf.port.empty_book[];`USDJPY;1000000i;150i;1];reference;"int size and price"];
    .qunit.assertEquals[.qf.port.apply_fill[.qf.port.empty_book[];`USDJPY;1000000e;150e;1];reference;"real size and price"];
    tape:([] time:2#.z.p; sym:2#`USDJPY; size:1000000 500000; price:150 151; side:1 -1);
    book:.qf.port.apply_fills[.qf.port.empty_book[];tape];
    .qunit.assertEquals[(book `USDJPY)`qty;500000f;"a fills table with long prices folds"]};

.qt.qf.port.positions.test_ccy_exposure_in_reads_quote_time_at_as_of_when_the_quotes_carry_an_as_of_column:{[t]
    t0:2026.09.17D10:00:00.000000000;
    q:`sym`time xasc ([] time:t0+0D01*0 1; sym:2#`EURUSD; bid_prices:(enlist 1.1;enlist 1.3); bid_sizes:2#enlist enlist 1e6; ask_prices:(enlist 1.1002;enlist 1.3002); ask_sizes:2#enlist enlist 1e6);
    bk:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1000f;1.1;1];
    plain:.qf.port.ccy_exposure_in[bk;q;`USD;t0+0D00:30];
    carried:.qf.port.ccy_exposure_in[bk;update as_of:time from q;`USD;t0+0D00:30];
    .qunit.assertEquals[(first select from carried where ccy=`EUR)`quote_time;t0;"the 10:00 quote, not the 11:00 one after as_of"];
    .qunit.assertEquals[carried;plain;"an as_of column in the quotes changes nothing"]};

.qt.qf.port.positions.test_apply_fills_refuses_a_null_time:{[t]
    tr:([] time:2026.01.01D09:00:00.000000000 0Np; sym:2#`EURUSD; side:1 -1; size:2#1000000f; price:1.0 2.0);
    .qunit.assertThrows[.qf.port.apply_fills[.qf.port.empty_book[]];tr;"*null or infinite time*";"null time sorted first"]};

.qt.qf.port.positions.test_a_keyed_batch_is_read_as_its_rows_and_a_quotes_column_named_cutoff_does_not_shadow:{[t]
    f:`sym xkey ([] venue:3#`fx; sym:`EURUSD`GBPUSD`EURUSD; fill_id:3#enlist enlist "7");
    .qunit.assertEquals[.qf.port.redelivered[f;.qf.port.fill_identity];001b;"keyed redelivered reads 0!: the third row repeats the first"];
    b:([] time:2#2026.09.17D10:00:00.000000000; venue:2#`fx; sym:2#`EURUSD; fill_id:2#enlist enlist "7");
    .qunit.assertEquals[(.qf.port.first_deliveries[.qf.port.no_fills_applied[];`sym xkey b;1D])`repeat;01b;"a keyed batch is read as its rows"];
    q:([] time:enlist 2026.01.01D00:00:01.000000000; sym:enlist `EURUSD; bid_prices:enlist enlist 1.1; bid_sizes:enlist enlist 1e9; ask_prices:enlist enlist 1.2; ask_sizes:enlist enlist 1e9);
    book:.qf.port.apply_fills[.qf.port.empty_book[];([] sym:enlist `EURUSD; size:enlist 1e6; price:enlist 1.1; side:enlist 1; time:enlist 2026.01.01D00:00:00.000000000)];
    base:.qf.port.ccy_exposure_in[book;q;`USD;2026.01.01D00:00:02.000000000];
    shadow:.qf.port.ccy_exposure_in[book;update cutoff:0Np,leg:`x,as_of:0Np from q;`USD;2026.01.01D00:00:02.000000000];
    .qunit.assertEquals[shadow;base;"quotes columns named like the lambda parameters change nothing"]};

.qt.qf.port.positions.test_ccy_exposure_in_reads_keyed_quotes_as_rows:{[t]
    q:([] time:enlist 2026.01.01D00:00:01.000000000; sym:enlist `EURUSD; bid_prices:enlist enlist 1.1; bid_sizes:enlist enlist 1e9; ask_prices:enlist enlist 1.2; ask_sizes:enlist enlist 1e9);
    book:.qf.port.apply_fills[.qf.port.empty_book[];([] sym:enlist `EURUSD; size:enlist 1e6; price:enlist 1.1; side:enlist 1; time:enlist 2026.01.01D00:00:00.000000000)];
    base:.qf.port.ccy_exposure_in[book;q;`USD;2026.01.01D00:00:02.000000000];
    .qunit.assertEquals[.qf.port.ccy_exposure_in[book;`sym xkey q;`USD;2026.01.01D00:00:02.000000000];base;"keyed by sym"];
    .qunit.assertEquals[.qf.port.ccy_exposure_in[book;`time xkey q;`USD;2026.01.01D00:00:02.000000000];base;"keyed by time"]};

.qt.qf.port.positions.test_first_deliveries_with_a_batch_column_named_has:{[t]
    b:([] time:2#2026.09.17D10:00:00.000000000; venue:2#`fx; sym:2#`EURUSD; fill_id:2#enlist enlist "7"; has:00b);
    r:.qf.port.first_deliveries[.qf.port.no_fills_applied[];b;1D];
    .qunit.assertEquals[count r`seen;1;"the first delivery is recorded whatever the batch's has column holds"]};

.qt.qf.port.positions.test_ccy_legs_on_int_rates_does_not_wrap_at_32_bits:{[t]
    / 3e7 * 16000 = 4.8e11, past an int
    r:.qf.port.ccy_legs[`USDIDR;30000000i;16000i];
    .qunit.assertEquals["j"$r`amount;30000000 -480000000000j;"the quote leg"]};
