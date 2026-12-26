/ test_crypto_trade_markout.q - markouts on PUBLIC crypto trades: the crypto_public_trades table, the
/ transform that scores them, the live job (.qpipe.job.crypto_trade_markout) and its backfill twin
/ (hdb_crypto_trade_markout_backfill, #3013).
/ .
/ Every expected number is the hand-worked one from src/etl/transforms/crypto_trade_markout_outputs.q:
/ a buy of 0.25 BTC at 62000 with the mid across venues at 62006 on the trade and after 1s and 62015 after 10s.

.qt.qpipe.job.crypto_trade_markout.t:2026.09.17D10:00:00.000000000

/ The job's check holds a batch whose configuration snapshot is not durable (#1999), so the suite has a
/ status directory of its own and the job's start has pinned what it scores under.
.qt.qpipe.job.crypto_trade_markout.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status-crypto-trade-markout-job"];
    system"mkdir -p build/test-status-crypto-trade-markout-job";
    .qt.support.reset_snapshots[];
    .qpipe.transform.crypto_markout_outputs.pin[];
    }

.qt.qpipe.job.crypto_trade_markout.btc:`$"BTC-USDT"

.qt.qpipe.job.crypto_trade_markout.sent:()

.qt.qpipe.job.crypto_trade_markout.setUp_fresh:{[]
    `.qt.qpipe.job.crypto_trade_markout.sent set ();
    .qetl.job.stream.reset `crypto_trade_markout;
    .qetl.job.stream.wire[`crypto_trade_markout;{[n;tb;x] .qt.qpipe.job.crypto_trade_markout.sent,:enlist (n;tb;x); count x}[`crypto_trade_markout]];
    }

.qt.qpipe.job.crypto_trade_markout.tearDown_unwire:{[]
    (` sv `.qpipe.job,`crypto_trade_markout,`publish) set .qetl.job.stream.unwired `crypto_trade_markout;
    }

/ One public trade as the plant carries it: printed by the venue at st, received at rv.
.qt.qpipe.job.crypto_trade_markout.tr:{[st;rv;venue;sym;sd;px;id]
    ([] time:enlist rv; source_time:enlist st; venue:enlist venue; sym:enlist sym; side:enlist sd; price:enlist px; size:enlist 0.25; trade_id:enlist id)}

/ The worked trades, as the plant carries them: t1 a buy, t2 with no aggressor.
.qt.qpipe.job.crypto_trade_markout.worked:{[]
    update time:source_time+0D00:00:00.2 from .qpipe.transform.crypto_trade_markout_outputs.sample_trades[]}

/ The worked books, as the plant carries them, and one closing book per (pair, source) after the furthest
/ horizon (the reference covers an instant only once a book at or after it has arrived, #2455).
.qt.qpipe.job.crypto_trade_markout.books:{[]
    b:update time:source_time+0D00:00:00.1, market:`crypto from .qpipe.transform.crypto_markout_outputs.sample_books[];
    last_of:select by sym, venue from b;
    b,update time:(.qt.qpipe.job.crypto_trade_markout.t+0D00:00:11)+0D00:00:00.1, source_time:.qt.qpipe.job.crypto_trade_markout.t+0D00:00:11 from 0!last_of}

.qt.qpipe.job.crypto_trade_markout.feed:{[tb;x] .qpipe.job.crypto_trade_markout.on_batch[tb;x]}
.qt.qpipe.job.crypto_trade_markout.tick:{[now] .qpipe.job.crypto_trade_markout.score_ready now}
.qt.qpipe.job.crypto_trade_markout.published:{[] raze {x 2} each .qt.qpipe.job.crypto_trade_markout.sent}

/ What the output-contract suite (test_job_output_contracts.q) drives the job with: the worked trades, the
/ books around them, and the timer once the horizons have passed.
.qt.qpipe.job.crypto_trade_markout.contract_driver:{[]
    .qt.qpipe.job.crypto_trade_markout.feed[`market_data;.qt.qpipe.job.crypto_trade_markout.books[]];
    .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;.qt.qpipe.job.crypto_trade_markout.worked[]];
    .qt.qpipe.job.crypto_trade_markout.tick[.qt.qpipe.job.crypto_trade_markout.t+0D00:00:10]}

.qt.qpipe.job.crypto_trade_markout.key_order:{[t] t iasc flip (string each t`venue; t`fill_id; string t`horizon; string t`kind; string t`step)}

/ --- the table ----------------------------------------------------------------------------

.qt.qpipe.job.crypto_trade_markout.test_the_trades_table_holds_its_columns_and_a_string_id:{[tc]
    s:.qetl.plant.schema `crypto_public_trades;
    .qunit.assertEquals[cols s;`time`source_time`venue`sym`side`price`size`trade_id;"time first (the tickerplant stamps it), then what the recorder sends"];
    m:exec c!t from 0!meta s;
    .qunit.assertEquals[m`side`price`size`source_time;"jffp";"side a long, price and size floats, source_time a timestamp"];
    .qunit.assertEquals[.qetl.plant.nested_columns `crypto_public_trades;enlist `trade_id;"trade_id is a list per row..."];
    .qunit.assertEquals[(exec element from .qetl.plant.elements where table=`crypto_public_trades, column=`trade_id);enlist "C";"...of chars: a string, never a symbol (#3010)"];
    .qunit.assertEquals[exec column from .qetl.plant.sort_rules where table=`crypto_public_trades;`sym`venue`source_time;"sorted by sym, venue, source_time: the clock anti_spoof's window ends on (#3017)"];
    .qunit.assertEquals[exec att from .qetl.plant.sort_rules where table=`crypto_public_trades;`p``;"with p# on sym"]};

.qt.qpipe.job.crypto_trade_markout.test_the_output_has_crypto_markouts_layout_with_a_string_id:{[tc]
    .qunit.assertEquals[cols .qetl.plant.shape `crypto_trade_markout;cols .qetl.plant.shape `crypto_markout;"the long layout of crypto_markout, column for column"];
    .qunit.assertEquals[(exec element from .qetl.plant.elements where table=`crypto_trade_markout, column=`fill_id);enlist "C";"fill_id is the public trade's id: a string"];
    .qunit.assertTrue[`crypto_trade_markout in .qpipe.transform.crypto_markout.domain`datasets;"scored under the crypto domain, so its snapshot lists it beside crypto_markout"]};

/ --- the reshaping and the calculation ------------------------------------------------------

.qt.qpipe.job.crypto_trade_markout.test_an_unknown_aggressor_is_signed_only_for_the_core_and_never_published:{[tc]
    e:.qpipe.transform.crypto_trade_markout_outputs.as_executions .qpipe.transform.crypto_trade_markout_outputs.sample_trades[];
    .qunit.assertEquals[e`side;1 1;"the unknown one is priced as a buy so the core finds its references"];
    .qunit.assertEquals[(e`fee;e`clock);(0 0f;`venue`venue);"no fee, the venue clock"];
    out:.qpipe.transform.crypto_trade_markout_outputs.rows[.qpipe.transform.crypto_trade_markout_outputs.sample_trades[];.qpipe.transform.crypto_markout_outputs.sample_books[]];
    .qunit.assertEquals[exec distinct side from out where fill_id~\:"t2";enlist 0;"but never reaches a row as a direction"]};

.qt.qpipe.job.crypto_trade_markout.test_the_transform_gives_the_hand_worked_rows:{[tc]
    f:`crypto_public_trades`market_data!(.qpipe.transform.crypto_trade_markout_outputs.sample_trades[];.qpipe.transform.crypto_markout_outputs.sample_books[]);
    live:.qetl.transform.apply[`crypto_trade_markout_score;f];
    .qunit.assertEquals[live;delete time from .qpipe.transform.crypto_trade_markout_outputs.sample_rows[];"two trades, two horizons, two components each"];
    .qunit.assertEquals[count live;8;"one row per trade, horizon and kind"]};

.qt.qpipe.job.crypto_trade_markout.test_an_aggressor_buy_followed_by_a_rising_mid_scores_positive_and_a_sell_negative:{[tc]
    books:.qpipe.transform.crypto_markout_outputs.sample_books[];
    mk:{[sd;books]
        t:([] source_time:enlist 2026.09.17D10:00:00; venue:enlist `a; sym:enlist `$"BTC-USDT"; side:enlist sd; price:enlist 62000f; size:enlist 1f; trade_id:enlist enlist "x");
        select from .qpipe.transform.crypto_trade_markout_outputs.rows[t;books] where kind=`total}[;books];
    buy:mk 1;
    sell:mk -1;
    .qunit.assertTrue[all buy[`markout_bps]>0;"the mid rose after an aggressor buy: positive at every horizon"];
    .qunit.assertTrue[all sell[`markout_bps]<0;"and after an aggressor sell the same rise is negative"];
    .qunit.assertEquals[buy`markout_bps;neg sell`markout_bps;"the same move, the opposite sign"];
    .qunit.assertEquals[buy`markout_bps;10000*6 15f%62000;"the hand-worked figures: +6 at 1s and +15 at 10s on a price of 62000"];
    .qunit.assertEquals[buy`markout_net_bps;buy`markout_bps;"no fee: the net figure is the gross one"]};

.qt.qpipe.job.crypto_trade_markout.test_a_trade_with_no_aggressor_has_a_status_and_no_figures_never_a_sign:{[tc]
    out:.qpipe.transform.crypto_trade_markout_outputs.rows[.qpipe.transform.crypto_trade_markout_outputs.sample_trades[];.qpipe.transform.crypto_markout_outputs.sample_books[]];
    u:select from out where side=0;
    s:select from out where side<>0;
    .qunit.assertEquals[count u;count s;"as many rows as the signed trade's: one per horizon and component"];
    .qunit.assertEquals[distinct u`status;enlist `unknown_side;"the status says why"];
    .qunit.assertEquals[distinct s`status;enlist `ok;"and only the unsigned trade carries it"];
    .qunit.assertTrue[all null u`move;"no move"];
    .qunit.assertTrue[all null u`markout_bps;"no bps"];
    .qunit.assertTrue[all null u`markout_net_bps;"no net bps"];
    .qunit.assertTrue[all null u`report_amount;"no money"];
    .qunit.assertEquals[u`ref_t0`ref_t1;s`ref_t0`ref_t1;"the references are true whatever the aggressor was"]};

.qt.qpipe.job.crypto_trade_markout.test_only_what_the_core_can_score_is_kept:{[tc]
    k:.qpipe.job.crypto_trade_markout.keep;
    t0:.qt.qpipe.job.crypto_trade_markout.t;
    btc:.qt.qpipe.job.crypto_trade_markout.btc;
    tr:.qt.qpipe.job.crypto_trade_markout.tr;
    x:(tr[t0;t0;`a;btc;1;62000f;"a1"]),(tr[t0;t0;`a;`EURUSD;1;1.1;"a2"]),(tr[0Np;t0;`a;btc;1;62000f;"a3"]),
        (tr[t0;t0;`a;btc;0;62000f;"a4"]),(tr[t0;t0;`XNAS;`$"BF-B";1;45f;"a5"]);
    .qunit.assertEquals[k x;10010b;"a crypto pair on a venue clock, whatever its aggressor; not FX, not one without a venue time, not another market's"];
    .qunit.assertEquals[k ([] sym:`$("BTC-USDT";"EURUSD"); venue:`a`a);10b;"and the books of BASE-QUOTE pairs"]};

/ --- the job ------------------------------------------------------------------------------

.qt.qpipe.job.crypto_trade_markout.test_the_job_reads_public_trades_and_publishes_its_own_table:{[tc]
    d:.qetl.job.stream.horizons.def `crypto_trade_markout;
    .qunit.assertEquals[(d`events;d`reference;d`outputs);(`crypto_public_trades;`market_data;enlist `crypto_trade_markout);"public trades and books in, its own table out"];
    .qunit.assertFalse[any (d`outputs) in `executions`crypto_markout;"never our own fills' tables"];
    .qunit.assertFalse[`executions in (d`events;d`reference);"and it reads no fill"];
    .qunit.assertEquals[(d`identity;d`event_time;d`ready_on);(`venue`sym`trade_id;`source_time;`both);"a trade is (venue; sym; trade_id), on the venue's clock"];
    .qunit.assertEquals[d`horizon;.qpipe.transform.crypto_markout_outputs.wait[];"the furthest horizon of crypto_markout's spec"];
    .qunit.assertEquals[d`procname;`crypto_trade_markout1;"its own process"]};

.qt.qpipe.job.crypto_trade_markout.test_every_horizon_of_the_crypto_spec_is_scored:{[tc]
    .qt.qpipe.job.crypto_trade_markout.feed[`market_data;.qt.qpipe.job.crypto_trade_markout.books[]];
    .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;.qt.qpipe.job.crypto_trade_markout.worked[]];
    .qt.qpipe.job.crypto_trade_markout.tick[.qt.qpipe.job.crypto_trade_markout.t+0D00:00:05];
    .qunit.assertEquals[count .qt.qpipe.job.crypto_trade_markout.sent;0;"the books reach past +10s, but only 5s have elapsed"];
    .qt.qpipe.job.crypto_trade_markout.tick[.qt.qpipe.job.crypto_trade_markout.t+0D00:00:10];
    p:.qt.qpipe.job.crypto_trade_markout.published[];
    .qunit.assertEquals[asc distinct p`horizon;(.qpipe.transform.crypto_markout_outputs.job_spec)`horizons;"every horizon the spec declares"];
    .qunit.assertEquals[count p;8;"two trades, two horizons, two components"];
    .qunit.assertEquals[cols p;cols .qpipe.transform.crypto_trade_markout_outputs.out;"the plant table without time, which the plant stamps"];
    .qunit.assertEquals[p;delete time from .qpipe.transform.crypto_trade_markout_outputs.sample_rows[];"the worked rows"]};

/ A quote_group in the shared job spec: the legs leave the members' pairs out, so the job must offer them as alternatives, or it neither
/ waits for their books nor hands them to its transform, and every row is `unavailable.
.qt.qpipe.job.crypto_trade_markout.test_a_trade_of_a_quote_group_waits_for_and_is_priced_from_the_groups_books:{[tc]
    sp:.qpipe.transform.crypto_markout_outputs.job_spec;
    `.qpipe.transform.crypto_markout_outputs.job_spec set sp,(enlist `quote_group)!enlist `USDT`USD;
    r:@[{[u]
        .qpipe.transform.crypto_markout_outputs.pin[];
        .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;.qt.qpipe.job.crypto_trade_markout.worked[]];
        .qt.qpipe.job.crypto_trade_markout.tick[.qt.qpipe.job.crypto_trade_markout.t+0D00:00:10];
        early:count .qt.qpipe.job.crypto_trade_markout.sent;
        .qt.qpipe.job.crypto_trade_markout.feed[`market_data;.qt.qpipe.job.crypto_trade_markout.books[]];
        .qt.qpipe.job.crypto_trade_markout.tick[.qt.qpipe.job.crypto_trade_markout.t+0D00:00:11];
        (early;.qt.qpipe.job.crypto_trade_markout.published[])};::;{[e] e}];
    `.qpipe.transform.crypto_markout_outputs.job_spec set sp;
    if[10h=type r; 'r];
    .qunit.assertEquals[r 0;0;"no member of the group has a book yet: the trades wait"];
    p:select from r[1] where fill_id like "t1", kind=`total;
    .qunit.assertEquals[(p`status;p`ref_t0;p`ref_t1);(`ok`ok;62006 62006f;62006 62015f);"BTC-USDT's books price it, as they do without the group"]};

.qt.qpipe.job.crypto_trade_markout.test_a_redelivered_trade_is_scored_once:{[tc]
    .qt.qpipe.job.crypto_trade_markout.feed[`market_data;.qt.qpipe.job.crypto_trade_markout.books[]];
    w:.qt.qpipe.job.crypto_trade_markout.worked[];
    .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;w];
    .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;w];
    .qt.qpipe.job.crypto_trade_markout.tick[.qt.qpipe.job.crypto_trade_markout.t+0D00:00:10];
    .qunit.assertEquals[count .qt.qpipe.job.crypto_trade_markout.published[];8;"the identity is (venue; trade_id), a string"];
    .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;w];
    .qt.qpipe.job.crypto_trade_markout.tick[.qt.qpipe.job.crypto_trade_markout.t+0D00:00:11];
    .qunit.assertEquals[count .qt.qpipe.job.crypto_trade_markout.published[];8;"nor again after it was scored, within `remember`"]};

.qt.qpipe.job.crypto_trade_markout.test_the_published_ids_are_strings_and_the_symbol_space_does_not_grow:{[tc]
    .qt.qpipe.job.crypto_trade_markout.feed[`market_data;.qt.qpipe.job.crypto_trade_markout.books[]];
    .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;.qt.qpipe.job.crypto_trade_markout.worked[]];
    .qt.qpipe.job.crypto_trade_markout.tick[.qt.qpipe.job.crypto_trade_markout.t+0D00:00:10];
    p:.qt.qpipe.job.crypto_trade_markout.published[];
    .qunit.assertTrue[all 10h=type each p`fill_id;"every published id is a char vector"];
    .qunit.assertEquals[asc distinct p`fill_id;("t1";"t2");"the venue's ids, as sent"]};

/ --- a live row is the row a refill writes ------------------------------------------------

.qt.qpipe.job.crypto_trade_markout.test_live_output_equals_backfill_output_on_the_same_trades_and_books:{[tc]
    f:.qpipe.source.hdb_crypto_trade_markouts.fixture[];
    books:update time:source_time+0D00:00:00.1 from f`market_data;
    / the reference covers an instant only once a later row has arrived: one closing book per (pair, source)
    last_of:select by sym, venue from books;
    all_books:books,update time:2026.09.17D11:00:00.1, source_time:2026.09.17D11:00:00 from 0!last_of;
    .qt.qpipe.job.crypto_trade_markout.feed[`market_data;all_books];
    .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;update time:source_time+0D00:00:00.2 from f`crypto_public_trades];
    .qt.qpipe.job.crypto_trade_markout.tick[2026.09.17D11:00:30];
    live:.qt.qpipe.job.crypto_trade_markout.key_order .qt.qpipe.job.crypto_trade_markout.published[];
    twin:.qt.qpipe.job.crypto_trade_markout.key_order delete time from .qetl.transform.apply[`hdb_crypto_trade_markout_long;f];
    .qunit.assertTrue[0<count live;"the live job scored"];
    .qunit.assertEquals[live;twin;"identical rows: the same calculation, the same inputs"];
    .qunit.assertEquals[asc exec distinct fill_id from live;("t1";"t2";"t3";"t4");"the EURUSD print is excluded by both"];
    .qunit.assertEquals[exec distinct status from live where fill_id~\:"t3";enlist `unknown_side;"the trade with no aggressor is unsigned in both"]};

.qt.qpipe.job.crypto_trade_markout.test_the_twin_is_declared_over_the_same_transform_and_table:{[tc]
    .qunit.assertEquals[(.qetl.job.stream.horizons.def `crypto_trade_markout)`transform;`crypto_trade_markout_score;"the live job's"];
    d:.qetl.job.bounded.def `hdb_crypto_trade_markout_backfill;
    .qunit.assertEquals[(d`window_column;d`on_conflict;d`dataset);(`source_time;`replace;`crypto_trade_markout);"replaced on the trade's time, into the live job's table"]};

/ #3102: signed and unsigned trades are scored in one core run; the rows are the two-run composition's. #3147: an identity delivered both with and without an aggressor is its last delivery
.qt.qpipe.job.crypto_trade_markout.test_one_run_gives_the_rows_of_scoring_signed_and_unsigned_apart:{[t]
    books:.qpipe.transform.crypto_markout_outputs.sample_books[];
    tr:.qpipe.transform.crypto_trade_markout_outputs.sample_trades[];
    mix:tr,([] source_time:2#2026.09.17D10:00:00; venue:2#`a; sym:2#`$"BTC-USDT"; side:-1 0; price:2#62000f; size:0.5 0.2; trade_id:("t3";"t4"));
    apart:{[mix;books]
        sg:(mix`side) in 1 -1;
        (cols .qetl.plant.shape `crypto_trade_markout)#(.qpipe.transform.crypto_trade_markout_outputs.scored[mix where sg;books]),.qpipe.transform.crypto_trade_markout_outputs.unsigned .qpipe.transform.crypto_trade_markout_outputs.scored[mix where not sg;books]}[mix;books];
    .qunit.assertEquals[.qpipe.transform.crypto_trade_markout_outputs.rows[mix;books];apart;"one run: the rows of two runs, signed first"];
    dup:tr,([] source_time:enlist 2026.09.17D10:00:00; venue:enlist `a; sym:enlist `$"BTC-USDT"; side:enlist -1; price:enlist 62000f; size:enlist 0.1; trade_id:enlist "t2");
    both:.qpipe.transform.crypto_trade_markout_outputs.rows[dup;books];
    t2:select from both where fill_id~\:"t2";
    .qunit.assertEquals[count t2;4;"t2 delivered unsigned then signed is one set of rows: one per horizon and component, not two that contradict each other under one key"];
    .qunit.assertEquals[(distinct t2`side;distinct t2`size);(enlist -1;enlist 0.1);"the last delivery's: the signed sell"];
    .qunit.assertEquals[count distinct `fill_id`horizon`kind`step#both;count both;"no key appears twice"];
    back:.qpipe.transform.crypto_trade_markout_outputs.rows[(-1#dup),tr;books];
    .qunit.assertEquals[distinct exec side from back where fill_id~\:"t2";enlist 0;"and delivered signed then unsigned, it is the unsigned one"]};

/ #3147 HDB-9: a trade with no aggressor and no book is unpriced, and says so - unknown_side would read as priced but unsigned
.qt.qpipe.job.crypto_trade_markout.test_an_unsigned_trade_with_no_book_is_unavailable_not_unknown_side:{[t]
    books:.qpipe.transform.crypto_markout_outputs.sample_books[];
    tr:.qpipe.transform.crypto_trade_markout_outputs.sample_trades[];
    r:.qpipe.transform.crypto_trade_markout_outputs.rows[tr;0#books];
    .qunit.assertEquals[distinct exec status from r where fill_id~\:"t2";enlist `unavailable;"no book: unavailable, as the signed trade beside it is"];
    .qunit.assertEquals[distinct exec side from r where fill_id~\:"t2";enlist 0;"still unsigned"];
    .qunit.assertEquals[distinct exec status from .qpipe.transform.crypto_trade_markout_outputs.rows[tr;books] where fill_id~\:"t2";enlist `unknown_side;"and with its books, priced but unsigned"]};

/ #3149: a venue numbers its public trades per symbol, so trade 4242 on two pairs is two trades
.qt.qpipe.job.crypto_trade_markout.test_one_trade_id_on_two_pairs_is_two_trades:{[tc]
    one:update trade_id:enlist "4242" from 1#.qt.qpipe.job.crypto_trade_markout.worked[];
    two:one,update sym:`$"ETH-USDT", price:3000f from one;
    .qt.qpipe.job.crypto_trade_markout.feed[`crypto_public_trades;two];
    .qunit.assertEquals[.qpipe.job.crypto_trade_markout.pending`sym;two`sym;"neither replaces the other in the queue"]};

/ #3263 GROWTH-2: every public trade's identity was interned as a symbol venue|sym|trade_id, so
/ the symbol table grew by one entry per trade for the life of the process. It is a string.
.qt.qpipe.job.crypto_trade_markout.test_scoring_trades_interns_no_symbol_per_trade:{[t]
    n:2000;
    tr:([] source_time:n#2026.09.17D10:00:00; venue:n#`a; sym:n#`$"BTC-USDT"; side:n#1; price:n#62000f; size:n#0.1;
        trade_id:{"g3263-",string x} each til n);
    books:.qpipe.transform.crypto_markout_outputs.sample_books[];
    .qpipe.transform.crypto_trade_markout_outputs.rows[1#tr;books];
    before:.Q.w[]`syms;
    .qpipe.transform.crypto_trade_markout_outputs.rows[tr;books];
    .qunit.assertTrue[(n div 10)>(.Q.w[]`syms)-before;"two thousand trades add no symbol each"]};
