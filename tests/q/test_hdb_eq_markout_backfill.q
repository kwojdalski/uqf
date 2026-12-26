/ test_hdb_eq_markout_backfill.q - the hdb_eq_markouts source and its bounded worker
/ (.qpipe.source.hdb_eq_markouts, .qpipe.job.hdb_eq_markout_backfill, #1981).
/ .
/ No HDB is needed. The live path is driven through a stand-in handle that evaluates each
/ query against in-memory `executions` and `market_data`, so what is proven is everything on
/ this side of the wire: which two queries a window sends, over which bounds, and which rows
/ come back. The scoring is the worker's transform, so it is asserted through that - the same
/ call a window makes. The live-versus-refill claim itself (a refilled row is the row the live
/ job publishes) is test_eq_markout.q's.
/ .
/ The fixture's day (src/etl/sources/hdb_eq_markouts.q), 2026.02.25, a winter day whose session is
/ [14:30, 21:00) UTC: an AAPL buy on the venue clock (e1), a META sell ten seconds before the close
/ (e3), an AAPL buy on the RECEIPT clock (e2, which the venue-clock books cannot price) and a
/ EURUSD fill on another venue, which is not an equity fill and is never read (e4).


.qt.qpipe.job.hdb_eq_markout_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

/ Two inputs, scored as a window scores them.
.qt.qpipe.job.hdb_eq_markout_backfill.scored:{[inputs] .qetl.transform.apply[`hdb_eq_markout_long;inputs]}

/ The fixture's day.
.qt.qpipe.job.hdb_eq_markout_backfill.day:{[] (2026.02.25D00:00:00.000000000;2026.02.26D00:00:00.000000000)}

.qt.qpipe.job.hdb_eq_markout_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    .qt.support.reset_snapshots[];
    }

.qt.qpipe.job.hdb_eq_markout_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_EQ_MARKOUTS;""];
    .qetl.job.bounded.state.release_lock `hdb_eq_markout_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_eq_markout_backfill;
    `eq_markout set 0#.qetl.plant.shape `eq_markout;
    .qt.support.reset_snapshots[];
    }

.qt.qpipe.job.hdb_eq_markout_backfill.tearDown_release:{[] .qpipe.job.hdb_eq_markout_backfill.cleanup[];}

/ --- the declaration ---------------------------------------------------------------

.qt.qpipe.job.hdb_eq_markout_backfill.test_the_worker_is_keyed_and_windowed_so_a_refill_replaces_the_live_rows:{[t]
    d:.qetl.job.bounded.def `hdb_eq_markout_backfill;
    .qunit.assertEquals[d`target_key;`venue`sym`fill_id`horizon`kind`step;"the identity of a component"];
    .qunit.assertEquals[(d`window_column;d`on_conflict;d`dataset);(`source_time;`replace;`eq_markout);"replaced on the execution's time, into the live job's table"]};

/ --- scoring ------------------------------------------------------------------------

.qt.qpipe.job.hdb_eq_markout_backfill.test_the_scoring_is_a_verified_transform:{[t]
    .qunit.assertTrue[all exec passed from .qetl.transform.verify `hdb_eq_markout_long;"the hand-worked example and the empty case"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_the_twin_scores_what_the_live_transform_scores_and_keeps_the_cores_time:{[t]
    f:.qpipe.source.hdb_eq_markouts.fixture[];
    r:.qt.qpipe.job.hdb_eq_markout_backfill.scored[f];
    live:.qetl.transform.apply[`eq_markout_score;f];
    .qunit.assertEquals[delete time from r;live;"the same rows"];
    .qunit.assertEquals[r`time;(r`source_time)+0D00:01:00;"time is source_time plus the furthest horizon"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_the_fixtures_rows_are_the_hand_worked_ones:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.scored[.qpipe.source.hdb_eq_markouts.fixture[]];
    .qunit.assertEquals[asc exec distinct fill_id from r;("e1";"e2";"e3");"the EURUSD fill is another venue's"];
    .qunit.assertEquals[count r;18;"three executions, three horizons, a total and an execution component each"];
    t1:select from r where kind=`total;
    / e1: a buy at 271.50. The mids are 271.375 at the fill, then 271.625, 271.875 and 272.125.
    .qunit.assertEquals[exec move from t1 where fill_id~\:"e1";0.125 0.375 0.625;"e1's moves at 5s, 30s and 1min"];
    .qunit.assertEquals[exec markout_bps from t1 where fill_id~\:"e1";10000*0.125 0.375 0.625%271.5;"in bps of the price"];
    .qunit.assertEquals[exec report_amount from t1 where fill_id~\:"e1";12.5 37.5 62.5;"times 100 shares, in USD"];
    .qunit.assertEquals[exec move from r where fill_id~\:"e1",kind=`execution;3#-0.125;"the fill itself paid 0.125 over the mid"];
    / e3: a sell at 643.25 ten seconds before the close, mid 643.00 at the fill and 642.50 at 20:59:55.
    .qunit.assertEquals[exec status from t1 where fill_id~\:"e3";3#`ok;"+5s is inside the session, +30s and +1min are after the close and read at it (#3573)"];
    .qunit.assertEquals[exec move from t1 where fill_id~\:"e3";3#0.75;"the sell gained 0.75 by 20:59:55, and by the close the 20:59:54 mid is still the last book"];
    .qunit.assertEquals[exec move from r where fill_id~\:"e3",kind=`execution,horizon=0D00:00:05;enlist 0.25;"and 0.25 against the mid at the fill"];
    .qunit.assertEquals[exec report_amount from t1 where fill_id~\:"e3";3#7.5;"worth 10 shares x 0.75 on each horizon, the capped ones included"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_horizon_that_lands_exactly_on_the_close_is_read_on_the_book_as_of_it:{[t]
    / a sell at 20:59:55 with a 5s horizon lands on 21:00:00, the instant the session ends; the other two horizons are capped to it
    f:.qpipe.source.hdb_eq_markouts.fixture[];
    e:update source_time:2026.02.25D20:59:55, fill_id:(count i)#enlist "edge" from select from f[`executions] where fill_id~\:"e3";
    r:.qt.qpipe.job.hdb_eq_markout_backfill.scored[`executions`market_data!(e;f`market_data)];
    t1:select from r where kind=`total;
    .qunit.assertEquals[exec status from t1;3#`ok;"the close instant is read on the last book at or before it"];
    .qunit.assertEquals[count distinct exec move from t1;1;"and +5s, +30s and +1min are one reading: the same book at the same instant"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_fill_on_the_receipt_clock_is_refused_not_scored_against_venue_books:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.scored[.qpipe.source.hdb_eq_markouts.fixture[]];
    f3:select from r where fill_id~\:"e2";
    .qunit.assertEquals[distinct f3`status;enlist `clock_mismatch;"every row of e2 says why it is unpriced"];
    .qunit.assertTrue[all null f3`markout_bps;"and carries no bps from a clock it does not share"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_fill_of_another_venue_is_not_scored_even_if_handed_over:{[t]
    f:.qpipe.source.hdb_eq_markouts.fixture[];
    mixed:`executions`market_data!((f`executions),select source_time, venue, sym, side, size, price, fill_id, clock from .qpipe.source.hdb_eq_markouts.raw_executions[] where venue=`a;f`market_data);
    .qunit.assertEquals[asc exec distinct fill_id from .qt.qpipe.job.hdb_eq_markout_backfill.scored[mixed];("e1";"e2";"e3");"the transform itself leaves the FX fill out"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_no_executions_score_to_nothing_whatever_the_books_hold:{[t]
    inputs:@[.qpipe.source.hdb_eq_markouts.fixture[];`executions;0#];
    .qunit.assertEquals[.qt.qpipe.job.hdb_eq_markout_backfill.scored[inputs];0#.qetl.plant.shape `eq_markout;"the primary input owns the window"]};

/ --- the quality gate and facts -----------------------------------------------------------

.qt.qpipe.job.hdb_eq_markout_backfill.test_the_gate_passes_the_fixture_and_names_what_it_refuses:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.scored[.qpipe.source.hdb_eq_markouts.fixture[]];
    f0:.qpipe.job.hdb_eq_markout_backfill.quality_check r;
    .qunit.assertEquals[(f0`check;f0`status);(enlist `config_unpinned;enlist `fail);"rows naming a configuration nobody recorded are refused"];
    .qpipe.transform.eq_markout_outputs.pin[];
    .qunit.assertEquals[count .qpipe.job.hdb_eq_markout_backfill.quality_check r;0;"clean"];
    bad:update markout_bps:0w from r where i=0;
    f:.qpipe.job.hdb_eq_markout_backfill.quality_check bad;
    .qunit.assertEquals[(f`check;f`status);(enlist `infinite_bps;enlist `fail);"an infinite markout is refused by name"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_the_facts_count_executions_horizons_the_unpriced_and_the_wrong_clock:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.scored[.qpipe.source.hdb_eq_markouts.fixture[]];
    .qunit.assertEquals[.qpipe.job.hdb_eq_markout_backfill.facts r;`executions`horizons`unpriced`clock_mismatch`config_id`status_counts!(3;3;0;1;enlist .qpipe.transform.eq_markout_outputs.config_id;`ok`clock_mismatch!12 6);
        "three executions at three horizons; e3, across the close, is read at it and priced; e2 is on the wrong clock - each counted once, not per horizon (#3147); one configuration"];
    .qunit.assertEquals[.qpipe.job.hdb_eq_markout_backfill.facts 0#r;(enlist `span)!enlist "empty window";"and an empty window says so"]};

/ --- a run ----------------------------------------------------------------------------------

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_run_writes_every_component_into_eq_markout:{[t]
    .qpipe.job.hdb_eq_markout_backfill.init[.qt.qpipe.job.hdb_eq_markout_backfill.spec_for[`v1;.qt.qpipe.job.hdb_eq_markout_backfill.day[]0;.qt.qpipe.job.hdb_eq_markout_backfill.day[]1]];
    r:.qpipe.job.hdb_eq_markout_backfill.run[];
    .qunit.assertEquals[(r`state;count get `eq_markout);(`completed;18);"every component of every equity execution lands"];
    .qunit.assertEquals[cols get `eq_markout;cols .qetl.plant.shape `eq_markout;"in eq_markout's own columns, as the live job writes them"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_restatement_replaces_rather_than_duplicates:{[t]
    .qpipe.job.hdb_eq_markout_backfill.init[.qt.qpipe.job.hdb_eq_markout_backfill.spec_for[`v1;.qt.qpipe.job.hdb_eq_markout_backfill.day[]0;.qt.qpipe.job.hdb_eq_markout_backfill.day[]1]];
    .qpipe.job.hdb_eq_markout_backfill.run[];
    .qpipe.job.hdb_eq_markout_backfill.cleanup[];
    .qpipe.job.hdb_eq_markout_backfill.init[.qt.qpipe.job.hdb_eq_markout_backfill.spec_for[`v2;.qt.qpipe.job.hdb_eq_markout_backfill.day[]0;.qt.qpipe.job.hdb_eq_markout_backfill.day[]1]];
    .qpipe.job.hdb_eq_markout_backfill.run[];
    .qunit.assertEquals[count get `eq_markout;18;"still one row per component"]};

/ --- the live path, against a stand-in HDB ----------------------------------------------------

.qt.qpipe.job.hdb_eq_markout_backfill.sent:()

/ A handle that runs each query here, recording the bounds it was asked for.
.qt.qpipe.job.hdb_eq_markout_backfill.hdb:{[msg] .qt.qpipe.job.hdb_eq_markout_backfill.sent,:enlist 1_msg; value msg}

/ The HDB's two tables as it holds them: date-partitioned, market_data carrying its market.
.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb:{[f]
    had:{[nm] $[nm in key `.; (1b;get nm); (0b;::)]} each `executions`market_data;
    `executions set update date:`date$source_time from .qpipe.source.hdb_eq_markouts.raw_executions[];
    `market_data set .qt.support.stand_in_market_data .qpipe.source.hdb_eq_markouts.raw_market_data[];
    `.qt.qpipe.job.hdb_eq_markout_backfill.sent set ();
    r:@[f;::;{[e] `threw,e}];
    {[nm;k] $[first k; nm set last k; ![`.;();0b;enlist nm]]}'[`executions`market_data;had];
    r}

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_window_sends_two_queries_reading_books_past_its_end:{[t]
    w:2026.02.25D14:00:00 2026.02.25D21:00:00;
    `.qt.qpipe.job.hdb_eq_markout_backfill.w set w;
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qpipe.source.hdb_eq_markouts.query[.qt.qpipe.job.hdb_eq_markout_backfill.hdb;.qt.qpipe.job.hdb_eq_markout_backfill.w 0;.qt.qpipe.job.hdb_eq_markout_backfill.w 1]};
    .qunit.assertEquals[count .qt.qpipe.job.hdb_eq_markout_backfill.sent;2;"one query for the executions, one for the books"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_eq_markout_backfill.sent 0;w;"executions over the window itself"];
    a:first .qt.qpipe.job.hdb_eq_markout_backfill.sent 1;
    spec:.qpipe.transform.eq_markout_outputs.job_spec;
    .qunit.assertEquals[a`read_from;(w 0)-spec[`max_age]+0D00:00:00.000000001;"no book older than the reference's max_age before the window's start, less the nanosecond t0 reads before the fill (the grid has no negative horizon)"];
    .qunit.assertEquals[(a`skew;a`venues);(1;.qetl.venue.venues_of `equity);"a day either side, the equity venues only"];
    .qunit.assertEquals[asc distinct (a`probes)`sym;`AAPL`META;"only the symbols the executions trade"];
    .qunit.assertEquals[key r;`executions`market_data;"both inputs, raw - the scoring is the transform's"];
    .qunit.assertEquals[asc exec distinct fill_id from r`executions;("e1";"e2";"e3");"the equity venue's fills only: the FX fill of the shared table is not read"];
    .qunit.assertEquals[asc distinct (r`market_data)`venue;enlist `XNAS;"and its books only"];
    .qunit.assertEquals[count .qt.qpipe.job.hdb_eq_markout_backfill.scored r;18;"the window's three equity executions, scored"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_the_live_path_scores_exactly_as_the_fixture_does:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qpipe.source.hdb_eq_markouts.query[.qt.qpipe.job.hdb_eq_markout_backfill.hdb;(.qt.qpipe.job.hdb_eq_markout_backfill.day[])0;(.qt.qpipe.job.hdb_eq_markout_backfill.day[])1]};
    .qunit.assertTrue[.qetl.source.validate[`hdb_eq_markouts;r];"the live inputs satisfy both contracts"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_eq_markout_backfill.scored[r];.qt.qpipe.job.hdb_eq_markout_backfill.scored[.qpipe.source.hdb_eq_markouts.fixture[]];"live and fixture agree"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_only_the_books_the_symbols_need_are_read:{[t]
    / AAPL and META fills need AAPL and META; an MSFT book on the same venue exists and is not read
    extra:{
        `market_data set .qt.support.stand_in_market_data (.qpipe.source.hdb_eq_markouts.raw_market_data[]),
            update sym:`MSFT from 2#.qpipe.source.hdb_eq_markouts.raw_market_data[];
        `executions set update date:`date$source_time from .qpipe.source.hdb_eq_markouts.raw_executions[];
        .qpipe.source.hdb_eq_markouts.query[.qt.qpipe.job.hdb_eq_markout_backfill.hdb;2026.02.25D14:00:00;2026.02.25D21:00:00]};
    `.qt.qpipe.job.hdb_eq_markout_backfill.extra set extra;
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.extra[]};
    .qunit.assertFalse[`MSFT in distinct (r`market_data)`sym;"a symbol no execution trades"]};

/ A META sell 10s before the close and the given venue spelling; the books are XNAS's, one at 20:59:57, between the fill's +5s and the close.
.qt.qpipe.job.hdb_eq_markout_backfill.close_query:{[v]
    `executions set ([] date:enlist 2026.02.25; source_time:enlist 2026.02.25D20:59:50; venue:enlist v; sym:enlist `META;
        side:enlist -1; size:enlist 10f; price:enlist 643.25; fill_id:enlist "c1"; clock:enlist `venue);
    `market_data set .qt.support.stand_in_market_data ([] source_time:2026.02.25D20:59:49 2026.02.25D20:59:57 2026.02.25D21:00:10; market:3#`equity;
        sym:3#`META; venue:3#`XNAS; bid:642.75 640.25 630.75; ask:643.25 640.75 631.25; clock:3#`venue);
    .qpipe.source.hdb_eq_markouts.query[.qt.qpipe.job.hdb_eq_markout_backfill.hdb;2026.02.25D20:00:00;2026.02.25D21:00:00]}

/ the twin probes the close as well as t0+h, so a capped horizon is priced on the book at the close, as the live job prices it
.qt.qpipe.job.hdb_eq_markout_backfill.test_a_horizon_past_the_close_is_priced_on_the_book_at_the_close_as_the_live_job_does:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.close_query `XNAS};
    twin:.qt.qpipe.job.hdb_eq_markout_backfill.scored r;
    live:.qetl.transform.apply[`eq_markout_score;r];
    .qunit.assertEquals[delete time from twin;live;"the twin's rows are the live job's"];
    .qunit.assertEquals[exec distinct ref_t1 from twin where kind=`total,horizon>0D00:00:05;enlist 640.5;"+30s and +1min are read at the close: the 20:59:57 mid, not the 20:59:49 one"]};

/ market_of is case-insensitive, so a fill on `xnas is an equity fill and the twin reads it
.qt.qpipe.job.hdb_eq_markout_backfill.test_a_fill_on_a_lower_case_equity_venue_is_read:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.close_query `xnas};
    .qunit.assertEquals[(r`executions)`fill_id;enlist "c1";"the lower-case venue is the equity venue"];
    f:{`executions set update venue:`xnas from get `executions; .qpipe.source.hdb_eq_markouts.complete_through[.qt.qpipe.job.hdb_eq_markout_backfill.hdb]};
    `.qt.qpipe.job.hdb_eq_markout_backfill.lc set f;
    c:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.lc[]}};
    .qunit.assertEquals[c;2026.02.25D21:00:20-0D00:01:00;"complete_through counts the xnas fills too: the books bound it, not -0Wp for want of an equity fill"]};

/ One AAPL buy at 15:00:03 and the books given: the stand-in HDB's two tables, then the query over 15:00 to 16:00.
.qt.qpipe.job.hdb_eq_markout_backfill.early_query:{[times]
    `executions set ([] date:enlist 2026.02.25; source_time:enlist 2026.02.25D15:00:03; venue:enlist `XNAS; sym:enlist `AAPL;
        side:enlist 1; size:enlist 100f; price:enlist 271.5; fill_id:enlist "n1"; clock:enlist `venue);
    `market_data set .qt.support.stand_in_market_data ([] source_time:times; market:(count times)#`equity;
        sym:(count times)#`AAPL; venue:(count times)#`XNAS; bid:(count times)#271.25; ask:(count times)#271.5; clock:(count times)#`venue);
    .qpipe.source.hdb_eq_markouts.query[.qt.qpipe.job.hdb_eq_markout_backfill.hdb;2026.02.25D15:00:00;2026.02.25D16:00:00]}

.qt.qpipe.job.hdb_eq_markout_backfill.test_an_execution_early_in_a_window_is_priced_by_the_book_just_before_it:{[t]
    / the AAPL book live at 15:00:03 was set at 14:59:59 - before the window, within max_age
    `.qt.qpipe.job.hdb_eq_markout_backfill.times set 2026.02.25D14:59:59 2026.02.25D15:30:00;
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.early_query[.qt.qpipe.job.hdb_eq_markout_backfill.times]};
    s:select from .qt.qpipe.job.hdb_eq_markout_backfill.scored r where kind=`execution, horizon=0D00:00:05;
    .qunit.assertEquals[s`ref_t0;enlist 271.375;"priced against the 14:59:59 mid (271.375), not null"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_the_book_before_a_window_is_bounded_by_the_references_max_age:{[t]
    `.qt.qpipe.job.hdb_eq_markout_backfill.times set enlist 2026.02.25D14:58:00;
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.early_query[.qt.qpipe.job.hdb_eq_markout_backfill.times]};
    .qunit.assertEquals[count r`market_data;0;"a book two minutes before the window is past the minute max_age: scoring would ignore it, so it is not fetched"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_window_without_executions_does_not_read_books:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qpipe.source.hdb_eq_markouts.query[.qt.qpipe.job.hdb_eq_markout_backfill.hdb;2026.02.25D12:00:00;2026.02.25D13:00:00]};
    .qunit.assertEquals[(count .qt.qpipe.job.hdb_eq_markout_backfill.sent;count r`executions;count r`market_data);(1;0;0);"no executions, no book query"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_eq_markouts;r];"and both inputs still in their contracts' shape"]};

/ --- readiness: reference data that has not landed is not a scored window (#1927) ------------

/ Run the day with the source's fixture replaced by `f`, then put the real one back.
.qt.qpipe.job.hdb_eq_markout_backfill.run_with:{[f]
    keep:(.qetl.source.def `hdb_eq_markouts)`fixture;
    .[`.qetl.source.sources;(`hdb_eq_markouts;`fixture);:;f];
    d:.qt.qpipe.job.hdb_eq_markout_backfill.day[];
    .qpipe.job.hdb_eq_markout_backfill.init[.qt.qpipe.job.hdb_eq_markout_backfill.spec_for[`v1;d 0;d 1]];
    r:@[{.qpipe.job.hdb_eq_markout_backfill.run[]};::;{[e] `threw,e}];
    .qpipe.job.hdb_eq_markout_backfill.cleanup[];
    .[`.qetl.source.sources;(`hdb_eq_markouts;`fixture);:;keep];
    if[`threw~first r; 'last r];
    r}

/ Executions with no books at all, as the HDB is before market_data lands.
.qt.qpipe.job.hdb_eq_markout_backfill.no_books:{[]
    `executions`market_data!((.qpipe.source.hdb_eq_markouts.fixture[])`executions;0#.qpipe.source.hdb_eq_markouts.supporting`market_data)}

.qt.qpipe.job.hdb_eq_markout_backfill.covered:{[]
    v:.qetl.source.fixture_version `v1;
    .qetl.coverage.is_covered[`eq_markout;`;v;.z.p;2026.02.25D15:00:00;2026.02.25D16:00:00]}

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_window_with_executions_and_no_books_is_not_claimed_and_replans_once_they_land:{[t]
    r:.qt.qpipe.job.hdb_eq_markout_backfill.run_with[.qt.qpipe.job.hdb_eq_markout_backfill.no_books];
    .qunit.assertEquals[(r`state;r`windows_failed;count get `eq_markout);(`partial;2;0);
        "the 15:00 and 20:00 windows, the two with fills, are refused, nothing is written, and the run says it is partial"];
    .qunit.assertFalse[.qt.qpipe.job.hdb_eq_markout_backfill.covered[];"no coverage for the window that could not be scored"];
    r2:.qt.qpipe.job.hdb_eq_markout_backfill.run_with[.qpipe.source.hdb_eq_markouts.fixture];
    .qunit.assertEquals[(r2`state;r2`windows_completed;count get `eq_markout);(`completed;2;18);
        "the books landed: only those two windows replan, at the same version, and are scored"];
    .qunit.assertEquals[count select from get `eq_markout where status=`unavailable,kind=`total;0;
        "scored for real: e3's horizons across the close are read at it, so none is unavailable"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_window_with_no_executions_is_still_covered:{[t]
    none:{`executions`market_data!(0#((.qpipe.source.hdb_eq_markouts.fixture[])`executions);0#.qpipe.source.hdb_eq_markouts.supporting`market_data)};
    r:.qt.qpipe.job.hdb_eq_markout_backfill.run_with[none];
    .qunit.assertEquals[(r`state;r`windows_failed;count get `eq_markout);(`completed;0;0);"nothing to score is not a missing reference"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_executions_with_no_books_are_not_ready:{[t]
    b:.qt.qpipe.job.hdb_eq_markout_backfill.no_books[];
    .qunit.assertEquals[count .qpipe.source.hdb_eq_markouts.ready[b;2026.02.25D00:00;2026.02.26D00:00];1;
        "equity executions and no books at all: one unmet requirement"];
    .qunit.assertEquals[.qpipe.source.hdb_eq_markouts.ready[.qpipe.source.hdb_eq_markouts.fixture[];2026.02.25D00:00;2026.02.26D00:00];();
        "and with the books, nothing is unmet"]};

/ --- readiness: the window's end plus the furthest horizon must be inside the books -----

.qt.qpipe.job.hdb_eq_markout_backfill.test_complete_through_is_the_latest_equity_book_less_the_furthest_horizon:{[t]
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qpipe.source.hdb_eq_markouts.complete_through[.qt.qpipe.job.hdb_eq_markout_backfill.hdb]}};
    .qunit.assertEquals[r;2026.02.25D21:00:20-0D00:01:00;"the last equity book is at 21:00:20 and the furthest horizon is a minute"]};

/ #3147 HDB-1: the books of 02.26 have landed and its fills (eq_fills_backfill's road) have not, and an FX fill of 02.26 says nothing about them
.qt.qpipe.job.hdb_eq_markout_backfill.test_complete_through_stops_at_the_newest_equity_execution:{[t]
    f:{`market_data set .qt.support.stand_in_market_data (.qpipe.source.hdb_eq_markouts.raw_market_data[]),
            ([] source_time:enlist 2026.02.26D20:00:00; sym:enlist `AAPL; venue:enlist `XNAS; market:enlist `equity;
                bid:enlist 271.; ask:enlist 271.5; clock:enlist `venue);
        `executions set (get `executions),update date:`date$source_time from ([] source_time:enlist 2026.02.26D20:00:00; venue:enlist `a; sym:enlist `EURUSD;
            side:enlist 1; size:enlist 1e6; price:enlist 1.1; fill_id:enlist "fx"; fee:enlist 0f; fee_ccy:enlist `USD; clock:enlist `venue);
        .qpipe.source.hdb_eq_markouts.complete_through[.qt.qpipe.job.hdb_eq_markout_backfill.hdb]};
    `.qt.qpipe.job.hdb_eq_markout_backfill.fills_late set f;
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.fills_late[]};
    .qunit.assertEquals[r;2026.02.25D20:59:50;"no further than e3, the newest equity fill: 02.26 is not planned before its fills land"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_a_newer_fx_book_does_not_vouch_for_equities:{[t]
    f:{`market_data set .qt.support.stand_in_market_data (.qpipe.source.hdb_eq_markouts.raw_market_data[]),
            ([] source_time:enlist 2026.02.25D23:00:00; market:enlist `fx; sym:enlist `EURUSD; venue:enlist `a;
                bid:enlist 1.1; ask:enlist 1.2; clock:enlist `receipt);
        .qpipe.source.hdb_eq_markouts.complete_through[.qt.qpipe.job.hdb_eq_markout_backfill.hdb]};
    `.qt.qpipe.job.hdb_eq_markout_backfill.fxnewer set f;
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.fxnewer[]}};
    .qunit.assertEquals[r;2026.02.25D21:00:20-0D00:01:00;"an FX book at 23:00 says nothing about whether the equity books have landed"]};

.qt.qpipe.job.hdb_eq_markout_backfill.test_an_hdb_without_equity_books_vouches_for_nothing:{[t]
    f:{`market_data set 0#.qt.support.stand_in_market_data .qpipe.source.hdb_eq_markouts.raw_market_data[];
        .qpipe.source.hdb_eq_markouts.complete_through[.qt.qpipe.job.hdb_eq_markout_backfill.hdb]};
    `.qt.qpipe.job.hdb_eq_markout_backfill.empty set f;
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.empty[]};
    .qunit.assertEquals[r;-0Wp;"no book yet: nothing is complete, not a wrapped far-future instant"]};

/ A run pins the job spec's snapshot before it calculates, and every row names it (#1999).
.qt.qpipe.job.hdb_eq_markout_backfill.test_a_run_pins_the_snapshot_its_rows_name:{[t]
    .qpipe.job.hdb_eq_markout_backfill.init[.qt.qpipe.job.hdb_eq_markout_backfill.spec_for[`v1;.qt.qpipe.job.hdb_eq_markout_backfill.day[]0;.qt.qpipe.job.hdb_eq_markout_backfill.day[]1]];
    r:.qpipe.job.hdb_eq_markout_backfill.run[];
    id:.qpipe.transform.eq_markout_outputs.config_id;
    .qunit.assertEquals[(r`state;distinct (get `eq_markout)`config_id;(.qetl.snapshot.list[`])`snapshot_id);(`completed;enlist id;enlist id);"the one snapshot, recorded by the run, named by every row"]};

/ #3147 HDB-7: the equity venues decide which books form the reference, so they are part of the configuration: a second venue moves the mid,
/ and must move the config_id with it
.qt.qpipe.job.hdb_eq_markout_backfill.test_the_equity_venues_are_part_of_the_config_id:{[t]
    spec:.qpipe.transform.eq_markout_outputs.job_spec;
    c:.qpipe.transform.config_markout.content[.qpipe.transform.eq_domain.domain;spec];
    .qunit.assertTrue[`reference in key c;"the snapshot records a reference"];
    .qunit.assertEquals[c[`reference]`venues;.qetl.venue.venues_of `equity;"naming the equity venues"];
    .qetl.reference.register[`qt_eq_two_venues;`venues`stale`offset`transform`combine!(`XNAS`XNYS;`spec;0D;`top;`best)];
    other:.qpipe.transform.config_markout.id[.qpipe.transform.eq_domain.domain;@[spec;`reference;:;`qt_eq_two_venues]];
    .qetl.reference.variants:(enlist `qt_eq_two_venues) _ .qetl.reference.variants;
    .qunit.assertTrue[not other~.qpipe.transform.eq_markout_outputs.config_id;"another venue list, another config_id"]};

/ Fills a nanosecond either side of a session's open and close, on each and ten seconds before the close, and books
/ around both: the stand-in HDB's two tables, then the query over the day.
.qt.qpipe.job.hdb_eq_markout_backfill.edge_day:2026.02.25
.qt.qpipe.job.hdb_eq_markout_backfill.edge_fills:til 7
.qt.qpipe.job.hdb_eq_markout_backfill.edge_query:{[]
    ses:first .qpipe.transform.eq_markout_outputs.regular_sessions[.qt.qpipe.job.hdb_eq_markout_backfill.edge_day;.qt.qpipe.job.hdb_eq_markout_backfill.edge_day];
    o:ses`open_time; c:ses`close_time;
    ft:(o+-1 0 1),(c-0D00:00:10),c+-1 0 1;
    `executions set ([] date:7#`date$c; source_time:ft; venue:7#`XNAS; sym:7#`AAPL; side:7#1; size:7#100f; price:7#271.5;
        fill_id:("open-1";"open";"open+1";"near";"close-1";"close";"close+1"); clock:7#`venue) .qt.qpipe.job.hdb_eq_markout_backfill.edge_fills;
    bt:(o-0D00:00:02;o+0D00:00:03;c-0D00:00:20;c-0D00:00:03;c+0D00:00:01);
    `market_data set .qt.support.stand_in_market_data ([] source_time:bt; market:5#`equity; sym:5#`AAPL; venue:5#`XNAS;
        bid:270.5+til 5; ask:271.5+til 5; clock:5#`venue);
    .qpipe.source.hdb_eq_markouts.query[.qt.qpipe.job.hdb_eq_markout_backfill.hdb;`timestamp$`date$c;`timestamp$1+`date$c],
        enlist[`all_books]!enlist select source_time, sym, venue, bid, ask, clock from market_data}

/ A fill stamped exactly at the close was `unavailable when scored with none before it and priced with one (the calendar
/ was cut a nanosecond short of the session it closes), and the twin's close probe did not know the sessions beyond the
/ declared calendar: a fill near a close of 2025 was marked on an earlier book. The live job scores each fill alone.
.qt.qpipe.job.hdb_eq_markout_backfill.test_fills_at_the_open_and_the_close_score_as_live_does_one_at_a_time:{[t]
    / a plain day and a half day, inside the declared calendar and either side of it
    {[d]
        `.qt.qpipe.job.hdb_eq_markout_backfill.edge_day set d;
        / alone, so that no other fill's probes read the book at the close for it
        `.qt.qpipe.job.hdb_eq_markout_backfill.edge_fills set enlist 3;
        near:delete time from .qt.qpipe.job.hdb_eq_markout_backfill.scored `executions`market_data#
            .qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.edge_query[]};
        `.qt.qpipe.job.hdb_eq_markout_backfill.edge_fills set til 7;
        r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.edge_query[]};
        twin:delete time from .qt.qpipe.job.hdb_eq_markout_backfill.scored `executions`market_data#r;
        live:raze {[r;i] .qetl.transform.apply[`eq_markout_score;`executions`market_data!(enlist r[`executions] i;r`all_books)]}[r] each til 7;
        k:`fill_id`horizon`kind;
        .qunit.assertEquals[k xasc twin;k xasc live;"the twin's batch is the live job's rows: ",string d];
        .qunit.assertEquals[k xasc near;k xasc select from live where fill_id like "near";"and so is a fill the twin reads alone: ",string d];
        s:select from live where kind=`total, horizon=0D00:00:05;
        .qunit.assertEquals[(s`fill_id) where `ok=s`status;("open+1";"near";"close-1";"close");"in session from just after the open to the close itself: ",string d];
        .qunit.assertEquals[exec distinct ref_t1 from live where kind=`total, fill_id like "near", horizon>0D00:00:05;enlist 274f;"a horizon past the close is read on the last book before it: ",string d]
        } each 2026.02.25 2026.11.27 2025.03.05 2025.11.28 2029.06.05};

/ A site's own calendar is the whole of its calendar: New York's sessions were added to it outside 2026-2028, so an always-open site's
/ horizon was capped at 16:00 New York and a fill it calls closed was priced, live and twin alike.
.qt.qpipe.job.hdb_eq_markout_backfill.test_a_sites_own_calendar_is_never_extended_with_new_yorks:{[t]
    saved:.qpipe.transform.eq_markout_outputs.job_spec;
    r:@[.qt.qpipe.job.hdb_eq_markout_backfill.own_calendar_rows;::;{x}];
    `.qpipe.transform.eq_markout_outputs.job_spec set saved;
    if[10h=type r; 'r];
    / always open: ten seconds before 16:00 New York in 2025, +30s reads the book after 21:00:00 UTC, whose mid is 275
    .qunit.assertEquals[r`closes;enlist 2035.01.01D00:00:00.000000000;"the one close is the site's own"];
    .qunit.assertEquals[r`live;r`twin;"the live job and the twin agree, on the books the twin's own probes read"];
    .qunit.assertEquals[exec ref_t1 from r[`live] where kind=`total;273 275 275f;"+5s before New York's close, +30s and +1min past it"];
    / the site's calendar ends in 2024: New York trades that day of 2025, the site does not
    .qunit.assertEquals[distinct exec status from r`ended;enlist `unavailable;"a fill after the site's last session is outside every session"];
    / and the shipped rule's floor is not the site's
    .qunit.assertEquals[r`kept;10b;"a fill of 2005 is queued, an infinite stamp is not"];
    .qunit.assertEquals[r`old;enlist 1b;"and in session, where the shipped calendar refuses it"];
    .qunit.assertTrue[.qpipe.transform.eq_markout_outputs.shipped_calendar .qpipe.transform.eq_markout_outputs.job_spec;"the shipped spec's calendar is the one extended"];
    .qunit.assertEquals[.qpipe.transform.eq_markout_outputs.shipped_calendar each (@[saved;`sessions;reverse];@[saved;`sessions;1_]);10b;"in any row order; a day less is another calendar"]};

/ What the test above compares, with the job's spec set to a site's.
.qt.qpipe.job.hdb_eq_markout_backfill.own_calendar_rows:{[]
    site:{[a;b] `.qpipe.transform.eq_markout_outputs.job_spec set @[.qpipe.transform.eq_markout_outputs.job_spec;`sessions;:;([] sym:enlist `; open_time:enlist a; close_time:enlist b)]};
    site[2000.01.01D00:00:00.000000000;2035.01.01D00:00:00.000000000];
    `.qt.qpipe.job.hdb_eq_markout_backfill.edge_day set 2025.03.05;
    `.qt.qpipe.job.hdb_eq_markout_backfill.edge_fills set enlist 3;
    r:.qt.qpipe.job.hdb_eq_markout_backfill.with_hdb {.qt.qpipe.job.hdb_eq_markout_backfill.edge_query[]};
    `.qt.qpipe.job.hdb_eq_markout_backfill.edge_fills set til 7;
    k:`fill_id`horizon`kind;
    twin:k xasc delete time from .qt.qpipe.job.hdb_eq_markout_backfill.scored `executions`market_data#r;
    score:{[r] .qetl.transform.apply[`eq_markout_score;`executions`market_data!(r`executions;r`all_books)]};
    live:k xasc score r;
    closes:.qpipe.transform.eq_markout_outputs.closes r`executions;
    old:([] source_time:enlist 2005.06.15D15:00:00.000000000; venue:enlist `XNAS; sym:enlist `AAPL; side:enlist 1; size:enlist 100f; price:enlist 271.5; fill_id:enlist "old"; clock:enlist `venue);
    kept:.qpipe.transform.eq_markout_outputs.keep old,update source_time:0Wp from old;
    sp:.qpipe.transform.markout_core.validate[.qpipe.transform.eq_domain.domain;.qpipe.transform.eq_markout_outputs.job_spec];
    seen:.qpipe.transform.eq_markout_outputs.available[sp;([] sym:enlist `AAPL; t0:old`source_time; t1:0D00:00:05+old`source_time)];
    site[2020.01.01D00:00:00.000000000;2024.01.01D00:00:00.000000000];
    `closes`live`twin`ended`kept`old!(closes;live;twin;score r;kept;seen)};
