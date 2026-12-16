/ test_hdb_transfer_backfill.q - the HDB-to-HDB example job: source
/ hdb_transfer read from a kdb+ HDB's files, worker hdb_transfer_backfill
/ (.qt.qpipe.job.hdb_transfer_backfill). The whole run, source HDB to destination HDB in a fresh
/ process, is scripts/examples/hdb_transfer_example.q, run by tests/qrun/test_worked_examples.py.


.qt.qpipe.job.hdb_transfer_backfill.root:`:build/test_hdb_transfer_source

/ A two-day source HDB: trades on 2026.01.05 and 2026.01.06, one of them at
/ midnight exactly, so the half-open window is tested at its edge.
.qt.qpipe.job.hdb_transfer_backfill.setUp_hdb:{[]
    system"rm -rf build/test_hdb_transfer_source";
    t:([] time:2026.01.05D09:00 2026.01.05D23:59:59 2026.01.06D00:00 2026.01.06D12:00;
        trade_id:1 2 3 4; sym:`EURUSD`USDJPY`EURUSD`GBPUSD;
        price:1.08 151.2 1.09 1.27; size:1000 2000 3000 4000; side:`buy`sell`buy`sell);
    {[t;d] (` sv .qt.qpipe.job.hdb_transfer_backfill.root,(`$string d),`trades,`) set .Q.en[.qt.qpipe.job.hdb_transfer_backfill.root;select from t where d=`date$time]}[t] each 2026.01.05 2026.01.06;
    }

/ #2867: a growing source HDB vouches only through its newest date partition.
/ With the default (closed data) a date it had not received yet was fetched
/ empty and claimed with zero rows, and never copied once it arrived.
.qt.qpipe.job.hdb_transfer_backfill.test_the_source_is_complete_through_its_newest_date:{[t]
    .qunit.assertEquals[.qpipe.source.hdb_transfer.complete_through .qt.qpipe.job.hdb_transfer_backfill.root;2026.01.07D00:00:00.000000000;
        "the day after 2026.01.06, its newest partition"]};

.qt.qpipe.job.hdb_transfer_backfill.test_the_query_reads_one_window_half_open_with_symbols_decoded:{[t]
    r:.qpipe.source.hdb_transfer.query[.qt.qpipe.job.hdb_transfer_backfill.root;2026.01.05D00:00;2026.01.06D00:00];
    .qunit.assertEquals[(r`trade_id;r`sym);(1 2;`EURUSD`USDJPY);
        "the first day only - midnight belongs to the next window - and plain symbols, not enumerations"]};

/ #3088: the source HDB spells a side buy/sell; trades_copy holds the library's +1/-1.
.qt.qpipe.job.hdb_transfer_backfill.test_the_query_maps_the_sources_side_to_a_long:{[t]
    r:.qpipe.source.hdb_transfer.query[.qt.qpipe.job.hdb_transfer_backfill.root;2026.01.05D00:00;2026.01.07D00:00];
    .qunit.assertEquals[r`side;1 -1 1 -1j;"buy is 1 and sell is -1, in the source's own row order"]};

.qt.qpipe.job.hdb_transfer_backfill.test_the_query_returns_the_declared_columns:{[t]
    r:.qpipe.source.hdb_transfer.query[.qt.qpipe.job.hdb_transfer_backfill.root;2026.01.05D00:00;2026.01.07D00:00];
    .qunit.assertEquals[(cols r;count r);(.qpipe.source.hdb_transfer.columns;4);"the source contract's shape, every row"]};

.qt.qpipe.job.hdb_transfer_backfill.test_the_transform_adds_notional_in_the_tables_order:{[t]
    out:.qpipe.job.hdb_transfer_backfill.with_notional .qpipe.source.hdb_transfer.fixture[];
    .qunit.assertEquals[cols out;cols .qetl.plant.shape `trades_copy;"trades_copy's column order"];
    .qunit.assertEquals[out`notional;(out`price)*out`size;"notional is price times size"]};

.qt.qpipe.job.hdb_transfer_backfill.test_the_facts_say_more_than_a_row_count:{[t]
    f:.qpipe.job.hdb_transfer_backfill.facts .qpipe.job.hdb_transfer_backfill.with_notional .qpipe.source.hdb_transfer.fixture[];
    .qunit.assertEquals[f`rows`syms;4 3;"rows and distinct pairs"];
    .qunit.assertEquals[.qpipe.job.hdb_transfer_backfill.facts 0#.qetl.plant.shape `trades_copy;(enlist `window)!enlist "empty window";
        "an empty window is legal, and said so"]};

/ #1339: notional is in each pair's quote currency. One sum added the
/ fixture's USDJPY yen (151.20 * 500000) to the dollars of the other pairs.
.qt.qpipe.job.hdb_transfer_backfill.test_the_facts_keep_notional_per_quote_currency:{[t]
    f:.qpipe.job.hdb_transfer_backfill.facts .qpipe.job.hdb_transfer_backfill.with_notional .qpipe.source.hdb_transfer.fixture[];
    .qunit.assertEquals[`notional_USD`notional_JPY inter key f;`notional_USD`notional_JPY;"a notional per quote currency"];
    .qunit.assertEquals[`notional in key f;0b;"and no sum across currencies"];
    .qunit.assertEquals[f`notional_JPY;151.20*500000;"USDJPY's notional is its yen alone"];
    .qt.support.assertApprox[f`notional_USD;sum 1.0842 1.0851 1.2655*1000000 250000 750000;1e-6;
        "and the dollars are the three USD-quoted trades"]};

/ A sym that is not a currency pair has no quote currency: its notional is one
/ notional_unknown fact, not a throw that fails the window (#3199).
.qt.qpipe.job.hdb_transfer_backfill.test_facts_put_a_non_fx_syms_notional_under_unknown:{[t]
    b:.qpipe.job.hdb_transfer_backfill.with_notional update sym:`EURUSD`USDJPY`AAPL`GBPUSD from .qpipe.source.hdb_transfer.fixture[];
    f:.qpipe.job.hdb_transfer_backfill.facts b;
    .qunit.assertEquals[f`notional_unknown;exec sum notional from b where sym=`AAPL;"the equity's notional, on its own"];
    .qunit.assertEquals[f`syms;4;"every sym is counted"]};

/ #3542 SC-10: any 6-letter sym was split as a pair, so ABCDEF reported notional_DEF.
.qt.qpipe.job.hdb_transfer_backfill.test_a_six_letter_sym_that_is_no_pair_is_unknown_not_a_quote_currency:{[t]
    b:.qpipe.job.hdb_transfer_backfill.with_notional update sym:`EURUSD`USDJPY`ABCDEF`GBPUSD from .qpipe.source.hdb_transfer.fixture[];
    f:.qpipe.job.hdb_transfer_backfill.facts b;
    .qunit.assertEquals[f`notional_unknown;exec sum notional from b where sym=`ABCDEF;"ABCDEF's notional, on its own"];
    .qunit.assertFalse[`notional_DEF in key f;"DEF is no currency"];
    .qunit.assertTrue[`notional_JPY in key f;"a real quote currency still has its own fact"]};
