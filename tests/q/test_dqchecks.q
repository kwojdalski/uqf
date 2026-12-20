// test_dqchecks.q - tests for src/market_data/dqchecks.q. Load src/foundation/schema.q,
// src/market_data/microstructure.q, src/market_data/dqchecks.q, tests/lib/qunit.q and
// tests/lib/support.q before this file.


.qt.qf.mkt.dqchecks.mk_quotes_row:{[time;sym;bid0;ask0]
    `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes!(time;sym;enlist bid0;enlist 1000000;enlist ask0;enlist 1000000)};

.qt.qf.mkt.dqchecks.test_check_market_data_quality_flags_a_crossed_book:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.1005;1.1000]);  / bid above ask - crossed
    r:.qf.mkt.check_market_data_quality[quotes;5];
    .qunit.assertEquals[first r`status;`crossed;"bid > ask is a crossed book, not just a wide spread"]};

.qt.qf.mkt.dqchecks.test_check_market_data_quality_flags_a_wide_spread:{[t]
    t0:2026.01.01D00:00:00.000000000;
    / mid ~1.1001, spread = 10000*(1.1010-1.0992)/1.1001 ~= 16.4bps, well past a 5bp threshold
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0992;1.1010]);
    r:.qf.mkt.check_market_data_quality[quotes;5];
    .qunit.assertEquals[first r`status;`wide;"a spread well past max_spread_bps is flagged wide, not crossed"]};

.qt.qf.mkt.dqchecks.test_check_market_data_quality_normal_spread_is_ok:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]);
    r:.qf.mkt.check_market_data_quality[quotes;5];
    .qunit.assertEquals[first r`status;`ok;"a normal 2-pip-ish spread is within a 5bp threshold -> ok"]};

/ #2625: null sorts below every spread and every age, so a null threshold
/ called a 1.8 bps EURUSD book wide and every timed sym stale.
.qt.qf.mkt.dqchecks.test_a_null_threshold_is_refused:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]);
    .qunit.assertThrows[.qf.mkt.check_market_data_quality[quotes;];0n;"check_market_data_quality: max_spread_bps is null*";"a null spread threshold"];
    .qunit.assertThrows[.qf.mkt.check_stale_quotes[quotes;t0+0D00:00:01;];0Nn;"check_stale_quotes: max_age is null*";"a null max_age"]};

/ #546: a side nobody quoted gives a null spread, and q orders a null below
/ every number - so `spreads<0` called a one-sided quote crossed.
.qt.qf.mkt.dqchecks.test_check_market_data_quality_a_one_sided_quote_is_not_crossed:{[t]
    quotes:([] time:enlist 2026.01.01D00:00:00.000000000; sym:enlist `EURUSD;
        bid_prices:enlist enlist 0n; bid_sizes:enlist enlist 0;
        ask_prices:enlist enlist 1.1010; ask_sizes:enlist enlist 1000000);
    r:.qf.mkt.check_market_data_quality[quotes;5];
    .qunit.assertEquals[first r`status;`one_sided;"an ask with no bid is one-sided, not a crossed book"]};

/ #1200: a zero or negative ask is not a price (level_ok), so it is absent -
/ flagged one_sided, never ok.
.qt.qf.mkt.dqchecks.test_check_market_data_quality_a_zero_or_negative_ask_is_not_ok:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`A;1.1;0f]),(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`B;1.27;-1f]),(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`C;1.1;1.1001]);
    r:.qf.mkt.check_market_data_quality[quotes;1000];
    .qunit.assertEquals[(exec sym!status from r)`A`B`C;`one_sided`one_sided`ok;
        "a zero ask and a negative ask are flagged one_sided; a sane book stays ok"]};

.qt.qf.mkt.dqchecks.test_check_market_data_quality_a_quote_with_no_sides_is_one_sided:{[t]
    quotes:([] time:enlist 2026.01.01D00:00:00.000000000; sym:enlist `EURUSD;
        bid_prices:enlist enlist 0n; bid_sizes:enlist enlist 0;
        ask_prices:enlist enlist 0n; ask_sizes:enlist enlist 0);
    r:.qf.mkt.check_market_data_quality[quotes;5];
    .qunit.assertEquals[first r`status;`one_sided;"a pair quoted on neither side is absent, not crossed or wide"]};

.qt.qf.mkt.dqchecks.test_check_market_data_quality_one_sided_rows_do_not_hide_a_real_crossing:{[t]
    / The guard is per row: a crossed row beside a one-sided one is still crossed.
    quotes:([] time:2#2026.01.01D00:00:00.000000000; sym:`EURUSD`GBPUSD;
        bid_prices:(enlist 1.1012;enlist 0n); bid_sizes:(enlist 1000000;enlist 0);
        ask_prices:(enlist 1.1010;enlist 1.2510); ask_sizes:(enlist 1000000;enlist 1000000));
    r:.qf.mkt.check_market_data_quality[quotes;5];
    .qunit.assertEquals[exec sym!status from r;`EURUSD`GBPUSD!`crossed`one_sided;
        "EURUSD's bid through its ask is crossed; GBPUSD's missing bid is only one-sided"]};

.qt.qf.mkt.dqchecks.test_check_market_data_quality_rejects_missing_columns:{[t]
    wrapper:{[q] .qf.mkt.check_market_data_quality[q;5]};
    .qunit.assertThrows[wrapper;([] time:enlist 2026.01.01D00:00:00.000000000; sym:enlist `EURUSD);"*is missing required column*";"missing bid_prices/ask_prices etc -> rejected, not silently misread"]};

.qt.qf.mkt.dqchecks.test_check_stale_quotes_lists_stale_before_ok:{[t]
    / As documented: `stale` first. xasc sorted them alphabetically, ok first.
    t0:2026.01.01D00:00:00.000000000;
    quotes:`sym`time xasc (.qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001];.qt.qf.mkt.dqchecks.mk_quotes_row[t0+0D00:00:09;`GBPUSD;1.2999;1.3001]);
    r:.qf.mkt.check_stale_quotes[quotes;t0+0D00:00:10;0D00:00:05];
    .qunit.assertEquals[r`status;`stale`ok;"the stale EURUSD before the fresh GBPUSD"]};

.qt.qf.mkt.dqchecks.test_check_stale_quotes_flags_a_gap_past_max_age:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:`sym`time xasc (enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]);
    at:t0+0D00:00:10;
    r:.qf.mkt.check_stale_quotes[quotes;at;0D00:00:05];
    row:first r;
    .qunit.assertEquals[row`status;`stale;"10s since the last quote exceeds a 5s max_age -> stale"];
    .qt.support.assertApprox[(`long$row`age)%1e9;10;1e-6;"age is the gap between as_of and the last quote, in nanoseconds"]};

.qt.qf.mkt.dqchecks.test_check_stale_quotes_within_max_age_is_ok:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:`sym`time xasc (enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]);
    at:t0+0D00:00:02;
    r:.qf.mkt.check_stale_quotes[quotes;at;0D00:00:05];
    .qunit.assertEquals[first r`status;`ok;"2s since the last quote is within a 5s max_age -> ok"]};

.qt.qf.mkt.dqchecks.test_check_stale_quotes_ignores_quotes_after_as_of:{[t]
    t0:2026.01.01D00:00:00.000000000;
    / a later, fresher-looking row must not mask staleness as of an
    / earlier as_of - only rows at/before as_of count.
    quotes:`sym`time xasc (enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]),(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0+0D00:01:00;`EURUSD;1.0999;1.1001]);
    at:t0+0D00:00:10;
    r:.qf.mkt.check_stale_quotes[quotes;at;0D00:00:05];
    .qunit.assertEquals[first r`status;`stale;"the only quote at/before as_of is 10s old, despite a fresher later row existing"]};

.qt.qf.mkt.dqchecks.test_check_stale_quotes_reads_the_latest_time_not_the_last_row:{[t]
    / #589: a merged feed or an RDB+HDB union arrives out of order. With the
    / fresh 10:00:00 row BEFORE the older 09:59:00 one, the last row is 63s
    / old at 10:00:03 - stale - though a quote arrived 3s ago.
    t0:2026.01.01D10:00:00.000000000;
    quotes:(.qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001];.qt.qf.mkt.dqchecks.mk_quotes_row[t0-0D00:01:00;`EURUSD;1.0998;1.1002]);
    r:.qf.mkt.check_stale_quotes[quotes;t0+0D00:00:03;0D00:00:05];
    .qunit.assertEquals[r`last_ts;enlist t0;"the latest quote time, wherever its row sits"];
    .qunit.assertEquals[r`status;enlist `ok;"3s old is within a 5s max_age, so ok - not a false stale"]};

.qt.qf.mkt.dqchecks.test_check_stale_quotes_flags_a_sym_whose_quotes_all_have_null_time:{[t]
    / #1277: a null time passed time<=cutoff, max of all-null times is -0Wp and
    / cutoff - -0Wp overflowed negative, so age>max_age was false and the sym
    / read ok. No timed quote at or before the cutoff means stale, null last_ts.
    t0:2026.01.01D10:00:00.000000000;
    quotes:(.qt.qf.mkt.dqchecks.mk_quotes_row[0Np;`EURUSD;1.0999;1.1001];.qt.qf.mkt.dqchecks.mk_quotes_row[t0;`GBPUSD;1.2999;1.3001]);
    r:.qf.mkt.check_stale_quotes[quotes;t0;0D00:05];
    .qunit.assertEquals[exec sym!status from r;`EURUSD`GBPUSD!`stale`ok;"all-null-time EURUSD is stale, timed GBPUSD is ok"];
    .qunit.assertTrue[null first exec last_ts from r where sym=`EURUSD;"no timed quote -> null last_ts"];
    .qunit.assertTrue[null first exec age from r where sym=`EURUSD;"no timed quote -> null age, not an overflowed one"];
    .qunit.assertEquals[first r`sym;`EURUSD;"stale sorts before ok"]};

.qt.qf.mkt.dqchecks.test_check_stale_quotes_ignores_null_time_rows_beside_real_quotes:{[t]
    / null-time rows neither count as a quote nor mask the real ones.
    t0:2026.01.01D10:00:00.000000000;
    fresh:(.qt.qf.mkt.dqchecks.mk_quotes_row[0Np;`EURUSD;1.0999;1.1001];.qt.qf.mkt.dqchecks.mk_quotes_row[t0-0D00:00:02;`EURUSD;1.0999;1.1001]);
    old:(.qt.qf.mkt.dqchecks.mk_quotes_row[0Np;`GBPUSD;1.2999;1.3001];.qt.qf.mkt.dqchecks.mk_quotes_row[t0-0D00:01;`GBPUSD;1.2999;1.3001]);
    r:`sym xasc .qf.mkt.check_stale_quotes[fresh,old;t0;0D00:00:05];
    .qunit.assertEquals[exec sym!status from r;`EURUSD`GBPUSD!`ok`stale;"judged on the timed quotes only"];
    .qunit.assertEquals[exec sym!last_ts from r;`EURUSD`GBPUSD!(t0-0D00:00:02;t0-0D00:01);"last_ts ignores the null times"]};

.qt.qf.mkt.dqchecks.test_summarize_checks_includes_only_non_ok_rows:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.1005;1.1000]),(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`GBPUSD;1.2999;1.3001]);
    check_a:.qf.mkt.check_market_data_quality[quotes;5];
    r:.qf.mkt.summarize_checks[enlist (`spread;check_a)];
    .qunit.assertEquals[count r;1;"only EURUSD's crossed book makes it into the summary, GBPUSD's ok row doesn't"];
    .qunit.assertEquals[first r`check;`spread;"the check name is carried through"];
    .qunit.assertEquals[first r`status;`crossed;"the underlying row's status is carried through"]};

.qt.qf.mkt.dqchecks.test_summarize_checks_combines_multiple_checks_in_order:{[t]
    t0:2026.01.01D00:00:00.000000000;
    stale_quotes:`sym`time xasc (enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]);
    check_a:.qf.mkt.check_stale_quotes[stale_quotes;t0+0D00:00:10;0D00:00:05];
    crossed_quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.1005;1.1000]);
    check_b:.qf.mkt.check_market_data_quality[crossed_quotes;5];
    r:.qf.mkt.summarize_checks[((`stale;check_a);(`spread;check_b))];
    .qunit.assertEquals[count r;2;"both checks' offending rows are present"];
    .qunit.assertEquals[r`check;`stale`spread;"checks appear in the order supplied"]};

.qt.qf.mkt.dqchecks.test_summarize_checks_all_ok_checks_produce_an_empty_report:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]);
    check_a:.qf.mkt.check_market_data_quality[quotes;5];
    r:.qf.mkt.summarize_checks[enlist (`spread;check_a)];
    .qunit.assertEmpty[r;"nothing needs attention -> an empty report, not a spurious row"]};

/ #1176: "is this book crossed" has one rule (.qf.mkt.crossed_top), so the live
/ check and both backfill gates agree on a locked, a one-sided and a crossed book.
.qt.qf.mkt.dqchecks.live_quotes:{[b] ([] time:count[b]#2026.01.01D00:00:00.000000000; sym:count[b]#`X; bid_prices:b`bid_prices; bid_sizes:b`bid_sizes; ask_prices:b`ask_prices; ask_sizes:b`ask_sizes)};
.qt.qf.mkt.dqchecks.live_crossed:{[b] count select from .qf.mkt.check_market_data_quality[.qt.qf.mkt.dqchecks.live_quotes[b];1000] where status=`crossed};

/ One level-0 book as the live check reads it. The backfill gates that must agree with it
/ (crypto_market_data_backfill, eq_orderbook_backfill) are held to the same cases by the
/ cryptorust and databento bundles' own tests, against this same live check.
.qt.qf.mkt.dqchecks.book:{[bid;ask;bsz] ([] bid_prices:enlist enlist bid; bid_sizes:enlist enlist bsz; ask_prices:enlist enlist ask; ask_sizes:enlist enlist 100f)};

.qt.qf.mkt.dqchecks.test_a_locked_book_is_not_crossed_on_the_live_check:{[t]
    .qunit.assertEquals[.qt.qf.mkt.dqchecks.live_crossed .qt.qf.mkt.dqchecks.book[1.1;1.1;100f];0;"locked (bid = ask) passes"]};

.qt.qf.mkt.dqchecks.test_a_one_sided_book_is_not_crossed_on_the_live_check:{[t]
    .qunit.assertEquals[.qt.qf.mkt.dqchecks.live_crossed .qt.qf.mkt.dqchecks.book[0n;1.1;100f];0;"one-sided: absent, not crossed"]};

.qt.qf.mkt.dqchecks.test_a_crossed_book_is_crossed_on_the_live_check:{[t]
    .qunit.assertEquals[.qt.qf.mkt.dqchecks.live_crossed .qt.qf.mkt.dqchecks.book[1.2;1.1;100f];1;"bid above ask is flagged"]};

/ #1210: a level 0 at a positive price but zero size is absent - so a zero-size bid
/ above the ask is one-sided (live check), never crossed.
.qt.qf.mkt.dqchecks.test_a_zero_size_top_is_absent_not_crossed_on_the_live_check:{[t]
    b:.qt.qf.mkt.dqchecks.book[1.2;1.1;0f];
    .qunit.assertEquals[.qt.qf.mkt.dqchecks.live_crossed b;0;"zero-size top bid: not crossed"];
    r:.qf.mkt.check_market_data_quality[.qt.qf.mkt.dqchecks.live_quotes b;1000];
    .qunit.assertEquals[count select from r where status=`one_sided;1;"the live check calls the zero-size top one_sided"]};

.qt.qf.mkt.dqchecks.test_crossed_top_rule:{[t]
    .qunit.assertEquals[.qf.mkt.crossed_top ([] bid_prices:(1.1005 1.1;1.1 1.1;1.1;`float$();0.0 1.0); ask_prices:(1.1000 1.2;1.1 1.2;`float$();1.2;1.0 1.0));10000b;"only strictly crossed with two usable tops"];
    .qunit.assertEquals[.qf.mkt.book_crossed `bid`ask!(1.1002;1.1002);0b;"locked is not crossed"];
    .qunit.assertEquals[.qf.mkt.book_crossed `bid`ask!(1.1003;1.1002);1b;"bid above ask is crossed"];
    .qunit.assertEquals[.qf.mkt.book_crossed `bid`ask!(0n;1.1002);0b;"a null side is not crossed"]};

.qt.qf.mkt.dqchecks.test_grade_tops_is_the_grade_check_market_data_quality_gives:{[t]
    q:([] time:`timestamp$til 5; sym:5#`EURUSD; bid_prices:(1.2 1.1;1.1 1.0;`float$();1.1 1.0;0.0 1.0); bid_sizes:(1e6 1e6;1e6 1e6;`float$();1e6 1e6;1e6 1e6);
        ask_prices:(1.1 1.2;1.1001 1.2;1.2 1.3;`float$();1.2 1.3); ask_sizes:(1e6 1e6;1e6 1e6;1e6 1e6;`float$();1e6 1e6));
    t:.qf.mkt.top_sides q;
    .qunit.assertEquals[.qf.mkt.grade_tops[([] time:q`time; sym:q`sym);t`bid;t`ask;5f];.qf.mkt.check_market_data_quality[q;5f];"the same grade from tops held, as from the ladders"];
    .qunit.assertEquals[(.qf.mkt.grade_tops[([] time:q`time; sym:q`sym);t`bid;t`ask;5f])`status;`crossed`ok`one_sided`one_sided`one_sided;"crossed first, one-sided for every absent or non-price side"]};

.qt.qf.mkt.dqchecks.test_the_market_data_publish_check_agrees_with_and_without_flat_columns:{[t]
    md:.qetl.plant.with_flat ([] sym:`EURUSD`EURUSD`EURUSD`EURUSD`EURUSD; venue:5#`a; market:5#`fx; source_time:5#.z.p; clock:5#`venue;
        bid_prices:(1.2 1.1;1.1 1.0;`float$();1.1 0n;0.0 1.0); bid_sizes:(1e6 1e6;1e6 1e6;`float$();1e6 1e6;1e6 1e6);
        ask_prices:(1.1 1.2;1.1001 1.2;1.2 1.3;1.2 1.3;1.2 1.3); ask_sizes:(1e6 1e6;1e6 1e6;1e6 1e6;1e6 1e6;1e6 1e6));
    with:.qpipe.job.market_data.check md;
    without:.qpipe.job.market_data.check delete bid, ask from md;
    .qunit.assertEquals[with;without;"flat or extracted tops, the same failures"];
    .qunit.assertEquals[`row xasc select check,row from with;([] check:`crossed_book`bad_level`unordered_book; row:0 4 4);"row 0 is crossed and row 4 has a level-0 price of zero below its deeper bid; the empty bid is a withdrawal"]}

.qt.qf.mkt.dqchecks.test_check_stale_quotes_refuses_a_null_as_of_rather_than_reporting_all_clear:{[t]
    / #3200: no quote is at or before a null as_of, so the report came back empty - which summarize_checks reads as clear
    t0:2026.01.01D00:00:00.000000000;
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]);
    .qunit.assertThrows[.qf.mkt.check_stale_quotes[quotes;;0D00:00:05];0Np;"check_stale_quotes: as_of is null - no quote is at or before it, and an empty report reads as all clear";"a null as_of"];
    .qunit.assertEquals[exec status from .qf.mkt.check_stale_quotes[quotes;t0+0D01;0D00:00:05];enlist `stale;"a real as_of reads the quote"]};

.qt.qf.mkt.dqchecks.test_summarize_checks_clean_and_dirty_reports_append_to_one_log:{[t]
    / #3200: a clean report carried a char-vector detail and a dirty one a list of strings, so upserting a dirty
    / report into a log started from a clean one failed 'type
    t0:2026.01.01D00:00:00.000000000;
    quotes:(enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001]);
    clean:.qf.mkt.summarize_checks enlist (`stale;.qf.mkt.check_stale_quotes[quotes;t0+0D00:00:01;0D00:00:05]);
    dirty:.qf.mkt.summarize_checks enlist (`stale;.qf.mkt.check_stale_quotes[quotes;t0+0D01;0D00:00:05]);
    .qunit.assertEquals[(count clean;count dirty);0 1;"one clean, one dirty"];
    log_rows:clean upsert dirty;
    .qunit.assertEquals[count log_rows;1;"the dirty row appends to the clean log"];
    .qunit.assertEquals[type first log_rows`detail;10h;"detail is a string"];
    .qunit.assertEquals[count clean,dirty;1;"and the two join"];
    / a single pair passed bare (not enlisted) is refused by name, not with a bare 'stale
    .qunit.assertThrows[.qf.mkt.summarize_checks;(`stale;.qf.mkt.check_stale_quotes[quotes;t0+0D01;0D00:00:05]);"summarize_checks: named_checks must be a list of (check_name;check_table) pairs - enlist a single pair";"a bare pair"]};

.qt.qf.mkt.dqchecks.test_summarize_checks_takes_a_keyed_check_table:{[t]
    / #3265: a check keyed by sym was accepted, then failed 'length.
    k:([sym:`EURUSD`GBPUSD] status:`ok`stale; age:1 9);
    r:.qf.mkt.summarize_checks enlist (`mine;k);
    .qunit.assertEquals[r`status;enlist `stale;"the one row needing attention"];
    .qunit.assertEquals[r;.qf.mkt.summarize_checks enlist (`mine;0!k);"as its unkeyed table"]};

.qt.qf.mkt.dqchecks.test_a_sym_quoting_only_after_the_cutoff_is_stale:{[t]
    / #3538 QL-1 (supersedes #3265's "stays absent"): a replay at a past as_of must not read all clear. Nothing of GBPUSD is at or
    / before the cutoff, so it is stale with null last_ts and age - with or without an untimed row beside its later quote.
    mk:{[t;s] ([] time:t; sym:s; bid_prices:(count t)#enlist enlist 1.1; bid_sizes:(count t)#enlist enlist 1f; ask_prices:(count t)#enlist enlist 1.2; ask_sizes:(count t)#enlist enlist 1f)};
    cutoff:2026.09.17D10:00:00;
    q:mk[2026.09.17D09:59:59 2026.09.17D10:00:30;`EURUSD`GBPUSD];
    r:.qf.mkt.check_stale_quotes[q;cutoff;0D00:00:05];
    .qunit.assertEquals[exec sym!status from `sym xasc r;`EURUSD`GBPUSD!`ok`stale;"GBPUSD quotes only after as_of: stale, not absent"];
    .qunit.assertTrue[null first exec last_ts from r where sym=`GBPUSD;"null last_ts"];
    r2:.qf.mkt.check_stale_quotes[q,mk[enlist 0Np;enlist `GBPUSD];cutoff;0D00:00:05];
    .qunit.assertEquals[exec sym!status from `sym xasc r2;`EURUSD`GBPUSD!`ok`stale;"an untimed row beside it changes nothing"];
    .qunit.assertEquals[exec sym from .qf.mkt.check_stale_quotes[q,mk[enlist 0Np;enlist `USDJPY];cutoff;0D00:00:05] where status=`stale;`GBPUSD`USDJPY;"an all-untimed sym is stale"]};

/ #3538 QL2-7: a keyed quotes table passed the column check, then failed with a bare 'length.
.qt.qf.mkt.dqchecks.test_a_keyed_quotes_table_is_checked_as_its_unkeyed_table:{[t]
    t0:2026.01.01D00:00:00.000000000;
    q:.qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.1005;1.1000];
    unkeyed:enlist q;
    keyed:`sym xkey unkeyed;
    .qunit.assertEquals[.qf.mkt.check_market_data_quality[keyed;5];.qf.mkt.check_market_data_quality[unkeyed;5];"the same report"];
    .qunit.assertEquals[first exec status from .qf.mkt.check_market_data_quality[keyed;5];`crossed;"a bid above the ask is crossed"]};

.qt.qf.mkt.dqchecks.test_check_stale_quotes_takes_a_keyed_latest_quote_table:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:(.qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001];.qt.qf.mkt.dqchecks.mk_quotes_row[t0+0D00:00:09;`GBPUSD;1.2999;1.3001]);
    r:.qf.mkt.check_stale_quotes[`sym xkey quotes;t0+0D00:00:10;0D00:00:05];
    .qunit.assertEquals[r;.qf.mkt.check_stale_quotes[quotes;t0+0D00:00:10;0D00:00:05];"a keyed table reads as its unkeyed form"]};

.qt.qf.mkt.dqchecks.test_a_quotes_column_named_cutoff_does_not_shadow_the_cutoff:{[t]
    t0:2026.01.01D00:00:00.000000000;
    quotes:update cutoff:2025.01.01D00:00:00.000000000 from enlist .qt.qf.mkt.dqchecks.mk_quotes_row[t0;`EURUSD;1.0999;1.1001];
    .qunit.assertEquals[(.qf.mkt.check_stale_quotes[quotes;t0+0D00:00:01;0D00:00:05])`status;enlist `ok;"a fresh quote is ok whatever the quotes' own columns are called"]};

.qt.qf.mkt.dqchecks.test_grade_tops_reads_a_keyed_quotes_table:{[t]
    q:`sym xkey ([] time:2#2026.01.01D00:00:00.000000000; sym:`EURUSD`GBPUSD);
    .qunit.assertEquals[(.qf.mkt.grade_tops[q;1.1 1.2;1.2 1.1;5f])`status;`crossed`wide;"a keyed quotes table reads as its rows"]};
