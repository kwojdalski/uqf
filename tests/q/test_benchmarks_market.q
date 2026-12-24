// test_benchmarks_market.q - tests for src/execution/benchmarks_market.q: the previous trade, the mid at the trade,
// the session and volume-bucket VWAP, the fixing and the next open (#3067). Values are worked by hand in the comment
// above each; the shared fixtures are in test_benchmarks.q.

.qt.qf.exec.benchmarks_market.test_prev_trade_is_the_latest_public_print_strictly_before_the_trade:{[t]
    tape:.qt.qf.exec.benchmarks.rows[0 1 3;1.0999 1.1002 1.1004;1e6 1e6 1e6;1 1 1];
    m:enlist[`trades]!enlist tape;
    judged:.qt.qf.exec.benchmarks.rows[0 1 3;1.2 1.2 1.2;1e6 1e6 1e6;1 1 1];
    / at second 0 nothing is before; at second 1 the print at 0 (1.0999) - the print at 1 is the trade itself; at 3 the print at 1
    .qunit.assertEquals[.qf.exec.bench_prev_trade[judged;m;::];0n 1.0999 1.1002;"strictly before, never itself"];
    / at second 100 the last print (second 3) is 97 seconds old: stale, so null; with a wider max_age it stands
    late:.qt.qf.exec.benchmarks.trade[100;1.2;1e6;1];
    .qunit.assertTrue[null first .qf.exec.bench_prev_trade[late;m;::];"older than max_age is no benchmark"];
    .qunit.assertEquals[.qf.exec.bench_prev_trade[late;m;enlist[`max_age]!enlist 0D00:02];enlist 1.1004;"unless the caller allows it"]};

.qt.qf.exec.benchmarks_market.test_prev_trade_stays_within_the_instrument_and_optionally_the_venue:{[t]
    tape:([] time:.qt.qf.exec.benchmarks.at 0 1 2; sym:`EURUSD`GBPUSD`EURUSD; venue:`a`a`b; price:1.1 1.3 1.2; size:3#1e6; side:3#1);
    m:enlist[`trades]!enlist tape;
    judged:([] time:enlist .qt.qf.exec.benchmarks.at 3; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.15; size:enlist 1e6; side:enlist 1);
    / the latest EURUSD print is the one at second 2 (venue b, 1.2); GBPUSD's 1.3 is another instrument
    .qunit.assertEquals[.qf.exec.bench_prev_trade[judged;m;::];enlist 1.2;"any venue of the instrument"];
    / on the trade's own venue (a) only the print at second 0 is before: 1.1
    .qunit.assertEquals[.qf.exec.bench_prev_trade[judged;m;enlist[`same_venue]!enlist 1b];enlist 1.1;"or its own venue's"];
    nulled:update price:0n from tape where time=.qt.qf.exec.benchmarks.at 2;
    .qunit.assertEquals[.qf.exec.bench_prev_trade[judged;enlist[`trades]!enlist nulled;::];enlist 1.1;"a print with no price is not a previous trade: the one before it"]};

.qt.qf.exec.benchmarks_market.test_mid_at_trade_reads_the_book_in_force_and_never_one_after:{[t]
    book:.qt.qf.exec.benchmarks.book[0 2;1.1 1.2];
    m:enlist[`book]!enlist book;
    judged:.qt.qf.exec.benchmarks.rows[1 2 3;3#1.15;3#1e6;3#1];
    / second 1: the book of second 0 (1.1) - the 1.2 at second 2 is the future; second 2: 1.2 (a book stamped at the trade counts); second 3: 1.2
    .qunit.assertEquals[.qf.exec.bench_mid_at_trade[judged;m;::];1.1 1.2 1.2;"the latest at or before"];
    / lag 1s: read at second 0, 1, 2: 1.1 1.1 1.2
    .qunit.assertEquals[.qf.exec.bench_mid_at_trade[judged;m;enlist[`lag]!enlist 0D00:00:01];1.1 1.1 1.2;"lag reads earlier still"];
    / second 20: the book of second 2 is 18 seconds old
    .qunit.assertTrue[null first .qf.exec.bench_mid_at_trade[.qt.qf.exec.benchmarks.trade[20;1.15;1e6;1];m;::];"a stale book is not the market now"];
    / before the first book there is none
    early:update time:time-10000000000 from .qt.qf.exec.benchmarks.trade[0;1.15;1e6;1];
    .qunit.assertTrue[null first .qf.exec.bench_mid_at_trade[early;m;::];"no book yet: null"];
    other:update sym:`GBPUSD from .qt.qf.exec.benchmarks.trade[1;1.15;1e6;1];
    .qunit.assertTrue[null first .qf.exec.bench_mid_at_trade[other;m;::];"another instrument has no book here"]};

.qt.qf.exec.benchmarks_market.test_session_vwap_is_the_size_weighted_price_of_the_instruments_session:{[t]
    / EURUSD on 09-17: 1e6 at 1.1 and 3e6 at 1.2: (1.1e6+3.6e6)/4e6 = 1.175; GBPUSD and the next day's print are not in it
    tape:([] time:2026.09.17D09:00:00.000000000 2026.09.17D11:00:00.000000000 2026.09.17D10:00:00.000000000 2026.09.18D10:00:00.000000000; sym:`EURUSD`EURUSD`GBPUSD`EURUSD; price:1.1 1.2 1.3 1.5; size:1e6 3e6 1e6 1e6);
    m:enlist[`trades]!enlist tape;
    judged:.qt.qf.exec.benchmarks.rows[1 2;1.0 1.0;1e6 1e6;1 1];
    .qt.support.assertApprox[.qf.exec.bench_session_vwap[judged;m;::];2#1.175;1e-12;"the day's VWAP, the same for every trade of the day"];
    next_day:update time:time+86400000000000 from .qt.qf.exec.benchmarks.trade[1;1.0;1e6;1];
    .qunit.assertEquals[.qf.exec.bench_session_vwap[next_day;m;::];enlist 1.5;"the next day has its own"];
    / a print without a price drops out of both sums: (1.1+1.2)/2 = 1.15
    holed:([] time:.qt.qf.exec.benchmarks.at 0 1 2; sym:3#`EURUSD; price:1.1 0n 1.2; size:1e6 5e6 1e6);
    .qt.support.assertApprox[.qf.exec.bench_session_vwap[judged;enlist[`trades]!enlist holed;::];2#1.15;1e-12;"a null price takes its size with it"];
    .qunit.assertEquals[.qf.exec.bench_session_vwap[judged;enlist[`trades]!enlist 0#tape;::];(count judged)#0n;"no tape, no benchmark"];
    .qunit.assertEquals[.qf.exec.bench_session_vwap[update sym:`USDJPY from judged;m;::];(count judged)#0n;"an instrument with no prints"]};

.qt.qf.exec.benchmarks_market.test_session_vwap_can_be_causal_and_can_roll_at_a_session_start:{[t]
    tape:([] time:2026.09.17D09:00:00.000000000 2026.09.17D11:00:00.000000000; sym:2#`EURUSD; price:1.1 1.2; size:1e6 3e6);
    m:enlist[`trades]!enlist tape;
    judged:update time:2026.09.17D10:00:00.000000000 from .qt.qf.exec.benchmarks.trade[0;1.0;1e6;1];
    / hindsight: the whole day, 1.175; causal: only the print at 09:00 is before the trade at 10:00: 1.1
    .qt.support.assertApprox[.qf.exec.bench_session_vwap[judged;m;::];enlist 1.175;1e-12;"the whole session"];
    .qunit.assertEquals[.qf.exec.bench_session_vwap[judged;m;enlist[`causal]!enlist 1b];enlist 1.1;"only what had traded"];
    / a session that rolls at 17:00: a print at 16:00 and one at 18:00 are in two sessions
    evening:([] time:2026.09.17D16:00:00.000000000 2026.09.17D18:00:00.000000000; sym:2#`EURUSD; price:1.1 1.2; size:1e6 3e6);
    rolled:`session_start`causal!(0D17:00;0b);
    at_16:update time:2026.09.17D16:30:00.000000000 from judged;
    at_19:update time:2026.09.17D19:00:00.000000000 from judged;
    .qunit.assertEquals[.qf.exec.bench_session_vwap[at_16;enlist[`trades]!enlist evening;rolled];enlist 1.1;"before the roll: the session of the 16:00 print"];
    .qunit.assertEquals[.qf.exec.bench_session_vwap[at_19;enlist[`trades]!enlist evening;rolled];enlist 1.2;"after it: the next session's"];
    .qunit.assertThrows[{[x] .qf.exec.bench_session_vwap[x;::;enlist[`session_start]!enlist 1D]};judged;"bench_session_vwap: param session_start must be a time of day*";"a start that is a whole day"]};

.qt.qf.exec.benchmarks_market.test_bucket_vwap_cuts_the_tape_by_traded_volume:{[t]
    / sizes 1 3 1 1 at prices 1 2 3 4, a bucket of 2: the volume before each trade is 0 1 4 5, so buckets 0 0 2 2
    tape:.qt.qf.exec.benchmarks.tape[0 1 2 3;1 2 3 4f;1 3 1 1f];
    m:enlist[`trades]!enlist tape;
    p:enlist[`bucket]!enlist 2f;
    judged:.qt.qf.exec.benchmarks.rows[0 1 2 3 10;5#1.0;5#1e6;5#1];
    / bucket 0: (1*1 + 2*3)/4 = 1.75; bucket 2: (3*1 + 4*1)/2 = 3.5; the trade at second 10 follows 6 of volume: bucket 3,
    / nothing in it yet, so it reads bucket 2, the last with prints (#3401)
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;m;p];1.75 1.75 3.5 3.5 3.5;"each trade in the VWAP of its volume bucket"];
    .qunit.assertThrows[{[x] .qf.exec.bench_bucket_vwap[x;::;::]};judged;"bench_bucket_vwap: param bucket must be a positive number (a null is refused)";"the bucket is required"];
    .qunit.assertThrows[{[x] .qf.exec.bench_bucket_vwap[x;::;enlist[`bucket]!enlist -1f]};judged;"bench_bucket_vwap: param bucket must be a positive number*";"and positive"];
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;::;p];(count judged)#0n;"no tape, no bucket"];
    other:update sym:`GBPUSD from judged;
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[other;m;p];(count other)#0n;"an instrument that never traded"]};

.qt.qf.exec.benchmarks_market.test_bucket_vwap_keeps_instruments_apart:{[t]
    tape:([] time:.qt.qf.exec.benchmarks.at 0 1 2 3; sym:`EURUSD`GBPUSD`EURUSD`GBPUSD; price:1.0 5.0 2.0 7.0; size:4#1f);
    m:enlist[`trades]!enlist tape;
    judged:([] time:.qt.qf.exec.benchmarks.at 2 3; sym:`EURUSD`GBPUSD; venue:2#`a; price:2#1.0; size:2#1f; side:2#1);
    / a bucket of 2 holds each instrument's own two prints: EURUSD (1+2)/2 = 1.5, GBPUSD (5+7)/2 = 6
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;m;enlist[`bucket]!enlist 2f];1.5 6f;"volume time is per instrument"]};

.qt.qf.exec.benchmarks_market.test_fixing_reads_the_price_at_the_fixing_of_the_trades_day:{[t]
    / EURUSD mid 1.1050 at 15:59:58, 1.1060 at 16:00:03 (after the fix), and the next day 1.2 at 15:59:59
    book:([] time:2026.09.17D15:59:58.000000000 2026.09.17D16:00:03.000000000 2026.09.18D15:59:59.000000000; sym:3#`EURUSD; mid:1.1050 1.1060 1.2);
    m:enlist[`book]!enlist book;
    judged:update time:2026.09.17D10:00:00.000000000 2026.09.18D10:00:00.000000000 from .qt.qf.exec.benchmarks.rows[0 1;1.1 1.1;1e6 1e6;1 1];
    p:enlist[`fixing]!enlist 0D16:00;
    / the fix of the 17th: the book at 15:59:58 (2 seconds old); the 18th's own
    .qunit.assertEquals[.qf.exec.bench_fixing[judged;m;p];1.105 1.2;"each trade is read at its own day's fix"];
    / a book 10 minutes old at the fix is no fix
    old:enlist[`book]!enlist update time:2026.09.17D15:50:00.000000000 from 1#book;
    .qunit.assertTrue[null first .qf.exec.bench_fixing[judged;old;p];"nothing fresh at the fix: null"];
    .qunit.assertEquals[.qf.exec.bench_fixing[1#judged;old;p,enlist[`max_age]!enlist 0D00:15];enlist 1.105;"unless the caller widens max_age"];
    / source trade reads the tape instead: a print of 1.0 at 15:59:59.5
    tape:([] time:enlist 2026.09.17D15:59:59.500000000; sym:enlist `EURUSD; price:enlist 1.0; size:enlist 1e6);
    .qunit.assertEquals[.qf.exec.bench_fixing[1#judged;enlist[`trades]!enlist tape;`fixing`source!(0D16:00;`trade)];enlist 1.0;"the last print at the fix"];
    .qunit.assertTrue[null first .qf.exec.bench_fixing[1#judged;::;p];"no book at all"]};

.qt.qf.exec.benchmarks_market.test_fixing_refuses_a_fixing_that_is_not_a_time_of_day:{[t]
    judged:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    .qunit.assertThrows[{[x] .qf.exec.bench_fixing[x;::;::]};judged;"bench_fixing: param fixing must be a time of day*";"a fixing is required"];
    .qunit.assertThrows[{[x] .qf.exec.bench_fixing[x;::;enlist[`fixing]!enlist 1D]};judged;"bench_fixing: param fixing must be a time of day*";"a day is not a time of day"];
    .qunit.assertThrows[{[x] .qf.exec.bench_fixing[x;::;`fixing`source!(0D16:00;`vwap)]};judged;"bench_fixing: param source must be one of mid, trade";"an unknown source"]};

.qt.qf.exec.benchmarks_market.test_next_open_is_the_first_price_of_the_next_session_if_it_opens_in_time:{[t]
    tape:([] time:2026.09.18D00:00:30.000000000 2026.09.18D00:01:00.000000000 2026.09.19D00:20:00.000000000; sym:3#`EURUSD; price:1.1010 1.1020 1.3; size:3#1e6);
    m:enlist[`trades]!enlist tape;
    judged:update time:2026.09.17D10:00:00.000000000 2026.09.18D10:00:00.000000000 from .qt.qf.exec.benchmarks.rows[0 1;1.1 1.1;1e6 1e6;1 1];
    / the 17th's next open is the 18th at 00:00: the first print, 00:00:30 (1.1010); the 18th's is the 19th: first print 00:20 is 20 minutes late, over the 5
    .qunit.assertEquals[.qf.exec.bench_next_open[judged;m;::];1.101 0n;"the open, or null when the session opened without a print"];
    .qunit.assertEquals[.qf.exec.bench_next_open[judged;m;enlist[`open_within]!enlist 0D00:30];1.101 1.3;"unless the caller allows a late open"]};

.qt.qf.exec.benchmarks_market.test_next_open_follows_a_session_that_rolls_and_reads_either_source:{[t]
    / a session rolling at 17:00: a trade at 16:00 belongs to the session ending that evening, whose NEXT open is at 17:00
    book:([] time:2026.09.17D17:00:10.000000000 2026.09.18D17:00:10.000000000; sym:2#`EURUSD; mid:1.5 1.6);
    judged:update time:2026.09.17D16:00:00.000000000 2026.09.17D18:00:00.000000000 from .qt.qf.exec.benchmarks.rows[0 1;1.1 1.1;1e6 1e6;1 1];
    p:`session_start`source!(0D17:00;`mid);
    / the trade at 16:00: next session opens 09-17 17:00, first mid 17:00:10 = 1.5; the trade at 18:00 is in the session opened at 17:00; the next opens 09-18 17:00: 1.6
    .qunit.assertEquals[.qf.exec.bench_next_open[judged;enlist[`book]!enlist book;p];1.5 1.6;"the opens of a rolling session"];
    .qunit.assertEquals[.qf.exec.bench_next_open[judged;::;p];(count judged)#0n;"no data, no open"];
    .qunit.assertThrows[{[x] .qf.exec.bench_next_open[x;::;enlist[`source]!enlist `vwap]};judged;"bench_next_open: param source must be one of mid, trade";"an unknown source"];
    .qunit.assertThrows[{[x] .qf.exec.bench_next_open[x;::;enlist[`open_within]!enlist 0D]};judged;"bench_next_open: param open_within must be a positive timespan";"a zero tolerance"]};

.qt.qf.exec.benchmarks_market.test_fixing_and_next_open_require_only_the_columns_of_the_source_they_read:{[t]
    judged:update time:enlist 2026.09.17D10:00:00.000000000 from 1#.qt.qf.exec.benchmarks.rows[0;1.1;1e6;1];
    bare_book:([] time:enlist 2026.09.17D15:59:58.000000000; sym:enlist `EURUSD);
    tape:([] time:enlist 2026.09.17D15:59:59.500000000; sym:enlist `EURUSD; price:enlist 1.0; size:enlist 1e6);
    / the source is trade: the book is not read, so a book without a mid is not refused
    p:`fixing`source!(0D16:00;`trade);
    .qunit.assertEquals[.qf.exec.bench_fixing[judged;`book`trades!(bare_book;tape);p];enlist 1.0;"fixing from the tape, a bare book left alone"];
    / the source is mid: the tape is not read, so a tape without a price is not refused
    bare_tape:([] time:enlist 2026.09.17D15:59:59.500000000; sym:enlist `EURUSD);
    book:([] time:enlist 2026.09.17D15:59:58.000000000; sym:enlist `EURUSD; mid:enlist 1.105);
    .qunit.assertEquals[.qf.exec.bench_fixing[judged;`book`trades!(book;bare_tape);`fixing`source!(0D16:00;`mid)];enlist 1.105;"fixing from the book, a bare tape left alone"];
    / the table that IS read is still checked, by name
    .qunit.assertThrows[{[a] .qf.exec.bench_fixing[a 0;`book`trades!(a 1;a 2);`fixing`source!(0D16:00;`mid)]};(judged;bare_book;tape);"bench_fixing: m.book is missing required column(s) mid";"source mid reads the book"];
    .qunit.assertThrows[{[a] .qf.exec.bench_fixing[a 0;`book`trades!(a 1;a 2);`fixing`source!(0D16:00;`trade)]};(judged;book;bare_tape);"bench_fixing: m.trades is missing required column(s) price*";"source trade reads the tape"];
    / next_open: source trade (the default) reads the tape only; source mid the book only
    open_tape:([] time:enlist 2026.09.18D00:00:30.000000000; sym:enlist `EURUSD; price:enlist 1.101; size:enlist 1e6);
    .qunit.assertEquals[.qf.exec.bench_next_open[judged;`book`trades!(bare_book;open_tape);::];enlist 1.101;"next_open from the tape, a bare book left alone"];
    open_book:([] time:enlist 2026.09.18D00:00:30.000000000; sym:enlist `EURUSD; mid:enlist 1.102);
    bare_open_tape:([] time:enlist 2026.09.18D00:00:30.000000000; sym:enlist `EURUSD);
    .qunit.assertEquals[.qf.exec.bench_next_open[judged;`book`trades!(open_book;bare_open_tape);enlist[`source]!enlist `mid];enlist 1.102;"next_open from the book, a bare tape left alone"];
    .qunit.assertThrows[{[a] .qf.exec.bench_next_open[a 0;`book`trades!(a 1;a 2);enlist[`source]!enlist `mid]};(judged;bare_book;open_tape);"bench_next_open: m.book is missing required column(s) mid";"source mid reads the book"]};

.qt.qf.exec.benchmarks_market.test_the_session_vwap_reads_the_prints_every_vwap_reads:{[t]
    / #3200: the hindsight session VWAP counted a -1e6 correction print (1.1*1e6 + 1.2*1e6 - 1.3*1e6) / 1e6 = 1.0, below
    / every price on the tape, where the causal one, the interval VWAP and the bucket VWAP skip it: 1.15 each
    tape:([] time:2026.09.17D10:00:10.000000000 2026.09.17D10:00:20.000000000 2026.09.17D10:00:30.000000000; sym:3#`EURUSD; venue:3#`a; price:1.10 1.20 1.30; size:1e6 1e6 -1e6; side:1 1 1);
    judged:([] time:enlist 2026.09.17D10:01:00.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.15; size:enlist 1e6; side:enlist 1);
    m:enlist[`trades]!enlist tape;
    .qt.support.assertApprox[.qf.exec.bench_session_vwap[judged;m;::];enlist 1.15;1e-12;"hindsight: a print with no positive size is no print"];
    .qt.support.assertApprox[.qf.exec.bench_session_vwap[judged;m;enlist[`causal]!enlist 1b];enlist 1.15;1e-12;"causal: the same rule"];
    .qunit.assertTrue[null first .qf.exec.bench_session_vwap[judged;enlist[`trades]!enlist update size:0f from tape;::];"no positive size at all: no VWAP"]};

.qt.qf.exec.benchmarks_market.test_next_open_of_a_friday_trade_is_the_next_session_that_traded:{[t]
    / #3200: a session rolling at 17:00 - Friday's 10:00 trade belongs to the session ending Friday 17:00, and the next
    / one (labelled Saturday) has no print; the first print after is Sunday 17:00:30, at the open of Monday's session
    judged:([] time:enlist 2026.09.18D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);
    tape:([] time:2026.09.20D17:00:30.000000000 2026.09.21D00:00:10.000000000; sym:2#`EURUSD; price:1.1010 1.1020);
    m:enlist[`trades]!enlist tape;
    .qunit.assertEquals[.qf.exec.bench_next_open[judged;m;enlist[`session_start]!enlist 0D17:00];enlist 1.101;"Monday's open, the weekend passed over"];
    / a session that traded but opened late is still not an open: the first print after is that session's, 17 hours in
    .qunit.assertTrue[null first .qf.exec.bench_next_open[judged;m;::];"midnight sessions: Sunday's traded at 17:00, no open"]};

/ #3401 QUANT3-5: a trade after a tape whose volume ended exactly on a bucket
/ boundary fell in an empty bucket and was null, though the docstring promised
/ the VWAP of the partial bucket in progress.
.qt.qf.exec.benchmarks_market.test_bucket_vwap_after_a_tape_ending_on_a_boundary_reads_the_last_bucket:{[t]
    tape:.qt.qf.exec.benchmarks.tape[0 1 2 3;1.10 1.11 1.12 1.13;4#1e6];
    judged:.qt.qf.exec.benchmarks.trade[5;1.13;1e6;1];
    p:enlist[`bucket]!enlist 2e6;
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;enlist[`trades]!enlist tape;p];enlist 1.125;"the last bucket with prints"];
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;enlist[`trades]!enlist -1_tape;p];enlist 1.12;"a partial bucket reads what has traded"]};

/ A print larger than a bucket leaves the buckets after it empty: a later trade reads the last bucket that has prints, not null.
.qt.qf.exec.benchmarks_market.test_bucket_vwap_after_a_print_larger_than_a_bucket_reads_the_last_bucket_with_prints:{[t]
    tape:.qt.qf.exec.benchmarks.tape[0 1;1.0 2.0;1 10f];
    judged:.qt.qf.exec.benchmarks.trade[5;2f;1f;1];
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;enlist[`trades]!enlist tape;enlist[`bucket]!enlist 4f];enlist (1f+20f)%11f;"the last bucket with prints: (1*1+10*2)/11"];
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;enlist[`trades]!enlist tape;enlist[`bucket]!enlist 1f];enlist 2f;"a bucket of 1: the 10-lot's own bucket"]};

/ A reference book whose mid is 0 is no price (mid_at_trade nulls it): fixing and next_open read null, not 0.
.qt.qf.exec.benchmarks_market.test_a_zero_mid_is_no_fixing_and_no_next_open:{[t]
    bk:.qt.qf.exec.benchmarks.book[0 2;0 1.1];
    tt:.qt.qf.exec.benchmarks.trade[2;1.1;1e6;1];
    .qunit.assertEquals[.qf.exec.bench_fixing[tt;enlist[`book]!enlist bk;enlist[`fixing]!enlist 0D10:00:01];enlist 0n;"a fixing at a zero mid"];
    nxt:.qt.qf.exec.benchmarks.book[50400 50430;0 1.1];
    .qunit.assertEquals[.qf.exec.bench_next_open[tt;enlist[`book]!enlist nxt;enlist[`source]!enlist `mid];enlist 1.1;"a zero mid is passed over, not the open"]};

/ A trade with no time has no place on the volume clock: null, not the first bucket's VWAP.
.qt.qf.exec.benchmarks_market.test_bucket_vwap_of_a_trade_with_no_time_is_null:{[t]
    tape:.qt.qf.exec.benchmarks.tape[0 1 2 3;1 2 3 4f;4#1f];
    judged:update time:0Np from .qt.qf.exec.benchmarks.trade[2;1.1;1f;1];
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;enlist[`trades]!enlist tape;enlist[`bucket]!enlist 2f];enlist 0n;"null time, null benchmark"]};

/ #3401 QUANT3-14: a timespan vector passed the type check and then threw a
/ bare 'type, where an atom outside the range is refused by name.
.qt.qf.exec.benchmarks_market.test_a_timespan_vector_param_is_refused_by_name:{[t]
    one:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    .qunit.assertThrows[{[x] .qf.exec.bench_fixing[x;::;enlist[`fixing]!enlist 0D16:00 0D17:00]};one;"bench_fixing: param fixing must be a time of day*";"a fixing vector"];
    .qunit.assertThrows[{[x] .qf.exec.bench_session_vwap[x;::;enlist[`session_start]!enlist 0D00:00 0D01:00]};one;"bench_session_vwap: param session_start must be a time of day*";"a session_start vector"];
    .qunit.assertThrows[{[x] .qf.exec.bench_mid_at_trade[x;::;enlist[`lag]!enlist 0D00:00:01 0D00:00:02]};one;"bench_mid_at_trade: param lag must be a timespan, zero or more";"a lag vector"]};

/ A fixing or a session start on a named zone's clock (#3430). The WMR fix is 16:00 London: 16:00 UTC in January (GMT)
/ and 15:00 UTC in July (BST). A UTC time of day read one of them an hour off, and no single atom could price a batch
/ that spans a daylight-saving change.
.qt.qf.exec.benchmarks_market.test_fixing_reads_the_london_fix_on_londons_clock_across_daylight_saving:{[t]
    book:([] time:2026.01.15D15:00 2026.01.15D16:00 2026.07.15D15:00 2026.07.15D16:00; sym:4#`EURUSD; mid:1.0300 1.0310 1.1500 1.1510);
    judged:([] time:2026.01.15D10:00 2026.07.15D10:00; sym:2#`EURUSD; venue:`a`a; price:1.03 1.15; size:2#1e6; side:1 1);
    m:enlist[`book]!enlist book;
    .qunit.assertEquals[.qf.exec.bench_fixing[judged;m;`fixing`fixing_tz!(0D16:00;`$"Europe/London")];1.031 1.15;"16:00 UTC in January, 15:00 UTC in July"];
    .qunit.assertEquals[.qf.exec.bench_fixing[judged;m;enlist[`fixing]!enlist 0D16:00];1.031 1.151;"UTC, the default, is unchanged"];
    / 23:30 UTC on 15 July is 00:30 on the 16th in London: the fix of the 16th, of which the book has nothing
    late:update time:2026.07.15D23:30 from 1#judged;
    .qunit.assertTrue[null first .qf.exec.bench_fixing[late;m;`fixing`fixing_tz!(0D16:00;`$"Europe/London")];"the trade's date is London's"]};

.qt.qf.exec.benchmarks_market.test_fixing_refuses_an_unknown_zone_or_a_date_before_its_daylight_rule:{[t]
    judged:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    .qunit.assertThrows[{[x] .qf.exec.bench_fixing[x;::;`fixing`fixing_tz!(0D16:00;`$"Asia/Tokyo")]};judged;"bench_fixing: param fixing_tz must be one of UTC, Europe/London, America/New_York";"a zone without a written rule"];
    old:update time:2006.07.03D10:00 from judged;
    .qunit.assertThrows[{[x] .qf.exec.bench_fixing[x;::;`fixing`fixing_tz!(0D17:00;`$"America/New_York")]};old;"bench_fixing: America/New_York's daylight rule holds only from 2007*";"the US rule before 2007 was another"]};

.qt.qf.exec.benchmarks_market.test_a_session_rolls_at_five_new_york_whatever_the_season:{[t]
    / 17:00 New York is 21:00 UTC in July (EDT): prints at 20:30 (16:30 NY, the 15th's session), 21:30 (the 16th's) and 10:00 on the 16th
    tape:([] time:2026.07.15D20:30 2026.07.15D21:30 2026.07.16D10:00; sym:3#`EURUSD; price:1.0 2.0 3.0; size:3#1f);
    m:enlist[`trades]!enlist tape;
    ny:`session_start`session_tz!(0D17:00;`$"America/New_York");
    judged:([] time:enlist 2026.07.16D09:00; sym:enlist `EURUSD; venue:enlist `a; price:enlist 2.5; size:enlist 1f; side:enlist 1);
    .qunit.assertEquals[.qf.exec.bench_session_vwap[judged;m;ny];enlist 2.5;"the 16th's session: (2 + 3) % 2"];
    .qunit.assertEquals[.qf.exec.bench_session_vwap[judged;m;enlist[`session_start]!enlist 0D22:00];enlist 3f;"22:00 UTC, the winter roll, leaves 21:30 out"];
    before:update time:2026.07.15D20:00 from judged;
    .qunit.assertEquals[.qf.exec.bench_next_open[before;m;ny,enlist[`open_within]!enlist 0D01:00];enlist 2f;"the next session opens at 21:00 UTC, its first print at 21:30"];
    .qunit.assertThrows[{[x;m] .qf.exec.bench_session_vwap[x;m;`session_start`session_tz!(0D17:00;`NYC)]}[;m];judged;"bench_session_vwap: param session_tz must be one of*";"an unknown zone"]};

.qt.qf.exec.benchmarks_market.test_bucket_vwap_cuts_fractional_sizes_by_the_volume_clocks_one_rule:{[t]
    / ten prints of 0.1 against a bucket of 0.1: one print per bucket, though 0.1 added eight times is 0.7999999999999999 (#3500)
    tape:([] time:2026.09.17D10:00:00.000000000+0D00:00:01*til 10; sym:10#`BTCUSD; price:"f"$1+til 10; size:10#0.1);
    judged:update venue:`a, side:1 from tape;
    m:enlist[`trades]!enlist tape;
    .qt.support.assertApprox[.qf.exec.bench_bucket_vwap[judged;m;enlist[`bucket]!enlist 0.1];"f"$1+til 10;1e-12;"one print per bucket"];
    .qt.support.assertApprox[.qf.exec.bench_bucket_vwap[judged;m;enlist[`bucket]!enlist 0.2];1.5 1.5 3.5 3.5 5.5 5.5 7.5 7.5 9.5 9.5;1e-12;"two prints per bucket of 0.2"]};

/ #3538 QL-8: a price or mid of 0 or below was returned as the benchmark.
.qt.qf.exec.benchmarks_market.test_a_non_positive_price_or_mid_is_no_benchmark:{[t]
    / tape 1.1 at second 0, 0 at second 1, -1.1 at second 2: a trade at second 3 reads past both to 1.1, as a null print is skipped
    tape:.qt.qf.exec.benchmarks.rows[0 1 2;1.1 0 -1.1;3#1e6;3#1];
    judged:.qt.qf.exec.benchmarks.rows[enlist 3;enlist 1.2;enlist 1e6;enlist 1];
    .qunit.assertEquals[.qf.exec.bench_prev_trade[judged;enlist[`trades]!enlist tape;::];enlist 1.1;"a zero or negative print is not a trade price"];
    / books: mid 1.1 at second 0, 0 at second 1, -1 at second 2: the book in force is the broken one - null, not 0 or -1
    book:.qt.qf.exec.benchmarks.book[0 1 2;1.1 0 -1];
    two:.qt.qf.exec.benchmarks.rows[1 2;2#1.2;2#1e6;2#1];
    r:.qf.exec.bench_mid_at_trade[two;enlist[`book]!enlist book;::];
    .qunit.assertTrue[all null r;"a zero or negative mid is null"];
    ok:.qf.exec.bench_mid_at_trade[.qt.qf.exec.benchmarks.rows[enlist 0;enlist 1.2;enlist 1e6;enlist 1];enlist[`book]!enlist book;::];
    .qunit.assertEquals[ok;enlist 1.1;"a positive mid still stands"]};

/ A zero or negative price is no price (#3632), for the VWAP as for fixing and prev_trade.
.qt.qf.exec.benchmarks_market.test_a_zero_price_print_is_no_part_of_the_session_vwap:{[t]
    tape:([] time:.qt.qf.exec.benchmarks.at 0 1 2; sym:3#`EURUSD; price:1.1 0 1.2; size:1e6 1e6 3e6);
    judged:.qt.qf.exec.benchmarks.rows[5;1.0;1e6;1];
    m:enlist[`trades]!enlist tape;
    .qt.support.assertApprox[.qf.exec.bench_session_vwap[judged;m;::];enlist 1.175;1e-12;"hindsight: (1.1e6+3.6e6)/4e6"];
    .qt.support.assertApprox[.qf.exec.bench_session_vwap[judged;m;enlist[`causal]!enlist 1b];enlist 1.175;1e-12;"causal: the same"]};

/ hunt 1220 execbench #7: a correction print (negative size) is no trade for the benchmarks that read a print's price, as the VWAPs have it.
/ tape: 1.1 at second 5, a correction at 1.2 at second 9; a trade at second 10 reads 1.1, not the correction's price
.qt.qf.exec.benchmarks_market.test_a_correction_print_is_no_trade_for_prev_trade_fixing_or_next_open:{[t]
    judged:.qt.qf.exec.benchmarks.trade[10;1.1;1e6;1];
    m:enlist[`trades]!enlist .qt.qf.exec.benchmarks.tape[5 9;1.1 1.2;1e6 -1e6];
    .qunit.assertEquals[.qf.exec.bench_prev_trade[judged;m;::];enlist 1.1;"prev_trade skips the correction"];
    .qunit.assertEquals[.qf.exec.bench_fixing[judged;m;`fixing`source!(0D10:00:09.5;`trade)];enlist 1.1;"and so does a fixing read off trades"];
    / next day: a correction at 1.3 opens the session at 00:00:10, the first trade is 1.1 at 00:00:30
    nxt:([] time:2026.09.18D00:00:10 2026.09.18D00:00:30; sym:`EURUSD; venue:`a; price:1.3 1.1; size:-1e6 1e6; side:1);
    .qunit.assertEquals[.qf.exec.bench_next_open[judged;enlist[`trades]!enlist nxt;::];enlist 1.1;"and the next open"];
    / a print with a null size is no correction: it is still the previous trade
    nulled:.qt.qf.exec.benchmarks.tape[5 9;1.1 1.2;1e6 0n];
    .qunit.assertEquals[.qf.exec.bench_prev_trade[judged;enlist[`trades]!enlist nulled;::];enlist 1.2;"a null size is kept"]};

/ hunt 1220 execbench #1: an infinite mid is no more a mid than a zero one.
.qt.qf.exec.benchmarks_market.test_an_infinite_mid_is_no_mid_at_trade:{[t]
    judged:.qt.qf.exec.benchmarks.trade[1;1.2;1e6;1];
    .qunit.assertTrue[all null .qf.exec.bench_mid_at_trade[judged;enlist[`book]!enlist .qt.qf.exec.benchmarks.book[enlist 0;enlist 0w];::];"null, not 0w"]};

/ A print with no usable price or no size takes no part in a bucket's VWAP, so it does not make its bucket one that has
/ prints: a trade after a tape that ends on such a print is judged against the last bucket with a real one, not null.
.qt.qf.exec.benchmarks_market.test_bucket_vwap_skips_unusable_prints_when_it_finds_the_last_bucket:{[t]
    p:enlist[`bucket]!enlist 2f;
    judged:.qt.qf.exec.benchmarks.rows[enlist 3;enlist 1.0;enlist 1e6;enlist 1];
    / volume before the prints 0 1 2: buckets 0 0 1; bucket 1 holds only the unusable print, so bucket 0's (1+2)/2 stands
    zero_size:enlist[`trades]!enlist .qt.qf.exec.benchmarks.tape[0 1 2;1 2 2f;1 1 0f];
    unpriced:enlist[`trades]!enlist .qt.qf.exec.benchmarks.tape[0 1 2;1 2 0n;1 1 1f];
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;zero_size;p];enlist 1.5;"a zero-size print closes nothing"];
    .qunit.assertEquals[.qf.exec.bench_bucket_vwap[judged;unpriced;p];enlist 1.5;"an unpriced print closes nothing"]};
