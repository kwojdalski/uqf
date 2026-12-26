/ test_upstream_trades_backfill.q - the upstream_trades_to_local transform's
/ side mapping and the worker's quality check
/ (.qpipe.job.upstream_trades_backfill).
/ .
/ The transform's own example already runs on every build; these hold the
/ rows it does not carry - a side the upstream should never send.

.qt.qpipe.job.upstream_trades_backfill.batch:{[sides]
    n:count sides;
    ([] time:2015.01.07D00:00:01.000000000+(0D00:00:01*til n); sym:n#`AAPL; ex:n#"N";
        price:n#28.73; size:n#41i; side:sides)}

/ #2573: every side that was not `buy imported as a sell - a null, `SELL.
.qt.qpipe.job.upstream_trades_backfill.test_an_unknown_side_is_not_imported_as_a_sell:{[t]
    r:.qetl.transform.apply[`upstream_trades_to_local;
        enlist[`batch]!enlist .qt.qpipe.job.upstream_trades_backfill.batch[`buy`sell`side`SELL`]];
    .qunit.assertEquals[r`side;1 -1 -1 0N 0N;"buy, sell and the upstream's side map; SELL and a null do not"];
    qc:.qpipe.job.upstream_trades_backfill.quality_check r;
    .qunit.assertEquals[qc`check;enlist `known_side;"and the check refuses the window"];
    .qunit.assertEquals[first qc`detail;"2 row(s) with a side that is not buy, sell or side";"naming how many"]};

.qt.qpipe.job.upstream_trades_backfill.test_the_fixture_passes_the_quality_check:{[t]
    r:.qetl.transform.apply[`upstream_trades_to_local;enlist[`batch]!enlist .qpipe.source.upstream_trades.fixture[]];
    .qunit.assertEmpty[.qpipe.job.upstream_trades_backfill.quality_check r;"the upstream's own rows still import"]};

/ Only a zero-size trade is dropped: a negative size reaches the check, which
/ refuses the batch (#3199) - before, size>0 dropped it silently and the check
/ never fired.
.qt.qpipe.job.upstream_trades_backfill.test_a_negative_size_is_refused_by_the_check_not_dropped:{[t]
    f:update size:0i from .qpipe.source.upstream_trades.fixture[] where sym=`AAPL;
    f:update size:-5i from f where sym=`AIG;
    r:.qetl.transform.apply[`upstream_trades_to_local;enlist[`batch]!enlist f];
    .qunit.assertEquals[count r;(count f)-sum f[`size]=0i;"only the zero-size rows are dropped"];
    .qunit.assertEquals[exec check from .qpipe.job.upstream_trades_backfill.quality_check r;enlist `positive_price_and_size;"the negative size fails the batch"]};

/ The key holds the price and size, so under an upsert a trade the upstream corrected stood beside its correction.
.qt.qpipe.job.upstream_trades_backfill.test_the_window_is_replaced_and_a_missing_sym_spared:{[t]
    .qunit.assertEquals[(.qetl.job.bounded.def `upstream_trades_backfill)`on_conflict`spare_unread;(`replace;`sym`venue);"as declared"]};

/ The write itself: a corrected price goes with its trade, a sym the upstream no longer serves stays.
.qt.qpipe.job.upstream_trades_backfill.test_a_corrected_price_goes_and_a_missing_sym_stays:{[t]
    d:2026.10.09D10:00:00;
    r:{[d;s;p] ([] time:enlist d; sym:enlist s; venue:enlist `N; price:enlist p; size:enlist 1; side:enlist 1)}[d];
    o:`on_conflict`row_key`time_column`range_from`range_to`subject`names`withdrawn!(`replace;`time`sym`venue`price`size`side;`time;d;d+0D01;`sym`venue;enlist `sym;1b);
    got:.qetl.io.resolve[`replace;r[`AAPL;10f],r[`MSFT;20f];r[`AAPL;11f];o,enlist[`target]!enlist `t];
    .qunit.assertEquals[flip got`sym`price;((`MSFT;20f);(`AAPL;11f));"the wrong price is gone, the missing sym is not"]};
