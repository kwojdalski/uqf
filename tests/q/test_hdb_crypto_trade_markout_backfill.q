/ test_hdb_crypto_trade_markout_backfill.q - the hdb_crypto_trade_markouts source and its bounded worker
/ (.qpipe.source.hdb_crypto_trade_markouts, .qpipe.job.hdb_crypto_trade_markout_backfill, #3013).
/ .
/ No HDB is needed: the live path is driven through a stand-in handle that evaluates each query against
/ in-memory `crypto_public_trades` and `market_data`. The live-versus-refill claim itself is
/ test_crypto_trade_markout.q's. The fixture's day (src/etl/sources/hdb_crypto_trade_markouts.q): t1 a
/ BTC-USDT buy, t2 a sell, t3 with no aggressor, t4 an ETH-USDT sell on venue b, and t5 a EURUSD print the
/ core cannot route.

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.scored:{[inputs] .qetl.transform.apply[`hdb_crypto_trade_markout_long;inputs]}

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.day:{[] (2026.09.17D00:00:00.000000000;2026.09.18D00:00:00.000000000)}

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    .qt.support.reset_snapshots[];
    }

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_CRYPTO_TRADE_MARKOUTS;""];
    .qetl.job.bounded.state.release_lock `hdb_crypto_trade_markout_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_crypto_trade_markout_backfill;
    `crypto_trade_markout set 0#.qetl.plant.shape `crypto_trade_markout;
    .qt.support.reset_snapshots[];
    }

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.tearDown_release:{[] .qpipe.job.hdb_crypto_trade_markout_backfill.cleanup[];}

/ --- the declaration and the scoring --------------------------------------------------------

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_the_worker_is_keyed_by_the_trades_string_id_and_replaces_live_rows:{[t]
    d:.qetl.job.bounded.def `hdb_crypto_trade_markout_backfill;
    .qunit.assertEquals[d`target_key;`venue`sym`fill_id`horizon`kind`step;"the identity of a component"];
    .qunit.assertEquals[(d`window_column;d`on_conflict;d`dataset);(`source_time;`replace;`crypto_trade_markout);"replaced on the trade's time, into the live job's table"]};

/ A venue numbers its public trades per symbol: "t1" on ETH-USDT is another trade from "t1" on BTC-USDT, and both land (#3264 ETLSRC-2).
.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_one_trade_id_on_two_symbols_is_two_trades:{[t]
    old:.qpipe.source.hdb_crypto_trade_markouts.raw_trades;
    .qpipe.source.hdb_crypto_trade_markouts.raw_trades:{[old] update venue:`a, trade_id:enlist "t1" from old[] where trade_id~\:"t4"}old;
    d:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.day[];
    r:@[{[d] .qpipe.job.hdb_crypto_trade_markout_backfill.init[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.spec_for[`v1;d 0;d 1]];
        .qpipe.job.hdb_crypto_trade_markout_backfill.run[]};d;{[e] `threw,e}];
    .qpipe.source.hdb_crypto_trade_markouts.raw_trades:old;
    .qunit.assertEquals[r`state;`completed;"the run completed"];
    w:get `crypto_trade_markout;
    .qunit.assertEquals[count distinct `venue`sym`fill_id#w;4;"t1 on BTC-USDT and t1 on ETH-USDT both written"];
    .qunit.assertEquals[count w;16;"four trades, two horizons, two components"];
    .qunit.assertEquals[(.qpipe.job.hdb_crypto_trade_markout_backfill.facts w)`trades;4;"and the facts count four trades"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_the_scoring_is_a_verified_transform:{[t]
    .qunit.assertTrue[all exec passed from .qetl.transform.verify `hdb_crypto_trade_markout_long;"the hand-worked example and the empty case"];
    .qunit.assertTrue[all exec passed from .qetl.transform.verify `crypto_trade_markout_score;"and the live transform's"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_the_twin_scores_what_the_live_transform_scores_and_keeps_the_cores_time:{[t]
    f:.qpipe.source.hdb_crypto_trade_markouts.fixture[];
    r:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.scored f;
    .qunit.assertEquals[delete time from r;.qetl.transform.apply[`crypto_trade_markout_score;f];"the same rows"];
    .qunit.assertEquals[r`time;(r`source_time)+0D00:00:10;"time is source_time plus the furthest horizon"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_the_fixtures_rows_are_the_hand_worked_ones:{[t]
    r:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.scored .qpipe.source.hdb_crypto_trade_markouts.fixture[];
    .qunit.assertEquals[asc exec distinct fill_id from r;("t1";"t2";"t3";"t4");"the EURUSD print cannot be routed by the crypto domain"];
    .qunit.assertEquals[count r;16;"four trades, two horizons, a total and an execution component each"];
    t:select from r where kind=`total;
    at:{[t;id;h] exec first markout_bps from t where fill_id~\:id, horizon=h}[t];
    .qt.support.assertApprox[at["t1";0D00:00:01];10000*6%62000;1e-9;"t1 buys at 62000 into a mid of 62006"];
    .qt.support.assertApprox[at["t1";0D00:00:10];10000*15%62000;1e-9;"and 62015 at 10s"];
    .qt.support.assertApprox[at["t2";0D00:00:01];10000*4%62010;1e-9;"t2 SELLS at 62010 into 62006: it gains 4"];
    .qt.support.assertApprox[at["t2";0D00:00:10];10000*-5%62010;1e-9;"and loses 5 once the mid is 62015"];
    .qt.support.assertApprox[at["t4";0D00:00:01];10000*2%3000;1e-9;"t4 sells ETH at 3000 into 2998"];
    .qt.support.assertApprox[at["t4";0D00:00:10];10000*9%3000;1e-9;"and 2991 at 10s"];
    .qunit.assertTrue[all null exec markout_bps from r where fill_id~\:"t3";"t3 has no aggressor, so no figure"];
    .qunit.assertEquals[exec distinct status from r where fill_id~\:"t3";enlist `unknown_side;"and says why"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_no_trades_score_to_nothing_whatever_the_books_hold:{[t]
    inputs:@[.qpipe.source.hdb_crypto_trade_markouts.fixture[];`crypto_public_trades;0#];
    .qunit.assertEquals[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.scored inputs;0#.qetl.plant.shape `crypto_trade_markout;"the primary input owns the window"]};

/ --- the quality gate and facts -----------------------------------------------------------

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_the_gate_passes_the_fixture_and_names_what_it_refuses:{[t]
    r:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.scored .qpipe.source.hdb_crypto_trade_markouts.fixture[];
    f0:.qpipe.job.hdb_crypto_trade_markout_backfill.quality_check r;
    .qunit.assertEquals[(f0`check;f0`status);(enlist `config_unpinned;enlist `fail);"rows naming a configuration nobody recorded are refused"];
    .qpipe.transform.crypto_markout_outputs.pin[];
    .qunit.assertEquals[count .qpipe.job.hdb_crypto_trade_markout_backfill.quality_check r;0;"clean: an unsigned trade's null bps are not a failure"];
    bad:update markout_bps:0w, markout_net_bps:0w from r where i=0;
    f:.qpipe.job.hdb_crypto_trade_markout_backfill.quality_check bad;
    .qunit.assertEquals[(f`check;f`status);(enlist `infinite_bps;enlist `fail);"an infinite markout is refused by name"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_the_facts_count_trades_horizons_and_the_unsigned:{[t]
    r:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.scored .qpipe.source.hdb_crypto_trade_markouts.fixture[];
    .qunit.assertEquals[.qpipe.job.hdb_crypto_trade_markout_backfill.facts r;`trades`horizons`unpriced`clock_mismatch`unknown_side`config_id`status_counts!(4;2;0;0;1;enlist .qpipe.transform.crypto_markout_outputs.config_id;`ok`unknown_side!12 4);
        "four trades at two horizons; one trade, t3, has no aggressor (its two totals count once, #3147); one configuration"];
    .qunit.assertEquals[.qpipe.job.hdb_crypto_trade_markout_backfill.facts 0#r;(enlist `span)!enlist "empty window";"and an empty window says so"]};

/ --- a run ----------------------------------------------------------------------------------

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_a_run_writes_every_component_into_crypto_trade_markout:{[t]
    d:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.day[];
    .qpipe.job.hdb_crypto_trade_markout_backfill.init[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.spec_for[`v1;d 0;d 1]];
    r:.qpipe.job.hdb_crypto_trade_markout_backfill.run[];
    .qunit.assertEquals[(r`state;count get `crypto_trade_markout);(`completed;16);"every component of every routable trade lands"];
    .qunit.assertEquals[cols get `crypto_trade_markout;cols .qetl.plant.shape `crypto_trade_markout;"in the live job's own columns"];
    .qunit.assertEquals[(get `crypto_trade_markout)`config_id;(count get `crypto_trade_markout)#.qpipe.transform.crypto_markout_outputs.config_id;"under the one snapshot crypto_markout is scored under"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_a_restatement_replaces_rather_than_duplicates:{[t]
    d:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.day[];
    .qpipe.job.hdb_crypto_trade_markout_backfill.init[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.spec_for[`v1;d 0;d 1]];
    .qpipe.job.hdb_crypto_trade_markout_backfill.run[];
    .qpipe.job.hdb_crypto_trade_markout_backfill.cleanup[];
    .qpipe.job.hdb_crypto_trade_markout_backfill.init[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.spec_for[`v2;d 0;d 1]];
    .qpipe.job.hdb_crypto_trade_markout_backfill.run[];
    .qunit.assertEquals[count get `crypto_trade_markout;16;"still one row per component, keyed by the string id"]};

/ --- the live path, against a stand-in HDB ----------------------------------------------------

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.sent:()

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.hdb:{[msg] .qt.qpipe.job.hdb_crypto_trade_markout_backfill.sent,:enlist 1_msg; value msg}

/ The HDB's two tables as it holds them: date-partitioned, market_data carrying its market.
.qt.qpipe.job.hdb_crypto_trade_markout_backfill.with_hdb:{[f]
    had:{[nm] $[nm in key `.; (1b;get nm); (0b;::)]} each `crypto_public_trades`market_data;
    `crypto_public_trades set update date:`date$source_time from .qpipe.source.hdb_crypto_trade_markouts.raw_trades[];
    `market_data set .qt.support.stand_in_market_data update market:`crypto from .qpipe.source.hdb_crypto_trade_markouts.raw_market_data[];
    `.qt.qpipe.job.hdb_crypto_trade_markout_backfill.sent set ();
    r:@[f;::;{[e] `threw,e}];
    {[nm;k] $[first k; nm set last k; ![`.;();0b;enlist nm]]}'[`crypto_public_trades`market_data;had];
    r}

/ #3102: the HDB drops another market's rows itself: the reply that crosses the handle holds no equity venue,
/ not merely a result the client filtered afterwards.
.qt.qpipe.job.hdb_crypto_trade_markout_backfill.replies:()
.qt.qpipe.job.hdb_crypto_trade_markout_backfill.recording_hdb:{[msg] r:value msg; .qt.qpipe.job.hdb_crypto_trade_markout_backfill.replies,:enlist r; r}

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_the_hdb_sends_no_other_markets_rows:{[t]
    `.qt.qpipe.job.hdb_crypto_trade_markout_backfill.replies set ();
    r:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.with_hdb {
        `crypto_public_trades upsert update venue:`XNAS from -1#select from crypto_public_trades;
        .qpipe.source.hdb_crypto_trade_markouts.query[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.recording_hdb;2026.09.17D00:00:00;2026.09.18D00:00:00]};
    .qunit.assertTrue[not `XNAS in (first .qt.qpipe.job.hdb_crypto_trade_markout_backfill.replies)`venue;"the first reply, as the HDB sent it, holds no equity venue"];
    .qunit.assertTrue[0<count r`crypto_public_trades;"and the crypto rows are there"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_a_window_sends_two_queries_and_the_live_path_scores_as_the_fixture_does:{[t]
    w:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.day[];
    `.qt.qpipe.job.hdb_crypto_trade_markout_backfill.w set w;
    r:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.with_hdb {.qpipe.source.hdb_crypto_trade_markouts.query[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.hdb;.qt.qpipe.job.hdb_crypto_trade_markout_backfill.w 0;.qt.qpipe.job.hdb_crypto_trade_markout_backfill.w 1]};
    .qunit.assertEquals[count .qt.qpipe.job.hdb_crypto_trade_markout_backfill.sent;2;"one query for the trades, one for the books"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.sent 0;w;"trades over the window itself"];
    a:first .qt.qpipe.job.hdb_crypto_trade_markout_backfill.sent 1;
    .qunit.assertEquals[asc distinct (a`probes)`sym;asc `$("BTC-USDT";"ETH-USDT");"only the pairs the trades' routes need"];
    .qunit.assertEquals[key r;`crypto_public_trades`market_data;"both inputs, raw - the scoring is the transform's"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_crypto_trade_markouts;r];"the live inputs satisfy both contracts"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.scored r;.qt.qpipe.job.hdb_crypto_trade_markout_backfill.scored .qpipe.source.hdb_crypto_trade_markouts.fixture[];"live and fixture agree"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_a_window_without_trades_does_not_read_books:{[t]
    r:.qt.qpipe.job.hdb_crypto_trade_markout_backfill.with_hdb {.qpipe.source.hdb_crypto_trade_markouts.query[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.hdb;2026.09.17D12:00:00;2026.09.17D13:00:00]};
    .qunit.assertEquals[(count .qt.qpipe.job.hdb_crypto_trade_markout_backfill.sent;count r`crypto_public_trades;count r`market_data);(1;0;0);"no trades, no book query"]};

/ --- readiness ------------------------------------------------------------------------------

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_trades_with_no_books_are_not_ready_but_unroutable_ones_are:{[t]
    b:`crypto_public_trades`market_data!(.qpipe.source.hdb_crypto_trade_markouts.raw_trades[];0#.qpipe.source.hdb_crypto_trade_markouts.supporting`market_data);
    fx:b;
    fx[`crypto_public_trades]:select from b`crypto_public_trades where sym=`EURUSD;
    .qunit.assertEquals[.qpipe.source.hdb_crypto_trade_markouts.ready[fx;2026.09.17D00:00;2026.09.18D00:00];();"no crypto route, nothing the books could be missing for"];
    .qunit.assertEquals[count .qpipe.source.hdb_crypto_trade_markouts.ready[b;2026.09.17D00:00;2026.09.18D00:00];1;"routable trades and no books at all: one unmet requirement"]};

.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_complete_through_is_the_latest_crypto_book_less_the_furthest_horizon:{[t]
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_crypto_trade_markout_backfill.with_hdb {.qpipe.source.hdb_crypto_trade_markouts.complete_through[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.hdb]}};
    .qunit.assertEquals[r;2026.09.17D10:00:30-0D00:00:10;"the last book is at 10:00:30 and the furthest horizon is 10s"]};

/ #3147 HDB-1: the books of the next day have landed and its public trades have not
.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_complete_through_stops_at_the_newest_trade:{[t]
    f:{`market_data set .qt.support.stand_in_market_data (update market:`crypto from .qpipe.source.hdb_crypto_trade_markouts.raw_market_data[]),
            ([] source_time:enlist 2026.09.18D10:00:00; sym:enlist `$"BTC-USDT"; venue:enlist `a; market:enlist `crypto;
                bid:enlist 62000f; ask:enlist 62010f; clock:enlist `venue);
        .qpipe.source.hdb_crypto_trade_markouts.complete_through[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.hdb]};
    `.qt.qpipe.job.hdb_crypto_trade_markout_backfill.trades_late set f;
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_crypto_trade_markout_backfill.with_hdb {.qt.qpipe.job.hdb_crypto_trade_markout_backfill.trades_late[]}};
    .qunit.assertEquals[r;2026.09.17D10:00:22;"no further than the newest trade: the next day is not planned before its trades land"]};

/ the claimed-venue match is case-insensitive: a later print on `xnas is an equity trade and must not lift complete_through past crypto trades yet to land
.qt.qpipe.job.hdb_crypto_trade_markout_backfill.test_a_lower_case_equity_print_does_not_lift_complete_through:{[t]
    f:{`market_data set .qt.support.stand_in_market_data (update market:`crypto from .qpipe.source.hdb_crypto_trade_markouts.raw_market_data[]),
            ([] source_time:enlist 2026.09.18D10:00:00; sym:enlist `$"BTC-USDT"; venue:enlist `a; market:enlist `crypto;
                bid:enlist 62000f; ask:enlist 62010f; clock:enlist `venue);
        `crypto_public_trades set (get `crypto_public_trades),update date:`date$source_time from ([] source_time:enlist 2026.09.18D09:59:55; venue:enlist `xnas; sym:enlist `AAPL;
            side:enlist 1; size:enlist 1f; price:enlist 271.5; trade_id:enlist enlist "eq");
        .qpipe.source.hdb_crypto_trade_markouts.complete_through[.qt.qpipe.job.hdb_crypto_trade_markout_backfill.hdb]};
    `.qt.qpipe.job.hdb_crypto_trade_markout_backfill.lc set f;
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_crypto_trade_markout_backfill.with_hdb {.qt.qpipe.job.hdb_crypto_trade_markout_backfill.lc[]}};
    .qunit.assertEquals[r;2026.09.17D10:00:22;"still the newest crypto print: an xnas print claims no crypto time"]};
