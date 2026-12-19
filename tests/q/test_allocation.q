// test_allocation.q - tests for src/portfolio/allocation.q. Load
// src/portfolio/risk.q, src/portfolio/positions.q, src/portfolio/allocation.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


/ Two buys then one sell that closes exactly one of them. The prices are
/ 1, 2 and 4 so that every P&L in this file is exactly representable in
/ binary and the methods can be compared with = rather than a tolerance -
/ a matching engine's disagreements should be whole lots, not rounding.
.qt.qf.exec.allocation.mk_two_lots:{[]
    ([] time:2026.01.01D09:00:00 2026.01.01D10:00:00 2026.01.01D11:00:00;
        sym:3#`EURUSD; side:1 1 -1; size:3#1000000f; price:1.0 2.0 4.0)}

/ The same book, flattened: a second sell takes out the remaining lot, so
/ every method has to end up with the same total realised P&L.
.qt.qf.exec.allocation.mk_flat:{[] .qt.qf.exec.allocation.mk_two_lots[],([] time:enlist 2026.01.01D12:00:00;
    sym:enlist `EURUSD; side:enlist -1; size:enlist 1000000f; price:enlist 8.0)}

/ ------------------------------------------------------------ THE ORACLE

.qt.qf.exec.allocation.test_weighted_reproduces_the_position_book:{[t]
    / .qf.port is the existing authority on weighted-average-cost realised
    / P&L, so the weighted method has to agree with it exactly. If it does
    / not, the engine is wrong - not .qf.port.
    trades:.qt.qf.exec.allocation.mk_flat[];
    book:.qf.port.apply_fills[.qf.port.empty_book[];trades];
    ledger:.qf.exec.allocate[trades;`weighted];
    .qt.support.assertApprox[sum exec pnl from ledger; (book`EURUSD)`realized_pnl; 1e-9;
        "weighted total realised P&L equals .qf.port.apply_fills' realized_pnl"]};

.qt.qf.exec.allocation.test_weighted_residual_matches_the_position_book:{[t]
    trades:.qt.qf.exec.allocation.mk_two_lots[];
    book:.qf.port.apply_fills[.qf.port.empty_book[];trades];
    left:.qf.exec.residual[trades;`weighted];
    .qt.support.assertApprox[first exec side*qty from left; (book`EURUSD)`qty; 1e-9;
        "weighted leaves the same signed quantity open as .qf.port carries"];
    .qt.support.assertApprox[first exec price from left; (book`EURUSD)`avg_price; 1e-9;
        "and at the same weighted-average price"]};

/ ---------------------------------------------------------- THE METHODS

.qt.qf.exec.allocation.test_fifo_closes_the_oldest_lot:{[t]
    r:.qf.exec.allocate[.qt.qf.exec.allocation.mk_two_lots[];`fifo];
    .qunit.assertEquals[exec open_id from r; enlist 0; "fifo matched the first buy"];
    .qunit.assertEquals[exec pnl from r; enlist 3000000f;
        "1mm bought at 1.0 and sold at 4.0 realises 3mm"]};

.qt.qf.exec.allocation.test_lifo_closes_the_newest_lot:{[t]
    r:.qf.exec.allocate[.qt.qf.exec.allocation.mk_two_lots[];`lifo];
    .qunit.assertEquals[exec open_id from r; enlist 1; "lifo matched the second buy"];
    .qunit.assertEquals[exec pnl from r; enlist 2000000f;
        "1mm bought at 2.0 and sold at 4.0 realises 2mm"]};

.qt.qf.exec.allocation.test_weighted_closes_against_the_running_average:{[t]
    r:.qf.exec.allocate[.qt.qf.exec.allocation.mk_two_lots[];`weighted];
    .qunit.assertEquals[exec open_price from r; enlist 1.5;
        "the two buys merged into one lot at their size-weighted average"];
    .qunit.assertEquals[exec pnl from r; enlist 2500000f;
        "and the sell realises against that average, between fifo's and lifo's answers"]};

.qt.qf.exec.allocation.test_hifo_closes_the_dearest_lot_and_lofo_the_cheapest:{[t]
    trades:.qt.qf.exec.allocation.mk_two_lots[];
    .qunit.assertEquals[exec open_price from .qf.exec.allocate[trades;`hifo]; enlist 2.0;
        "hifo reached past the oldest lot for the dearer one"];
    .qunit.assertEquals[exec open_price from .qf.exec.allocate[trades;`lofo]; enlist 1.0;
        "lofo took the cheaper one"]};

.qt.qf.exec.allocation.test_every_method_realises_the_same_total_once_flat:{[t]
    / The methods disagree about WHICH trade earned the money, never about
    / how much there was. A method that fails this is inventing P&L.
    trades:.qt.qf.exec.allocation.mk_flat[];
    totals:{[trades;m] sum exec pnl from .qf.exec.allocate[trades;m]}[trades;] each `fifo`lifo`hifo`lofo`weighted;
    .qunit.assertEquals[count distinct totals; 1;
        "fifo, lifo, hifo, lofo and weighted all realise the same total on a flat book"];
    .qt.support.assertApprox[first totals; 9000000f; 1e-9;
        "2mm bought for 3mm and sold for 12mm realises 9mm, however it is sliced"]};

.qt.qf.exec.allocation.test_no_method_leaves_anything_open_once_flat:{[t]
    trades:.qt.qf.exec.allocation.mk_flat[];
    left:{[trades;m] count .qf.exec.residual[trades;m]}[trades;] each `fifo`lifo`hifo`lofo`weighted;
    .qunit.assertEquals[distinct left; enlist 0; "a flat book has no residual under any method"]};

/ ------------------------------------------------------------- MATCHING

.qt.qf.exec.allocation.test_a_partial_close_consumes_part_of_a_lot:{[t]
    trades:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00; sym:2#`EURUSD;
        side:1 -1; size:1000000 400000f; price:1.0 2.0);
    r:.qf.exec.run[trades;`fifo];
    .qunit.assertEquals[exec qty from r`matches; enlist 400000f; "only the closed slice is matched"];
    .qunit.assertEquals[exec qty from r`residual; enlist 600000f; "the rest of the lot stays open"];
    .qunit.assertEquals[exec price from r`residual; enlist 1.0;
        "at its original price - a partial close does not re-price what is left"]};

.qt.qf.exec.allocation.test_one_close_can_consume_several_lots:{[t]
    trades:.qt.qf.exec.allocation.mk_two_lots[],([] time:enlist 2026.01.01D12:00:00; sym:enlist `EURUSD;
        side:enlist -1; size:enlist 500000f; price:enlist 8.0);
    r:.qf.exec.allocate[trades;`fifo];
    .qunit.assertEquals[count r; 2; "the two sells produced two match rows"];
    trades:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00 2026.01.01D11:00:00;
        sym:3#`EURUSD; side:1 1 -1; size:1000000 1000000 2000000f; price:1.0 2.0 4.0);
    r:.qf.exec.allocate[trades;`fifo];
    .qunit.assertEquals[count r; 2; "one sell big enough for both lots produced one row per lot"];
    .qunit.assertEquals[exec open_id from r; 0 1; "in fifo order"];
    .qunit.assertEquals[sum exec pnl from r; 5000000f; "3mm from the first lot plus 2mm from the second"]};

.qt.qf.exec.allocation.test_a_flip_closes_everything_and_opens_the_excess:{[t]
    / The .qf.port convention: a reversing trade closes the old side and opens
    / the new one at the one execution price it actually happened at.
    trades:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00; sym:2#`EURUSD;
        side:1 -1; size:1000000 3000000f; price:1.0 2.0);
    r:.qf.exec.run[trades;`fifo];
    .qunit.assertEquals[exec qty from r`matches; enlist 1000000f; "the whole long was closed"];
    left:r`residual;
    .qunit.assertEquals[exec side from left; enlist -1; "and the book flipped short"];
    .qunit.assertEquals[exec qty from left; enlist 2000000f; "by the excess"];
    .qunit.assertEquals[exec price from left; enlist 2.0; "at the flipping trade's own price"]};

.qt.qf.exec.allocation.test_a_short_book_realises_on_the_way_down:{[t]
    trades:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00; sym:2#`EURUSD;
        side:-1 1; size:2#1000000f; price:4.0 1.0);
    r:.qf.exec.allocate[trades;`fifo];
    .qunit.assertEquals[exec open_side from r; enlist -1; "the opening trade was the sell"];
    .qunit.assertEquals[exec pnl from r; enlist 3000000f;
        "sold at 4.0 and bought back at 1.0 - a profit, not a loss"]};

.qt.qf.exec.allocation.test_trades_are_matched_in_time_order_not_row_order:{[t]
    / Deliberately out of order, the way a booking system hands them over.
    trades:([] time:2026.01.01D11:00:00 2026.01.01D09:00:00 2026.01.01D10:00:00;
        sym:3#`EURUSD; side:-1 1 1; size:3#1000000f; price:4.0 1.0 2.0);
    r:.qf.exec.allocate[trades;`fifo];
    .qunit.assertEquals[exec open_price from r; enlist 1.0;
        "fifo matched the earliest buy by time, which is row 1 of the input"];
    .qunit.assertEquals[exec open_id from r; enlist 1;
        "and trade_id numbers the rows AS SUPPLIED, so the id still points at that row"]};

.qt.qf.exec.allocation.test_a_supplied_trade_id_is_kept:{[t]
    trades:update trade_id:`a`b`c from .qt.qf.exec.allocation.mk_two_lots[];
    r:.qf.exec.allocate[trades;`fifo];
    .qunit.assertEquals[exec open_id from r; enlist `a; "the caller's own ids came through"];
    .qunit.assertEquals[exec close_id from r; enlist `c; "on both sides of the match"]};

/ -------------------------------------------------------------- BUCKETS

.qt.qf.exec.allocation.test_symbols_are_matched_separately:{[t]
    trades:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00 2026.01.01D11:00:00;
        sym:`EURUSD`GBPUSD`EURUSD; side:1 1 -1; size:3#1000000f; price:1.0 2.0 4.0);
    r:.qf.exec.allocate[trades;`fifo];
    .qunit.assertEquals[count r; 1; "the GBPUSD buy cannot be closed by a EURUSD sell"];
    .qunit.assertEquals[exec sym from r; enlist `EURUSD; "the one match is the EURUSD pair"]};

.qt.qf.exec.allocation.test_by_splits_one_symbol_into_independent_queues:{[t]
    / Two strategies trading the same pair. Matching across them would
    / credit one strategy's sell against the other's buy, which is the
    / single most expensive mistake an attribution run can make.
    trades:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00 2026.01.01D11:00:00;
        sym:3#`EURUSD; strategy:`carry`momentum`carry; side:1 1 -1;
        size:3#1000000f; price:1.0 2.0 4.0);
    pooled:.qf.exec.allocate[trades;`fifo];
    split:.qf.exec.allocate[trades;`method`by!(`fifo;`sym`strategy)];
    .qunit.assertEquals[exec open_price from pooled; enlist 1.0;
        "pooled, the carry sell closed whichever lot was oldest"];
    .qunit.assertEquals[exec strategy from split; enlist `carry;
        "split, the carry sell can only close carry's own buy"];
    .qunit.assertEquals[exec open_id from split; enlist 0; "which is the trade it opened"];
    .qunit.assertEquals[count .qf.exec.residual[trades;`method`by!(`fifo;`sym`strategy)]; 1;
        "leaving momentum's buy open, matched against nothing"]};

/ -------------------------------------------------------------- FILTERS

.qt.qf.exec.allocation.test_universe_filters_before_matching_and_changes_the_answer:{[t]
    / Dropping the first buy from the universe means the sell has a
    / different lot to hit. This is the filter that rewrites history.
    trades:.qt.qf.exec.allocation.mk_two_lots[];
    r:.qf.exec.allocate[trades;`method`universe!(`fifo;.qf.exec.by_cols[enlist[`price]!enlist 2.0 4.0])];
    .qunit.assertEquals[exec open_price from r; enlist 2.0;
        "with the 1.0 buy excluded, fifo's oldest lot is the 2.0 one"];
    .qunit.assertEquals[exec pnl from r; enlist 2000000f; "so the attributed P&L changes too"]};

.qt.qf.exec.allocation.test_where_filters_after_matching_and_does_not:{[t]
    / The same slice, reached the other way round: match everything, then
    / look at part of it. The numbers are the ones the full book produced.
    trades:.qt.qf.exec.allocation.mk_two_lots[],([] time:enlist 2026.01.01D12:00:00; sym:enlist `GBPUSD;
        side:enlist 1; size:enlist 1000000f; price:enlist 1.0);
    full:.qf.exec.allocate[trades;`fifo];
    sliced:.qf.exec.allocate[trades;`method`where!(`fifo;.qf.exec.by_cols[enlist[`sym]!enlist `EURUSD])];
    .qunit.assertEquals[sliced; select from full where sym=`EURUSD;
        "where is a view of the ledger, not a rerun of the matching"]};

.qt.qf.exec.allocation.test_by_cols_accepts_atoms_and_lists:{[t]
    tbl:([] a:1 2 3; b:`x`y`z);
    .qunit.assertEquals[count .qf.exec.by_cols[enlist[`a]!enlist 2] tbl; 1; "an atom matches one row"];
    .qunit.assertEquals[count .qf.exec.by_cols[enlist[`a]!enlist 1 3] tbl; 2; "a list matches several"];
    .qunit.assertEquals[count .qf.exec.by_cols[`a`b!(1 2;enlist `y)] tbl; 1;
        "two entries are combined with and, not or"];
    .qunit.assertEquals[.qf.exec.by_cols[()!()] tbl; tbl; "an empty filter keeps everything"]};

/ --------------------------------------------------- CARRIED POSITIONS

/ Yesterday: two buys, nothing closed. Today: one sell that reaches back
/ into them. The pair is the whole reason opening exists.
.qt.qf.exec.allocation.mk_yesterday:{[]
    ([] time:2026.01.01D09:00:00 2026.01.01D10:00:00; sym:2#`EURUSD;
        side:1 1; size:2#1000000f; price:1.0 2.0)}

.qt.qf.exec.allocation.mk_today:{[]
    ([] time:enlist 2026.01.02D09:00:00; sym:enlist `EURUSD;
        side:enlist -1; size:enlist 1500000f; price:enlist 4.0)}

.qt.qf.exec.allocation.test_without_an_opening_position_a_close_wrongly_opens_a_short:{[t]
    / Not a bug being asserted - the baseline the opening option exists to
    / correct. A day's trades read on their own genuinely do look like this.
    r:.qf.exec.run[.qt.qf.exec.allocation.mk_today[];`fifo];
    .qunit.assertEmpty[r`matches; "a sell with no lots to hit realises nothing"];
    .qunit.assertEquals[exec side from r`residual; enlist -1;
        "and is read as opening a short, which is what carrying the position in fixes"]};

.qt.qf.exec.allocation.test_an_opening_position_is_closed_by_todays_trades:{[t]
    carried:.qf.exec.residual[.qt.qf.exec.allocation.mk_yesterday[];`fifo];
    r:.qf.exec.run[.qt.qf.exec.allocation.mk_today[];`method`opening!(`fifo;carried)];
    m:r`matches;
    .qunit.assertEquals[count m; 2; "the sell reached across both carried lots"];
    .qunit.assertEquals[exec open_price from m; 1.0 2.0; "oldest first, as fifo promises"];
    .qunit.assertEquals[exec qty from m; 1000000 500000f; "taking all of one and half the other"];
    .qunit.assertEquals[sum exec pnl from m; 4000000f;
        "3mm on the lot bought at 1.0, 1mm on the half-lot bought at 2.0"];
    .qunit.assertEquals[exec qty from r`residual; enlist 500000f; "leaving half a lot open"]};

.qt.qf.exec.allocation.test_opening_lots_sit_at_the_front_of_the_queue:{[t]
    / A carried lot is older than anything that traded today, so fifo must
    / reach it first and lifo must reach it last.
    carried:.qf.exec.residual[.qt.qf.exec.allocation.mk_yesterday[];`fifo];
    today:([] time:2026.01.02D09:00:00 2026.01.02D10:00:00; sym:2#`EURUSD;
        side:1 -1; size:2#1000000f; price:3.0 4.0);
    opts:`method`opening!(`fifo;carried);
    .qunit.assertEquals[first exec open_price from .qf.exec.allocate[today;opts];1.0;
        "fifo took yesterday's oldest lot, not today's buy"];
    .qunit.assertEquals[first exec open_price from .qf.exec.allocate[today;@[opts;`method;:;`lifo]];3.0;
        "lifo took today's buy, the newest thing in the queue"]};

.qt.qf.exec.allocation.test_a_carried_position_with_no_trades_still_appears:{[t]
    / A bucket that exists only in the opening position is still a
    / position. Losing it would understate the book by whatever was not
    / traded that day, which is usually most of it.
    carried:.qf.exec.residual[.qt.qf.exec.allocation.mk_yesterday[];`fifo];
    carried:carried,update sym:`GBPUSD from carried;
    left:.qf.exec.residual[.qt.qf.exec.allocation.mk_today[];`method`opening!(`fifo;carried)];
    .qunit.assertEquals[exec sym from left; `EURUSD`GBPUSD`GBPUSD;
        "GBPUSD traded nothing today and is carried through untouched"];
    .qunit.assertEquals[sum exec qty from left where sym=`GBPUSD; 2000000f;
        "at its full size"]};

.qt.qf.exec.allocation.test_a_day_split_in_two_attributes_the_same_as_one_run:{[t]
    / The composition property that makes carrying forward worth doing:
    / matching a book in two halves, feeding the first half's residual in
    / as the second half's opening, has to give the same ledger as
    / matching it in one go.
    trades:.qt.qf.exec.allocation.mk_yesterday[],.qt.qf.exec.allocation.mk_today[];
    whole:.qf.exec.allocate[trades;`fifo];
    first_half:.qf.exec.run[.qt.qf.exec.allocation.mk_yesterday[];`fifo];
    second_half:.qf.exec.allocate[.qt.qf.exec.allocation.mk_today[];`method`opening!(`fifo;first_half`residual)];
    .qunit.assertEquals[sum exec pnl from (first_half`matches),second_half; sum exec pnl from whole;
        "split in two, the realised total is the same"];
    .qunit.assertEquals[exec open_price from second_half; exec open_price from whole;
        "and the same lots were closed at the same prices"]};

.qt.qf.exec.allocation.test_weighted_merges_carried_in_lots_as_if_they_had_traded:{[t]
    / #938: several opening lots went into the queue unmerged, so weighted
    / closed the oldest at its own price - FIFO under another name.
    d1:([] time:2026.01.01D10:00 2026.01.01D11:00; sym:`EURUSD`EURUSD; side:1 1; size:1e6 1e6; price:1.10 1.20);
    d2:([] time:2026.01.02D10:00 2026.01.02D11:00; sym:`EURUSD`EURUSD; side:-1 1; size:1e6 1e6; price:1.15 1.30);
    opts:`method`opening!(`weighted;.qf.exec.residual[d1;`fifo]);
    r:.qf.exec.run[d2;opts];
    .qunit.assertEquals[exec sum pnl from r`matches; exec sum pnl from .qf.exec.allocate[d1,d2;`weighted];
        "a sell at the 1.15 average realises what the one-go run does: nothing"];
    .qunit.assertEquals[exec price from r`residual; exec price from .qf.exec.residual[d1,d2;`weighted];
        "and leaves the same 1.225 average open"]};

.qt.qf.exec.allocation.test_a_malformed_opening_position_is_refused:{[t]
    .qunit.assertThrows[.qf.exec.allocate[.qt.qf.exec.allocation.mk_today[];]; `method`opening!(`fifo;([] sym:enlist `EURUSD));
        "*opening is missing required column(s)*"; "a lot needs a qty, a price and a side"];
    .qunit.assertThrows[.qf.exec.allocate[.qt.qf.exec.allocation.mk_today[];]; `method`opening!(`fifo;`notatable);
        "*opening must be a table*"; "and it has to be a table of them"];
    .qunit.assertThrows[.qf.exec.allocate[.qt.qf.exec.allocation.mk_today[];];
        `method`opening!(`fifo;([] sym:enlist `EURUSD; qty:enlist 1f; price:enlist 1f; side:enlist 0));
        "allocate: side must be 1 or -1, got 1 other"; "a lot with no side is not a position"]};

.qt.qf.exec.allocation.test_an_opening_long_and_short_in_one_bucket_is_refused:{[t]
    / #588: step checks only the FIRST lot's side before closing, then lets
    / pick choose any lot - so a long and a short seeded in one bucket let
    / a sell "close" the short under hifo and book a profit that cannot be.
    mixed:([] sym:`EURUSD`EURUSD; qty:1 1f; price:1.10 1.20; side:1 -1);
    .qunit.assertThrows[.qf.exec.allocate[.qt.qf.exec.allocation.mk_today[];]; `method`opening!(`hifo;mixed);
        "*long and short lots in one sym bucket*"; "a book is one side per bucket"];
    .qunit.assertThrows[.qf.exec.allocate[.qt.qf.exec.allocation.mk_today[];]; `method`by`opening!(`hifo;`symbol$();mixed);
        "*long and short lots in one book*"; "and with no `by, the whole book is the one bucket"]};

.qt.qf.exec.allocation.test_opposite_sides_in_different_buckets_are_accepted:{[t]
    / Long EURUSD and short GBPUSD is an ordinary book, not a mixed one.
    carried:([] sym:`EURUSD`GBPUSD; qty:1000000 1000000f; price:1.0 1.25; side:1 -1);
    r:.qf.exec.run[.qt.qf.exec.allocation.mk_today[];`method`opening!(`fifo;carried)];
    .qunit.assertEquals[exec open_side from r`matches; enlist 1;
        "the EURUSD sell closes the EURUSD long, the GBPUSD short is untouched"]};

/ ------------------------------------------------------------- AS OF

.qt.qf.exec.allocation.test_asof_stops_the_clock:{[t]
    trades:.qt.qf.exec.allocation.mk_two_lots[];
    .qunit.assertEmpty[.qf.exec.allocate[trades;`method`as_of!(`fifo;2026.01.01D10:30:00)];
        "nothing had been realised by 10:30 - the sell had not happened yet"];
    .qunit.assertEquals[count .qf.exec.residual[trades;`method`as_of!(`fifo;2026.01.01D10:30:00)]; 2;
        "but both buys were open"];
    .qunit.assertEquals[count .qf.exec.allocate[trades;`method`as_of!(`fifo;2026.01.01D11:00:00)]; 1;
        "as_of is inclusive, so the 11:00 sell counts at 11:00"]};

.qt.qf.exec.allocation.test_asof_composes_with_universe:{[t]
    / universe picks the trades that count, as_of stops the clock - in that
    / order, so a trade excluded by the universe is not resurrected by a
    / later as_of.
    trades:.qt.qf.exec.allocation.mk_two_lots[];
    r:.qf.exec.residual[trades;`method`universe`as_of!(`fifo;
        .qf.exec.by_cols[enlist[`price]!enlist 2.0 4.0]; 2026.01.01D10:30:00)];
    .qunit.assertEquals[exec price from r; enlist 2.0;
        "the 1.0 buy was filtered out, and only the 2.0 buy was open at 10:30"]};

.qt.qf.exec.allocation.test_position_at_tracks_the_book_through_the_day:{[t]
    trades:.qt.qf.exec.allocation.mk_two_lots[];
    at:{[trades;ts] first exec qty from .qf.exec.position_at[trades;`fifo;ts]}[trades;];
    .qunit.assertEquals[at 2026.01.01D09:30:00; 1000000f; "long 1mm after the first buy"];
    .qunit.assertEquals[at 2026.01.01D10:30:00; 2000000f; "long 2mm after the second"];
    .qunit.assertEquals[at 2026.01.01D11:30:00; 1000000f; "back to 1mm after the sell"]};

.qt.qf.exec.allocation.test_position_agrees_with_the_position_book:{[t]
    / The derived book and the tracked book are the same object computed
    / two ways. Under weighted they must agree exactly, and if they ever
    / stop, .qf.port is right and this is wrong.
    trades:.qt.qf.exec.allocation.mk_flat[],.qt.qf.exec.allocation.mk_two_lots[];
    derived:.qf.exec.position[.qf.exec.residual[trades;`weighted];`sym];
    tracked:.qf.port.apply_fills[.qf.port.empty_book[];trades];
    .qt.support.assertApprox[first exec qty from derived; (tracked`EURUSD)`qty; 1e-9;
        "the open lots add up to the position book's qty"];
    .qt.support.assertApprox[first exec avg_price from derived; (tracked`EURUSD)`avg_price; 1e-9;
        "at the position book's average price"]};

.qt.qf.exec.allocation.test_position_reports_a_short_as_a_negative_quantity:{[t]
    trades:([] time:enlist 2026.01.01D09:00:00; sym:enlist `EURUSD;
        side:enlist -1; size:enlist 1000000f; price:enlist 1.0);
    .qunit.assertEquals[first exec qty from .qf.exec.position[.qf.exec.residual[trades;`fifo];`sym]; -1000000f;
        "a short book is a negative position, as .qf.port spells it too"]};

/ -------------------------------------------------------------- ROLLUPS

.qt.qf.exec.allocation.test_by_trade_attributes_the_same_money_twice:{[t]
    trades:.qt.qf.exec.allocation.mk_flat[];
    ledger:.qf.exec.allocate[trades;`fifo];
    r:.qf.exec.by_trade ledger;
    total:sum exec pnl from ledger;
    .qt.support.assertApprox[sum exec closing_pnl from r; total; 1e-9;
        "closing_pnl sums to the book's realised P&L"];
    .qt.support.assertApprox[sum exec opening_pnl from r; total; 1e-9;
        "and so does opening_pnl - they are two views of the same money"];
    .qunit.assertEquals[count r; 4; "every trade appears, as an opener or a closer or both"]};

.qt.qf.exec.allocation.test_by_trade_zero_fills_a_trade_that_only_opened:{[t]
    r:.qf.exec.by_trade .qf.exec.allocate[.qt.qf.exec.allocation.mk_two_lots[];`fifo];
    .qunit.assertEquals[first exec closing_pnl from r where trade_id=0; 0f;
        "the opening buy closed nothing, which is a zero rather than a null"];
    .qunit.assertEquals[first exec opening_pnl from r where trade_id=0; 3000000f;
        "but it is credited with what its lot eventually earned"]};

.qt.qf.exec.allocation.test_summary_groups_the_ledger:{[t]
    trades:.qt.qf.exec.allocation.mk_two_lots[],([] time:enlist 2026.01.01D12:00:00; sym:enlist `EURUSD;
        side:enlist -1; size:enlist 1000000f; price:enlist 8.0);
    r:.qf.exec.summary[.qf.exec.allocate[trades;`fifo];`sym];
    .qunit.assertEquals[count r; 1; "one symbol, one row"];
    .qunit.assertEquals[first exec matches from r; 2; "counting the matches, not the trades"];
    .qunit.assertEquals[first exec pnl from r; 9000000f; "and summing their P&L"]};

.qt.qf.exec.allocation.test_unrealized_marks_what_is_still_open:{[t]
    left:.qf.exec.residual[.qt.qf.exec.allocation.mk_two_lots[];`fifo];
    r:.qf.exec.unrealized[left; enlist[`EURUSD]!enlist 5.0];
    .qunit.assertEquals[exec unrealized_pnl from r; enlist 3000000f;
        "the open 1mm lot at 2.0, marked at 5.0"]};

/ ------------------------------------------------------- THE REGISTRY

.qt.qf.exec.allocation.test_a_desk_can_register_its_own_method:{[t]
    / The point of the open/pick factoring: a new method is two existing
    / pieces and a name, with no change to the engine.
    .qf.exec.define[`alloctest_second; `open`pick`why!(.qf.exec.append_lot; {[lots] 1}; "the second lot")];
    trades:.qt.qf.exec.allocation.mk_two_lots[];
    .qunit.assertEquals[exec open_id from .qf.exec.allocate[trades;`alloctest_second]; enlist 1;
        "the custom pick chose the lot it said it would"];
    .qunit.assertTrue[`alloctest_second in .qf.exec.defined[];
        "and the method shows up in the registry"]};

.qt.qf.exec.allocation.test_why_is_optional_and_always_stored:{[t]
    .qf.exec.define[`alloctest_nowhy; `open`pick!(.qf.exec.append_lot; .qf.exec.pick_first)];
    .qunit.assertEquals[.qf.exec.def[`alloctest_nowhy]`why; "";
        "a method registered without a description still has the key, so every stored method is the same shape"]};

.qt.qf.exec.allocation.test_a_malformed_method_is_refused_at_registration:{[t]
    .qunit.assertThrows[.qf.exec.require_method; enlist[`open]!enlist .qf.exec.append_lot;
        "*is missing*"; "a method without pick is refused"];
    .qunit.assertThrows[.qf.exec.require_method; `open`pick`extra!(.qf.exec.append_lot;.qf.exec.pick_first;1);
        "*unknown matching method key*"; "an unrecognised key is a typo, not an extension point"];
    .qunit.assertThrows[.qf.exec.require_method; `open`pick!(.qf.exec.append_lot;42);
        "*must both be functions*"; "pick has to be a function"];
    .qunit.assertThrows[.qf.exec.require_method; 42; "*must be a dictionary*"; "and the method has to be a dict"]};

.qt.qf.exec.allocation.test_an_unregistered_method_names_what_is_available:{[t]
    .qunit.assertThrows[.qf.exec.def; `nonesuch; "*not a registered matching method*";
        "looking up a method that does not exist says so"]};

/ ------------------------------------------------------------- REFUSALS

.qt.qf.exec.allocation.test_a_missing_column_is_named:{[t]
    .qunit.assertThrows[.qf.exec.allocate[;`fifo]; ([] time:enlist 2026.01.01D09:00:00; sym:enlist `EURUSD);
        "*trades is missing required column(s)*"; "the trades table has to carry the columns the engine reads"]};

.qt.qf.exec.allocation.test_an_unknown_option_is_refused:{[t]
    .qunit.assertThrows[.qf.exec.allocate[.qt.qf.exec.allocation.mk_two_lots[];]; `method`filter!(`fifo;.qf.exec.all_rows);
        "*unknown option*"; "a mistyped option that silently did nothing would be worse than an error"]};

.qt.qf.exec.allocation.test_a_non_function_filter_is_refused:{[t]
    .qunit.assertThrows[.qf.exec.allocate[.qt.qf.exec.allocation.mk_two_lots[];]; `method`where!(`fifo;`EURUSD);
        "*must each be a function*"; "a filter is a function, even when by_cols wrote it"]};

.qt.qf.exec.allocation.test_opts_must_be_a_dict_or_a_method_name:{[t]
    .qunit.assertThrows[.qf.exec.allocate[.qt.qf.exec.allocation.mk_two_lots[];]; "fifo";
        "*dictionary of options*"; "a string is neither"]};

.qt.qf.exec.allocation.test_trades_must_be_a_table:{[t]
    .qunit.assertThrows[.qf.exec.allocate[;`fifo]; enlist[`sym]!enlist `EURUSD;
        "*must be a table*"; "one trade is a one-row table, not a dict"]};

/ ----------------------------------------------------------- EMPTY BOOK

.qt.qf.exec.allocation.test_no_trades_gives_an_empty_ledger_of_the_right_shape:{[t]
    trades:0#.qt.qf.exec.allocation.mk_two_lots[];
    r:.qf.exec.run[trades;`fifo];
    .qunit.assertEmpty[r`matches; "no trades, no matches"];
    .qunit.assertEmpty[r`residual; "and nothing open"];
    .qunit.assertTrue[all `sym`open_id`close_id`qty`pnl in cols r`matches;
        "but the ledger still has its columns, so a downstream select does not fail on an empty day"]};

.qt.qf.exec.allocation.test_a_universe_that_excludes_everything_is_the_empty_book:{[t]
    r:.qf.exec.allocate[.qt.qf.exec.allocation.mk_two_lots[];`method`universe!(`fifo;.qf.exec.by_cols[enlist[`sym]!enlist `NOPE])];
    .qunit.assertEmpty[r; "filtering the universe down to nothing matches nothing"]};

/ ------------------------------------------------------- EMPTY BY (#1145)

.qt.qf.exec.allocation.mk_by_empty_trades:{[]
    ([] time:2026.01.01D09:00:00 2026.01.01D10:00:00 2026.01.01D11:00:00;
        sym:3#`EURUSD; side:1 1 -1; size:3#1000000f; price:1.10 1.12 1.15)}

.qt.qf.exec.allocation.test_an_empty_by_is_one_book_not_one_bucket_per_trade:{[t]
    o:`method`by!(`fifo;`symbol$());
    r:.qf.exec.run[.qt.qf.exec.allocation.mk_by_empty_trades[];o];
    .qunit.assertEquals[count r`matches; 1; "the sell matched the first buy"];
    .qunit.assertEquals[first exec pnl from r`matches; 50000f; "(1.15-1.10) * 1e6"];
    .qunit.assertEquals[count r`residual; 1; "one lot left"];
    .qunit.assertEquals[first exec price from r`residual; 1.12; "the second buy"]};

.qt.qf.exec.allocation.test_an_empty_by_with_an_opening_table_does_not_mismatch:{[t]
    op:([] qty:enlist 1000000f; price:enlist 1.10; side:enlist 1);
    tr:([] time:2026.01.01D09:00:00 2026.01.01D11:00:00; sym:2#`EURUSD;
        side:1 -1; size:2#1000000f; price:1.12 1.15);
    r:.qf.exec.run[tr;`method`by`opening!(`fifo;`symbol$();op)];
    .qunit.assertEquals[first exec pnl from r`matches; 50000f; "the carried-in lot closes first"];
    .qunit.assertEquals[first exec price from r`residual; 1.12; "the day's buy is left"]};

/ #2532: a carried-in lot with a null or negative qty, or a null price, was
/ matched as if it were a position.
.qt.qf.exec.allocation.test_an_opening_lot_needs_a_positive_qty_and_a_price:{[t]
    tr:([] time:enlist 2026.01.01D09:00:00; sym:enlist `EURUSD; side:enlist -1; size:enlist 1000000f; price:enlist 1.2);
    op:([] sym:enlist `EURUSD; qty:enlist 1000000f; price:enlist 1.1; side:enlist 1);
    f:{[tr;op] .qf.exec.run[tr;`method`opening!(`fifo;op)]}[tr];
    .qunit.assertThrows[f;update qty:0n from op;"allocate: every opening lot needs a positive qty*";"a null qty does not close every sell forever"];
    .qunit.assertThrows[f;update qty:-1e6 from op;"allocate: every opening lot needs a positive qty*";"a negative qty does not turn a sell into a 2e6 short"];
    .qunit.assertThrows[f;update price:0n from op;"allocate: every opening lot needs a positive qty*";"a null price books no null P&L"];
    .qunit.assertEquals[exec first pnl from (f op)`matches;100000f;"a good lot still closes"]};

/ #2530: a `by without sym put every sym in one queue, so a USDJPY sell
/ closed a EURUSD buy at 150 and booked 1.489e8.
.qt.qf.exec.allocation.test_a_by_without_sym_refuses_more_than_one_sym:{[t]
    tr:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00; sym:`EURUSD`USDJPY; side:1 -1; size:2#1000000f; price:1.10 150.0);
    .qunit.assertThrows[.qf.exec.allocate[tr;];`method`by!(`fifo;`symbol$());"allocate: a `by without sym would match EURUSD, USDJPY*";"an empty by does not cross pairs"];
    .qunit.assertThrows[.qf.exec.allocate[update strategy:`a from tr;];`method`by!(`fifo;enlist `strategy);"allocate: a `by without sym*";"nor does a by of strategy alone"];
    op:([] sym:enlist `USDJPY; qty:enlist 1000000f; price:enlist 150.0; side:enlist 1);
    .qunit.assertThrows[.qf.exec.allocate[1#tr;];`method`by`opening!(`fifo;`symbol$();op);"allocate: a `by without sym*";"nor an opening lot of another sym"];
    one:.qf.exec.allocate[tr;`method`by`universe!(`fifo;`symbol$();.qf.exec.by_cols[enlist[`sym]!enlist `EURUSD])];
    .qunit.assertEmpty[one;"a universe of one sym still matches under an empty by"]};

.qt.qf.exec.allocation.test_a_fractionally_closed_lot_leaves_no_residual:{[t]
    tr:{([] time:2026.10.13D10:00:00.000000000+(0D00:01*til count x); sym:(count x)#`BTCUSD;
        side:y; size:x; price:60000f+(1000f*til count x))};
    short_close:.qf.exec.residual[tr[0.3 0.1 0.2;1 -1 -1];`fifo];
    .qunit.assertEquals[count short_close; 0; "buy 0.3, sell 0.1 and 0.2 opens no 2.8e-17 short lot"];
    long_close:.qf.exec.residual[tr[0.1 0.2 0.3;1 1 -1];`fifo];
    .qunit.assertEquals[count long_close; 0; "buy 0.1 and 0.2, sell 0.3 leaves no 5.6e-17 long lot"]};

/ #2381: an opening lot's side was checked but a trade's was not, so a side
/ of 2 or null closed a long lot as if it were a sell and booked P&L.
.qt.qf.exec.allocation.test_a_trade_side_outside_plus_minus_one_is_refused:{[t]
    tr:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00; sym:`EURUSD`EURUSD; side:1 2; size:1000000 400000f; price:1.10 1.15);
    .qunit.assertThrows[.qf.exec.allocate[;`fifo];tr;"allocate: side must be 1 or -1, got 1 other";"side 2 is refused, not booked as a sell"];
    .qunit.assertThrows[.qf.exec.allocate[;`fifo];update side:1 0N from tr;"allocate: side must be 1 or -1, got 1 other";"a null side is refused"];
    .qunit.assertThrows[.qf.exec.allocate[;`fifo];update side:0N 1 from tr;"allocate: side must be 1 or -1, got 1 other";"nor opens a lot with no side"]};

.qt.qf.exec.allocation.test_a_trade_with_a_null_size_or_price_is_refused:{[t]
    tr:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00; sym:`EURUSD`EURUSD; side:1 -1; size:1000000 400000f; price:1.10 1.15);
    .qunit.assertThrows[.qf.exec.allocate[;`fifo];update size:1e6 0n from tr;"allocate: 1 trade(s) have a null size*";"a null size is not silently dropped"];
    .qunit.assertThrows[.qf.exec.allocate[;`fifo];update price:1.1 0n from tr;"allocate: 1 trade(s) have a null size*";"a null price books no null P&L"]};

/ #2533: a negative size closed nothing and opened nothing, so both trades
/ vanished from ledger and residual.
.qt.qf.exec.allocation.test_a_trade_with_a_negative_size_is_refused:{[t]
    tr:([] time:2026.01.01D09:00:00 2026.01.01D10:00:00; sym:`EURUSD`EURUSD; side:1 -1; size:2#-1000000f; price:1.0 1.2);
    .qunit.assertThrows[.qf.exec.run[;`fifo];tr;"allocate: 2 trade(s) have a negative size*";"a negative size is refused, not dropped"]};

/ #3266 (#811): matching desk-size fractional lots left a 3e-8 sliver open.
.qt.qf.exec.allocation.test_a_book_closed_at_desk_size_leaves_no_lot:{[t]
    tr:([] time:2026.01.01D09:00:00 2026.01.01D09:01:00 2026.01.01D09:02:00; sym:3#`EURUSD; side:1 1 -1;
        size:100000000.1 200000000.2 300000000.3; price:1.1 1.2 1.15);
    .qunit.assertEquals[count .qf.exec.residual[tr;`fifo];0;"no residue lot"]};

/ #3266: opening lots with a symbol trade_id beside the trades' row-index ids
/ were a bare 'type from the queue's upsert.
.qt.qf.exec.allocation.test_an_opening_lot_typed_unlike_the_trades_is_refused_by_name:{[t]
    tr:([] time:enlist 2026.01.02D10:00:00; sym:enlist `EURUSD; side:enlist -1; size:enlist 1000000f; price:enlist 1.2);
    op:([] sym:enlist `EURUSD; qty:enlist 1000000f; price:enlist 1.1; side:enlist 1; trade_id:enlist `y1; time:enlist 2026.01.01D10:00:00);
    .qunit.assertThrows[.qf.exec.run[tr;];`method`opening!(`fifo;op);
        "allocate: opening's trade_id is type 11h but the trades' is 7h*";"the column and both types are named"];
    .qunit.assertEquals[count (.qf.exec.run[tr;`method`opening!(`fifo;delete trade_id from op)])`matches;1;"an opening lot with no id still matches"]};

/ #3266: a null as_of compared below every time, so every trade was dropped
/ and the book looked flat.
.qt.qf.exec.allocation.test_a_null_as_of_is_refused:{[t]
    tr:([] time:2026.01.01D09:00:00 2026.01.01D11:00:00; sym:2#`EURUSD; side:1 1; size:2#1000000f; price:1.0 2.0);
    .qunit.assertThrows[.qf.exec.position_at[tr;`fifo;];0Np;"allocate: as_of is null*";"position_at"];
    .qunit.assertThrows[.qf.exec.allocate[tr;];`method`as_of!(`fifo;0Np);"allocate: as_of is null*";"allocate"]};

/ #3401 QUANT3-16: the type test stopped at 104h, so a composition (105h) or an
/ iterator's derivative (106-111h) was refused as "not a function".
.qt.qf.exec.allocation.test_a_derived_function_is_accepted_as_a_filter:{[t]
    book:.qt.qf.exec.allocation.mk_two_lots[];
    plain:.qf.exec.allocate[book;`method`where!(`fifo;.qf.exec.all_rows)];
    derived:.qf.exec.allocate[book;`method`where!(`fifo;.qf.exec.all_rows/)];
    .qunit.assertEquals[derived;plain;"a derivative filter (107h) works as the lambda does"];
    .qunit.assertTrue[.qf.exec.require_method `open`pick!(.qf.exec.append_lot/;.qf.exec.pick_first);"a derivative open is a function"]};

/ A by_cols key that is not a column is refused by name - before, KDB-X
/ threw a bare 'type and PeachQ returned an empty book (#3388 QUANT3-13).
.qt.qf.exec.allocation.test_by_cols_refuses_an_unknown_column:{[t]
    .qunit.assertThrows[.qf.exec.by_cols[enlist[`venu]!enlist `ebs];
        .qt.qf.exec.allocation.mk_two_lots[];
        "by_cols: venu is not a column of the table*";
        "a misspelt column is named, not silently matched"]};

.qt.qf.exec.allocation.test_allocate_names_a_tape_that_spells_price_the_other_way:{[t]
    tape:([] time:2026.01.01D09 2026.01.01D10; sym:`EURUSD`EURUSD; side:1 -1; size:2#1e6; trade_price:1.0 2.0);
    .qunit.assertThrows[.qf.exec.allocate[;`fifo];tape;"allocate: the fills carry trade_price but not price*";"the other spelling named (#3201 QUANT2-18)"]};


.qt.qf.exec.allocation.test_an_opening_lot_with_a_float_side_seeds_a_long_sided_book:{[t]
    at:([] time:2026.01.01D09:00 2026.01.01D10:00; sym:2#`EURUSD; side:-1 -1; size:1e6 5e5; price:1.1 1.2);
    op:([] sym:enlist `EURUSD; qty:enlist 1e6; price:enlist 1.0; side:enlist 1f);
    r:.qf.exec.run[at;`method`opening!(`fifo;op)];
    .qunit.assertEquals[(r[`matches]`open_side;first r[`residual]`qty);(enlist 1;5e5);"the carried long lot is closed by the first sell, the rest opens short (#3519)"];
    .qunit.assertEquals[type r[`residual]`side;7h;"and the queue keeps the trades' side type"]};

/ #3538 QL-3: a group_cols without sym added different pairs and a long to a short into one qty/avg_price/pnl.
.qt.qf.exec.allocation.test_a_rollup_without_sym_over_several_syms_is_refused:{[t]
    tr:([] time:2026.01.01D09:00:00+0D01*til 4; sym:`EURUSD`EURUSD`GBPUSD`GBPUSD; side:1 -1 -1 1; size:4#1e6; price:1.10 1.20 1.30 1.25);
    / hand: EURUSD long closed at +0.10*1e6 = 100000; GBPUSD short closed at +0.05*1e6 = 50000
    led:.qf.exec.allocate[tr;`fifo];
    s:`sym xasc 0!.qf.exec.summary[led;`sym];
    .qunit.assertEquals[s`pnl;100000 50000f;"per sym, each pair's own P&L"];
    .qunit.assertThrows[.qf.exec.summary[led;];enlist `side;"summary: group_cols without sym would add*";"the 150000 total of two pairs is not a P&L"];
    lots:.qf.exec.residual[tr 0 2;`fifo];
    / hand: EURUSD long 1e6 at 1.10; GBPUSD short 1e6 at 1.30 - netting them reads 0
    .qunit.assertEquals[(exec qty from 0!.qf.exec.position[lots;`sym]);1000000 -1000000f;"signed qty per sym (1e6 long, 1e6 short)"];
    .qunit.assertThrows[.qf.exec.position[lots;];`side;"position: group_cols without sym would add*";"a 0 net qty of two pairs"];
    .qunit.assertThrows[.qf.exec.position[lots;];();"position: group_cols without sym would add*";"an empty group_cols is one book, and this one holds two pairs"];
    one:.qf.exec.position[lots where lots[`sym]=`EURUSD;()];
    .qunit.assertEquals[first one`qty;1000000f;"one pair under an empty group_cols is one book"]};

.qt.qf.exec.allocation.test_a_null_time_trade_is_refused:{[t]
    tr:([] time:2026.01.01D09:00:00.000000000 0Np; sym:2#`EURUSD; side:1 -1; size:2#1000000f; price:1.0 2.0);
    .qunit.assertThrows[.qf.exec.allocate[;`fifo];tr;"*null or infinite time*";"null time"];
    .qunit.assertThrows[.qf.exec.allocate[;`fifo];update time:0Wp from tr;"*null or infinite time*";"infinite time"]};

.qt.qf.exec.allocation.test_a_group_column_named_like_an_output_is_refused_and_a_lots_column_named_marks_marks:{[t]
    trades:.qt.qf.exec.allocation.mk_flat[],.qt.qf.exec.allocation.mk_two_lots[];
    lots:.qf.exec.residual[trades;`fifo];
    .qunit.assertThrows[.qf.exec.position[update qty:1 from lots;];`qty;"position: group column(s) qty would collide*";"position refuses an output name as a group column"];
    .qunit.assertThrows[.qf.exec.summary[.qf.exec.allocate[trades;`fifo];];`matches;"summary: group column(s) matches would collide*";"summary refuses an output name as a group column"];
    m:update marks:`x from lots;
    .qunit.assertEquals[(.qf.exec.unrealized[m;enlist[`EURUSD]!enlist 2.0])`mark_price;(count m)#2f;"a lots column named marks does not shadow the dict"]};

.qt.qf.exec.allocation.test_unrealized_reads_keyed_lots_as_rows:{[t]
    left:.qf.exec.residual[([] time:enlist 2026.01.01D09:00:00; sym:enlist `EURUSD; side:enlist 1; size:enlist 1000000f; price:enlist 1.0);`fifo];
    r:.qf.exec.unrealized[`sym xkey left;enlist[`EURUSD]!enlist 2.0];
    .qunit.assertEquals[exec unrealized_pnl from r;enlist 1000000f;"keyed lots"]};
