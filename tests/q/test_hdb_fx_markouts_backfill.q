/ test_hdb_fx_markouts_backfill.q - the hdb_fx_markouts source and its bounded worker
/ (.qpipe.source.hdb_fx_markouts, .qpipe.job.hdb_fx_markouts_backfill, #1395).
/ .
/ No HDB is needed. The live path is driven through a stand-in handle that evaluates
/ each query against in-memory `executions` and `market_data`, so what is proven is
/ everything on this side of the wire: which two queries a window sends, over which
/ bounds, and which rows come back. The scoring is the worker's transform, so it is
/ asserted through that - the same call a window makes. The live-versus-refill claim
/ itself (a refilled row is the row the live job publishes) is test_fx_markout.q's.


.qt.qpipe.job.hdb_fx_markouts_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

/ Two inputs, scored as a window scores them.
.qt.qpipe.job.hdb_fx_markouts_backfill.scored:{[inputs] .qetl.transform.apply[`hdb_fx_markouts_long;inputs]}

/ The fixture's day: its executions are at 10:00:00-10:00:21.
.qt.qpipe.job.hdb_fx_markouts_backfill.day:{[] (2026.09.17D00:00:00.000000000;2026.09.18D00:00:00.000000000)}

.qt.qpipe.job.hdb_fx_markouts_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    .qt.support.reset_snapshots[];
    }

.qt.qpipe.job.hdb_fx_markouts_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_FX_MARKOUTS;""];
    .qetl.job.bounded.state.release_lock `hdb_fx_markouts_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_fx_markouts_backfill;
    `fx_markout set 0#.qetl.plant.shape `fx_markout;
    .qt.support.reset_snapshots[];
    }

.qt.qpipe.job.hdb_fx_markouts_backfill.tearDown_release:{[] .qpipe.job.hdb_fx_markouts_backfill.cleanup[];}

/ --- the declaration ---------------------------------------------------------------

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_worker_is_keyed_and_windowed_so_a_refill_replaces_the_live_rows:{[t]
    d:.qetl.job.bounded.def `hdb_fx_markouts_backfill;
    .qunit.assertEquals[d`target_key;`venue`sym`fill_id`horizon`kind`step;"the identity of a component"];
    .qunit.assertEquals[(d`window_column;d`on_conflict;d`dataset);(`source_time;`replace;`fx_markout);"replaced on the execution's time, into the live job's table"]};

/ --- scoring ------------------------------------------------------------------------

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_scoring_is_a_verified_transform:{[t]
    .qunit.assertTrue[all exec passed from .qetl.transform.verify `hdb_fx_markouts_long;"the hand-worked example and the empty case"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_twin_scores_what_the_live_transform_scores_and_stamps_a_time:{[t]
    f:.qpipe.source.hdb_fx_markouts.fixture[];
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.scored[f];
    live:.qetl.transform.apply[`fx_markout_score_long;f];
    .qunit.assertEquals[delete time from r;live;"the same rows"];
    .qunit.assertEquals[r`time;(r`source_time)+0D00:00:10;"time is source_time plus the furthest horizon"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_fixtures_unroutable_fill_is_excluded_and_the_rest_scored:{[t]
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.scored[.qpipe.source.hdb_fx_markouts.fixture[]];
    .qunit.assertEquals[asc exec distinct fill_id from r;("x1";"y1");"the crypto fill cannot be routed"];
    .qunit.assertEquals[count r;36;"x1: four horizons of four components; y1: four of five"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_no_executions_score_to_nothing_whatever_the_books_hold:{[t]
    inputs:@[.qpipe.source.hdb_fx_markouts.fixture[];`executions;0#];
    .qunit.assertEquals[.qt.qpipe.job.hdb_fx_markouts_backfill.scored[inputs];0#.qetl.plant.shape `fx_markout;"the primary input owns the window"]};

/ --- the quality gate and facts -----------------------------------------------------------

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_gate_passes_the_fixture_and_names_what_it_refuses:{[t]
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.scored[.qpipe.source.hdb_fx_markouts.fixture[]];
    f0:.qpipe.job.hdb_fx_markouts_backfill.quality_check r;
    .qunit.assertEquals[(f0`check;f0`status);(enlist `config_unpinned;enlist `fail);"rows naming a configuration nobody recorded are refused"];
    .qpipe.transform.fx_markout_outputs.pin[];
    .qunit.assertEquals[count .qpipe.job.hdb_fx_markouts_backfill.quality_check r;0;"clean"];
    bad:update pips:0w from r where i=0;
    f:.qpipe.job.hdb_fx_markouts_backfill.quality_check bad;
    .qunit.assertEquals[(f`check;f`status);(enlist `infinite_pips;enlist `fail);"an infinite markout is refused by name"];
    unrec:update pips:5f from r where kind=`residual;
    .qunit.assertEquals[(.qpipe.job.hdb_fx_markouts_backfill.quality_check unrec)`check;enlist `unreconciled_residual;"and so is a leg allocation that does not add up"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_facts_count_executions_horizons_and_the_unpriced:{[t]
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.scored[.qpipe.source.hdb_fx_markouts.fixture[]];
    .qunit.assertEquals[.qpipe.job.hdb_fx_markouts_backfill.facts r;`executions`horizons`unpriced`clock_mismatch`config_id`status_counts!(2;4;0;0;enlist .qpipe.transform.fx_markout_outputs.config_id;`ok`reconciled`no_rate!12 4 20);"two executions at four horizons, all priced, under one configuration"];
    .qunit.assertEquals[.qpipe.job.hdb_fx_markouts_backfill.facts 0#r;(enlist `span)!enlist "empty window";"and an empty window says so"]};

/ #3147 HDB-5: unpriced counted (execution, horizon) pairs while executions counted executions, and a fill on the wrong clock was not counted at all
.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_facts_count_unpriced_and_wrong_clock_executions_once_each:{[t]
    f:.qpipe.source.hdb_fx_markouts.fixture[];
    / x1 has no EURUSD book young enough at any horizon; rc is on the receipt clock, against venue books
    e:(f`executions),([] source_time:enlist 2026.09.17D10:00:30; venue:enlist `a; sym:enlist `EURUSD; side:enlist 1; size:enlist 1e6; price:enlist 1.1; fill_id:enlist "rc"; clock:enlist `receipt);
    md:(select from f`market_data where sym<>`EURUSD),([] source_time:enlist 2026.09.17D10:00:29; sym:enlist `EURUSD; venue:enlist `a; bid:enlist 1.1; ask:enlist 1.1002; clock:enlist `venue);
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.scored[`executions`market_data!(e;md)];
    got:.qpipe.job.hdb_fx_markouts_backfill.facts r;
    .qunit.assertEquals[got`executions;3;"x1, y1 and rc are scored"];
    .qunit.assertEquals[got`unpriced;exec count distinct fill_id from r where kind=`total, status=`unavailable;"each unpriced execution once, not once per horizon"];
    .qunit.assertTrue[(got`unpriced)<exec count i from r where kind=`total, status=`unavailable;"which is fewer than its unpriced total rows"];
    .qunit.assertEquals[got`clock_mismatch;1;"and the fill on the receipt clock is counted"]};

/ --- a run ----------------------------------------------------------------------------------

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_run_writes_every_component_into_fx_markout:{[t]
    .qpipe.job.hdb_fx_markouts_backfill.init[.qt.qpipe.job.hdb_fx_markouts_backfill.spec_for[`v1;.qt.qpipe.job.hdb_fx_markouts_backfill.day[]0;.qt.qpipe.job.hdb_fx_markouts_backfill.day[]1]];
    r:.qpipe.job.hdb_fx_markouts_backfill.run[];
    .qunit.assertEquals[(r`state;count get `fx_markout);(`completed;36);"every component of every priced execution lands"];
    .qunit.assertEquals[cols get `fx_markout;cols .qetl.plant.shape `fx_markout;"in fx_markout's own columns, as the live job writes them"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_run_records_the_executions_it_read_beside_those_it_scored:{[t]
    / HDB-6: an exclusion produces no rows, so `executions` alone could not say how many the window read.
    / The fixture's BTC-USDT fill has no FX route: read, and excluded.
    .qt.qpipe.job.hdb_fx_markouts_backfill.run_with[.qpipe.source.hdb_fx_markouts.fixture];
    id:exec last run_id from .qetl.run.runs[] where worker=`hdb_fx_markouts_backfill;
    / one row per window and fact; the windows' sums over the run
    n:exec sum "J"$text by label from .qetl.run.facts_of id where label in `fetched`executions;
    .qunit.assertEquals[n`fetched;count .qpipe.source.hdb_fx_markouts.raw_executions[];"every execution the windows read"];
    .qunit.assertEquals[(n`fetched)-n`executions;1;"so the one excluded is counted"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_restatement_replaces_rather_than_duplicates:{[t]
    .qpipe.job.hdb_fx_markouts_backfill.init[.qt.qpipe.job.hdb_fx_markouts_backfill.spec_for[`v1;.qt.qpipe.job.hdb_fx_markouts_backfill.day[]0;.qt.qpipe.job.hdb_fx_markouts_backfill.day[]1]];
    .qpipe.job.hdb_fx_markouts_backfill.run[];
    .qpipe.job.hdb_fx_markouts_backfill.cleanup[];
    .qpipe.job.hdb_fx_markouts_backfill.init[.qt.qpipe.job.hdb_fx_markouts_backfill.spec_for[`v2;.qt.qpipe.job.hdb_fx_markouts_backfill.day[]0;.qt.qpipe.job.hdb_fx_markouts_backfill.day[]1]];
    .qpipe.job.hdb_fx_markouts_backfill.run[];
    .qunit.assertEquals[count get `fx_markout;36;"still one row per component"]};

/ --- configuration snapshots (#1999) ----------------------------------------------------------

/ Put a worker declaration back into the registry as it stands (what define stores).
.qt.qpipe.job.hdb_fx_markouts_backfill.put_cfg:{[d]
    `.qetl.job.bounded.worker_cfg upsert (`hdb_fx_markouts_backfill,d cols value .qetl.job.bounded.worker_cfg)}

/ The fixture, noting how many snapshots were recorded each time it is read: once by init's
/ contract check, then once per window fetched.
.qt.qpipe.job.hdb_fx_markouts_backfill.noting_fixture:{[]
    `.qt.qpipe.job.hdb_fx_markouts_backfill.recorded_at_fetch set .qt.qpipe.job.hdb_fx_markouts_backfill.recorded_at_fetch,count .qetl.snapshot.list[`];
    .qpipe.source.hdb_fx_markouts.fixture[]}

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_run_pins_its_configuration_before_the_first_fetch_and_every_row_names_it:{[t]
    `.qt.qpipe.job.hdb_fx_markouts_backfill.recorded_at_fetch set `long$();
    began:.z.p;
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.run_with[.qt.qpipe.job.hdb_fx_markouts_backfill.noting_fixture];
    id:.qpipe.transform.fx_markout_outputs.config_id;
    n:.qt.qpipe.job.hdb_fx_markouts_backfill.recorded_at_fetch;
    .qunit.assertEquals[(first n;min 1_n;1<count n);(0;1;1b);"none at init's check, then the snapshot already recorded at every window fetched - before anything was calculated"];
    .qunit.assertEquals[(r`state;distinct (get `fx_markout)`config_id);(`completed;enlist id);"and every row the run wrote names it"];
    .qunit.assertEquals[(.qetl.snapshot.list[`])`snapshot_id;enlist id;"it is the one snapshot of the job spec"];
    f:select from .qetl.run.meta_table[] where label=`config_id, recorded_at>=began;
    .qunit.assertTrue[(0<count f) and all {0<count ss[x;string y]}[;id] each f`text;"and the window's materialisation metadata says which configuration produced it"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_pin_that_fails_stops_the_run_before_any_window:{[t]
    `.qt.qpipe.job.hdb_fx_markouts_backfill.recorded_at_fetch set `long$();
    keep:.qetl.job.bounded.def `hdb_fx_markouts_backfill;
    .qt.qpipe.job.hdb_fx_markouts_backfill.put_cfg @[keep;`pin;:;{[] '"cannot record the snapshot"}];
    r:@[{.qt.qpipe.job.hdb_fx_markouts_backfill.run_with[.qt.qpipe.job.hdb_fx_markouts_backfill.noting_fixture]};::;{[e] e}];
    .qt.qpipe.job.hdb_fx_markouts_backfill.put_cfg keep;
    .qunit.assertEquals[r;"cannot record the snapshot";"the run fails with the pin's reason"];
    .qunit.assertEquals[(.qt.qpipe.job.hdb_fx_markouts_backfill.recorded_at_fetch;count get `fx_markout);(enlist 0;0);"no window was fetched (only init's contract check read the source) and nothing was written"];
    .qunit.assertFalse[.qt.qpipe.job.hdb_fx_markouts_backfill.covered[];"and no coverage was claimed"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_an_interrupted_publication_leaves_the_snapshot_and_no_results_and_a_retry_reuses_it:{[t]
    / a target the batch cannot be written into: publication fails after the pin and the calculation
    `fx_markout set ([] a:1 2);
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.run_with[.qpipe.source.hdb_fx_markouts.fixture];
    .qunit.assertEquals[(r`state;0<r`windows_failed);(`partial;1b);"the windows failed to publish"];
    .qunit.assertEquals[cols get `fx_markout;enlist `a;"no result row was written"];
    .qunit.assertFalse[.qt.qpipe.job.hdb_fx_markouts_backfill.covered[];"and none was claimed"];
    id:.qpipe.transform.fx_markout_outputs.config_id;
    / the process restarts: the snapshot is on disk
    ![`.;();0b;enlist `etl_config_snapshots];
    `.qetl.snapshot.verified set `symbol$();
    .qetl.snapshot.attach[];
    .qunit.assertEquals[(.qetl.snapshot.list[`])`snapshot_id;enlist id;"the pin survived the interruption"];
    `fx_markout set 0#.qetl.plant.shape `fx_markout;
    r2:.qt.qpipe.job.hdb_fx_markouts_backfill.run_with[.qpipe.source.hdb_fx_markouts.fixture];
    .qunit.assertEquals[(r2`state;count get `fx_markout;count .qetl.snapshot.list[`]);(`completed;36;1);"the retry completes under the same snapshot, recording no second one"]};

/ --- the live path, against a stand-in HDB ----------------------------------------------------

.qt.qpipe.job.hdb_fx_markouts_backfill.sent:()

/ A handle that runs each query here, recording the bounds it was asked for.
.qt.qpipe.job.hdb_fx_markouts_backfill.hdb:{[msg] .qt.qpipe.job.hdb_fx_markouts_backfill.sent,:enlist 1_msg; value msg}

.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb:{[f]
    had:{[nm] $[nm in key `.; (1b;get nm); (0b;::)]} each `executions`market_data;
    `executions set update date:`date$source_time from .qpipe.source.hdb_fx_markouts.raw_executions[];
    `market_data set .qt.support.stand_in_market_data update market:`fx from .qpipe.source.hdb_fx_markouts.raw_market_data[];
    `.qt.qpipe.job.hdb_fx_markouts_backfill.sent set ();
    r:@[f;::;{[e] `threw,e}];
    {[nm;k] $[first k; nm set last k; ![`.;();0b;enlist nm]]}'[`executions`market_data;had];
    r}

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_window_sends_two_queries_reading_books_past_its_end_and_before_its_start:{[t]
    w:2026.09.17D10:00:00 2026.09.17D11:00:00;
    `.qt.qpipe.job.hdb_fx_markouts_backfill.w set w;
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qpipe.source.hdb_fx_markouts.query[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb;.qt.qpipe.job.hdb_fx_markouts_backfill.w 0;.qt.qpipe.job.hdb_fx_markouts_backfill.w 1]};
    .qunit.assertEquals[count .qt.qpipe.job.hdb_fx_markouts_backfill.sent;2;"one query for the executions, one for the books"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_fx_markouts_backfill.sent 0;w;"executions over the window itself"];
    a:first .qt.qpipe.job.hdb_fx_markouts_backfill.sent 1;
    spec:.qpipe.transform.fx_markout_outputs.job_spec;
    .qunit.assertEquals[a`read_from;(w 0)-spec[`max_age]+.qpipe.transform.fx_markout.lookback spec;"books no older than the window's start less the job's lookback"];
    .qunit.assertEquals[(a`skew;a`venues);(1;`all);"a day either side, every venue"];
    .qunit.assertEquals[asc distinct (a`probes)`sym;`EURPLN`EURUSD;"only the pairs the executions' routes need"];
    .qunit.assertEquals[min (a`probes)`time;(w 0)-.qpipe.transform.fx_markout.lookback spec;"and the instants the scoring asks about: the first execution's own, then each horizon from it"];
    .qunit.assertEquals[key r;`executions`market_data;"both inputs, raw - the scoring is the transform's"];
    .qunit.assertEquals[count .qt.qpipe.job.hdb_fx_markouts_backfill.scored r;36;"the window's two routable executions, scored"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_live_path_scores_exactly_as_the_fixture_does:{[t]
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qpipe.source.hdb_fx_markouts.query[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb;(.qt.qpipe.job.hdb_fx_markouts_backfill.day[])0;(.qt.qpipe.job.hdb_fx_markouts_backfill.day[])1]};
    .qunit.assertTrue[.qetl.source.validate[`hdb_fx_markouts;r];"the live inputs satisfy both contracts"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_fx_markouts_backfill.scored[r];.qt.qpipe.job.hdb_fx_markouts_backfill.scored[.qpipe.source.hdb_fx_markouts.fixture[]];"live and fixture agree"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_only_the_books_the_routes_need_are_read:{[t]
    / USDPLN needs EURUSD and EURPLN; a GBPJPY book exists and is not read
    extra:{
        `market_data set .qt.support.stand_in_market_data (.qpipe.source.hdb_fx_markouts.raw_market_data[]),
            update sym:`GBPJPY from 2#.qpipe.source.hdb_fx_markouts.raw_market_data[];
        `executions set update date:`date$source_time from .qpipe.source.hdb_fx_markouts.raw_executions[];
        .qpipe.source.hdb_fx_markouts.query[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb;2026.09.17D10:00:00;2026.09.17D11:00:00]};
    `.qt.qpipe.job.hdb_fx_markouts_backfill.extra set extra;
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qt.qpipe.job.hdb_fx_markouts_backfill.extra[]};
    .qunit.assertFalse[`GBPJPY in distinct (r`market_data)`sym;"a pair no execution's route uses"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_an_execution_early_in_a_window_is_priced_by_the_book_before_it:{[t]
    / the EURUSD book live at 10:00:01 was set at 09:59:58 - before the window. It was 09:50:00
    / once, older than the reference lookback, so no book was read and nothing was priced - and
    / the null-tolerant check this test made passed on the nulls (#3193).
    f:{
        `executions set ([] date:enlist 2026.09.17; source_time:enlist 2026.09.17D10:00:01; venue:enlist `a; sym:enlist `EURUSD;
            side:enlist 1; size:enlist 1e6; price:enlist 1.1; fill_id:enlist "e1"; clock:enlist `venue);
        `market_data set .qt.support.stand_in_market_data ([] source_time:2026.09.17D09:59:58 2026.09.17D11:30:00;
            sym:2#`EURUSD; venue:2#`a; bid:1.1 1.2; ask:1.1002 1.2002; clock:2#`venue);
        .qpipe.source.hdb_fx_markouts.query[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb;2026.09.17D10:00:00;2026.09.17D11:00:00]};
    `.qt.qpipe.job.hdb_fx_markouts_backfill.early set f;
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qt.qpipe.job.hdb_fx_markouts_backfill.early[]};
    s:select from .qt.qpipe.job.hdb_fx_markouts_backfill.scored r where kind=`execution;
    .qunit.assertEquals[count s;4;"one execution row per horizon"];
    .qt.support.assertApprox[s`price_t1;4#1.1001;1e-9;"priced against the 09:59:58 mid (1.1001), not null"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_book_before_a_window_is_bounded_by_the_lookback:{[t]
    f:{
        `executions set ([] date:enlist 2026.09.17; source_time:enlist 2026.09.17D10:00:03; venue:enlist `a; sym:enlist `EURUSD;
            side:enlist 1; size:enlist 1e6; price:enlist 1.1; fill_id:enlist "e1"; clock:enlist `venue);
        `market_data set .qt.support.stand_in_market_data ([] source_time:enlist 2026.09.01D10:00; sym:enlist `EURUSD; venue:enlist `a;
            bid:enlist 1.1; ask:enlist 1.1002; clock:enlist `venue);
        .qpipe.source.hdb_fx_markouts.query[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb;2026.09.17D10:00:00;2026.09.17D11:00:00]};
    `.qt.qpipe.job.hdb_fx_markouts_backfill.stale set f;
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qt.qpipe.job.hdb_fx_markouts_backfill.stale[]};
    .qunit.assertEquals[count r`market_data;0;"sixteen days back is past the 7-day lookback"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_window_without_executions_does_not_read_books:{[t]
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qpipe.source.hdb_fx_markouts.query[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb;2026.09.17D12:00:00;2026.09.17D13:00:00]};
    .qunit.assertEquals[(count .qt.qpipe.job.hdb_fx_markouts_backfill.sent;count r`executions;count r`market_data);(1;0;0);"no executions, no book query"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_fx_markouts;r];"and both inputs still in their contracts' shape"]};

/ --- the declared reference read (#1926) ---------------------------------------

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_source_declares_its_reference_read:{[t]
    rr:.qetl.source.reference_read `hdb_fx_markouts;
    .qunit.assertEquals[(rr`date_skew;rr`lookback_cap);(1;7D);"a day either side; the cap that was the literal"];
    spec:.qpipe.transform.fx_markout_outputs.job_spec;
    early:.qpipe.transform.fx_markout.lookback spec;
    .qunit.assertEquals[.qetl.source.reference_lookback[`hdb_fx_markouts;spec`max_age;early];spec[`max_age]+early;"the job's max_age is finite, so the look-back is not the 7 day cap"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_the_symbols_are_the_routes_legs_and_the_conversion_pairs:{[t]
    spec:.qpipe.transform.fx_markout_outputs.job_spec;
    rows:([] sym:`USDPLN`EURUSD`USDPLN);
    .qunit.assertEquals[.qpipe.source.hdb_fx_markouts.reference_symbols[spec;rows];`EURUSD`EURPLN;"USDPLN's legs, EURUSD's, no duplicates"];
    old:.qpipe.source.hdb_fx_markouts.conversion_pairs;
    `.qpipe.source.hdb_fx_markouts.conversion_pairs set {[spec;rows] enlist `GBPUSD};
    r:.qpipe.source.hdb_fx_markouts.reference_symbols[spec;rows];
    `.qpipe.source.hdb_fx_markouts.conversion_pairs set old;
    .qunit.assertEquals[r;`EURUSD`EURPLN`GBPUSD;"a conversion pair joins the legs"]};

/ --- readiness: reference data that has not landed is not a scored window (#1927) ------------

/ Run the day with the source's fixture replaced by `f`, then put the real one back.
.qt.qpipe.job.hdb_fx_markouts_backfill.run_with:{[f]
    keep:(.qetl.source.def `hdb_fx_markouts)`fixture;
    .[`.qetl.source.sources;(`hdb_fx_markouts;`fixture);:;f];
    d:.qt.qpipe.job.hdb_fx_markouts_backfill.day[];
    .qpipe.job.hdb_fx_markouts_backfill.init[.qt.qpipe.job.hdb_fx_markouts_backfill.spec_for[`v1;d 0;d 1]];
    r:@[{.qpipe.job.hdb_fx_markouts_backfill.run[]};::;{[e] (`threw;e)}];
    .qpipe.job.hdb_fx_markouts_backfill.cleanup[];
    .[`.qetl.source.sources;(`hdb_fx_markouts;`fixture);:;keep];
    if[`threw~first r; 'last r];
    r}

/ Executions with no books at all, as the HDB is before market_data lands.
.qt.qpipe.job.hdb_fx_markouts_backfill.no_books:{[]
    `executions`market_data!(.qpipe.source.hdb_fx_markouts.raw_executions[];0#.qpipe.source.hdb_fx_markouts.supporting`market_data)}

/ Executions and only the EURUSD books: USDPLN's EURPLN leg has no book.
.qt.qpipe.job.hdb_fx_markouts_backfill.one_leg_unrouted:{[]
    b:.qpipe.source.hdb_fx_markouts.raw_market_data[];
    `executions`market_data!(.qpipe.source.hdb_fx_markouts.raw_executions[];select from b where sym=`EURUSD)}

.qt.qpipe.job.hdb_fx_markouts_backfill.covered:{[]
    / the worker declares revision 1: its coverage is recorded under v1@r1 (#1097), so a changed output replans
    v:.qetl.source.fixture_version `$"v1@r1";
    .qetl.coverage.is_covered[`fx_markout;`;v;.z.p;2026.09.17D10:00:00;2026.09.17D11:00:00]}

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_window_with_executions_and_no_books_is_not_claimed_and_replans_once_they_land:{[t]
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.run_with[.qt.qpipe.job.hdb_fx_markouts_backfill.no_books];
    .qunit.assertEquals[(r`state;r`windows_failed;count get `fx_markout);(`partial;1;0);
        "the 10:00 window is refused, nothing is written, and the run says it is partial"];
    .qunit.assertFalse[.qt.qpipe.job.hdb_fx_markouts_backfill.covered[];"no coverage for the window that could not be scored"];
    r2:.qt.qpipe.job.hdb_fx_markouts_backfill.run_with[.qpipe.source.hdb_fx_markouts.fixture];
    .qunit.assertEquals[(r2`state;r2`windows_completed;count get `fx_markout);(`completed;1;36);
        "the books landed: only that window replans, at the same version, and is scored"];
    .qunit.assertEquals[count select from get `fx_markout where status=`unavailable;0;
        "scored for real, not unavailable"];
    .qunit.assertTrue[.qt.qpipe.job.hdb_fx_markouts_backfill.covered[];"and now claimed"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_window_with_one_unrouted_leg_is_still_covered:{[t]
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.run_with[.qt.qpipe.job.hdb_fx_markouts_backfill.one_leg_unrouted];
    .qunit.assertEquals[(r`state;r`windows_failed);(`completed;0);"a missing book for one leg is not a missing reference"];
    .qunit.assertTrue[0<count select from get `fx_markout where status=`unavailable;"that leg is an unavailable row"];
    .qunit.assertTrue[0<count select from get `fx_markout where status<>`unavailable;"the leg with books is scored"];
    .qunit.assertTrue[.qt.qpipe.job.hdb_fx_markouts_backfill.covered[];"and the window is claimed"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_window_with_no_executions_is_still_covered:{[t]
    none:{`executions`market_data!(0#.qpipe.source.hdb_fx_markouts.raw_executions[];0#.qpipe.source.hdb_fx_markouts.supporting`market_data)};
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.run_with[none];
    .qunit.assertEquals[(r`state;r`windows_failed;count get `fx_markout);(`completed;0;0);"nothing to score is not a missing reference"];
    .qunit.assertTrue[.qt.qpipe.job.hdb_fx_markouts_backfill.covered[];"and the empty window is claimed"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_only_unroutable_executions_are_ready_without_books:{[t]
    b:.qt.qpipe.job.hdb_fx_markouts_backfill.no_books[];
    crypto:b;
    crypto[`executions]:select from b`executions where sym=`$"BTC-USDT";
    .qunit.assertEquals[.qpipe.source.hdb_fx_markouts.ready[crypto;2026.09.17D00:00;2026.09.18D00:00];();
        "no route, no leg, nothing the books could be missing for"];
    .qunit.assertEquals[count .qpipe.source.hdb_fx_markouts.ready[b;2026.09.17D00:00;2026.09.18D00:00];1;
        "routable executions and no books at all: one unmet requirement"]};

/ --- readiness: the window's end plus the furthest horizon must be inside the books -----

.qt.qpipe.job.hdb_fx_markouts_backfill.test_complete_through_is_the_latest_book_less_the_furthest_horizon:{[t]
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qpipe.source.hdb_fx_markouts.complete_through[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb]}};
    .qunit.assertEquals[r;2026.09.17D10:00:25-0D00:00:10;"the last book is at 10:00:25 and the furthest horizon is 10s"]};

/ #3147 HDB-1: the books of the next day have landed and its fills have not
.qt.qpipe.job.hdb_fx_markouts_backfill.test_complete_through_stops_at_the_newest_execution:{[t]
    f:{`market_data set .qt.support.stand_in_market_data (update market:`fx from .qpipe.source.hdb_fx_markouts.raw_market_data[]),
            ([] source_time:enlist 2026.09.18D10:00:00; sym:enlist `EURUSD; venue:enlist `a; market:enlist `fx;
                bid:enlist 1.1; ask:enlist 1.1002; clock:enlist `venue);
        .qpipe.source.hdb_fx_markouts.complete_through[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb]};
    `.qt.qpipe.job.hdb_fx_markouts_backfill.fills_late set f;
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qt.qpipe.job.hdb_fx_markouts_backfill.fills_late[]}};
    .qunit.assertEquals[r;2026.09.17D10:00:20;"no further than the newest FX execution (the 10:00:21 fill is crypto): the next day is not planned before its fills land"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_complete_through_ignores_a_newer_six_letter_crypto_pair:{[t]
    f:{`market_data set .qt.support.stand_in_market_data (update market:`fx from .qpipe.source.hdb_fx_markouts.raw_market_data[]),
            ([] source_time:enlist 2026.09.18D10:00:00; sym:enlist `EURUSD; venue:enlist `a; market:enlist `fx;
                bid:enlist 1.1; ask:enlist 1.1002; clock:enlist `venue);
        `executions upsert update date:`date$source_time from ([] source_time:2#2026.09.18D14:00:00; venue:2#`binance; sym:`BTCUSD`ETHBTC; side:2#1; size:2#0.1; price:2#100f; fill_id:("c8";"c9"); clock:2#`venue);
        .qpipe.source.hdb_fx_markouts.complete_through[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb]};
    `.qt.qpipe.job.hdb_fx_markouts_backfill.six_late set f;
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qt.qpipe.job.hdb_fx_markouts_backfill.six_late[]}};
    .qunit.assertEquals[r;2026.09.17D10:00:20;"BTCUSD and ETHBTC are six letters but not routable: the newest FX fill still bounds"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_complete_through_ignores_a_newer_crypto_fill:{[t]
    f:{`market_data set .qt.support.stand_in_market_data (update market:`fx from .qpipe.source.hdb_fx_markouts.raw_market_data[]),
            ([] source_time:enlist 2026.09.18D10:00:00; sym:enlist `EURUSD; venue:enlist `a; market:enlist `fx;
                bid:enlist 1.1; ask:enlist 1.1002; clock:enlist `venue);
        `executions upsert update date:`date$source_time from ([] source_time:enlist 2026.09.18D14:00:00; venue:enlist `binance; sym:enlist `$"BTC-USDT"; side:enlist 1; size:enlist 0.1; price:enlist 62000f; fill_id:enlist "c9"; clock:enlist `venue);
        .qpipe.source.hdb_fx_markouts.complete_through[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb]};
    `.qt.qpipe.job.hdb_fx_markouts_backfill.crypto_late set f;
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qt.qpipe.job.hdb_fx_markouts_backfill.crypto_late[]}};
    .qunit.assertEquals[r;2026.09.17D10:00:20;"the newest FX fill, not the crypto one at 09.18 14:00"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_complete_through_reads_only_the_fx_books:{[t]
    / the FX feed stopped at 10:00:25 while the crypto recorder kept landing until 14:00 (#2416)
    f:{`market_data set .qt.support.stand_in_market_data ([] source_time:2026.09.17D10:00:25 2026.09.17D14:00:00;
            sym:(`EURUSD;`$"BTC-USDT"); venue:`a`binance; market:`fx`crypto; bid:1.1 62000f; ask:1.1002 62010f; clock:2#`venue);
        .qpipe.source.hdb_fx_markouts.complete_through[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb]};
    `.qt.qpipe.job.hdb_fx_markouts_backfill.mixed set f;
    r:.qt.support.without_receipt_skew {.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qt.qpipe.job.hdb_fx_markouts_backfill.mixed[]}};
    .qunit.assertEquals[r;2026.09.17D10:00:15;"the newest FX book less the furthest horizon, not the newest crypto one"]};

.qt.qpipe.job.hdb_fx_markouts_backfill.test_an_hdb_without_books_vouches_for_nothing:{[t]
    f:{`market_data set 0#.qt.support.stand_in_market_data update market:`fx from .qpipe.source.hdb_fx_markouts.raw_market_data[];
        .qpipe.source.hdb_fx_markouts.complete_through[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb]};
    `.qt.qpipe.job.hdb_fx_markouts_backfill.empty set f;
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {.qt.qpipe.job.hdb_fx_markouts_backfill.empty[]};
    .qunit.assertEquals[r;-0Wp;"no book yet: nothing is complete, not a wrapped far-future instant"]};

/ #3147 HDB-3: a spec whose reference the twin cannot read fails the window rather than replacing the live rows with unavailable ones
.qt.qpipe.job.hdb_fx_markouts_backfill.test_a_reference_with_an_offset_fails_the_query:{[t]
    .qetl.reference.register[`qt_fx_twin_offset;`venues`stale`offset`transform`combine!(`all;`spec;0D00:00:02;`top;`best)];
    was:.qpipe.transform.fx_markout_outputs.job_spec;
    `.qpipe.transform.fx_markout_outputs.job_spec set was,enlist[`reference]!enlist `qt_fx_twin_offset;
    r:.qt.qpipe.job.hdb_fx_markouts_backfill.with_hdb {@[{.qpipe.source.hdb_fx_markouts.query[.qt.qpipe.job.hdb_fx_markouts_backfill.hdb;2026.09.17D00:00;2026.09.18D00:00]};::;{[e] (`refused;e)}]};
    `.qpipe.transform.fx_markout_outputs.job_spec set was;
    .qetl.reference.variants:(enlist `qt_fx_twin_offset) _ .qetl.reference.variants;
    .qunit.assertEquals[first r;`refused;"the query refuses"];
    .qunit.assertTrue[(last r) like "hdb_fx_markouts: the HDB twin reads the latest top of book at each instant it probes, so it cannot price reference qt_fx_twin_offset - its offset*";"naming the reference and why"]};
