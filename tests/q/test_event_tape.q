// test_event_tape.q - the event tape shape and the two features it unblocks
// (issue #46). Contract and rationale: docs/architecture/event-tape.md.
//
// Load src/init.q, src/etl/core/source_contract.q,
// src/etl/sources/demo_events.q, tests/lib/qunit.q and tests/lib/support.q
// before this file.


.qt.qpipe.event_tape.d:{[n] 2026.09.11D09:00:00.000000000+(n*1000000000)}

/ A minimal tape built inline, so a test's expected value can be read off
/ the input rather than derived from the fixture. Times ascending, per the
/ sortedness contract.
.qt.qpipe.event_tape.tape:{[actions;sides;sizes]
    ([] time:.qt.qpipe.event_tape.d[til count actions];
        sym:(count actions)#`EURUSD;
        action:actions;
        side:sides;
        size:sizes;
        price:(count actions)#1.0842;
        order_id:"j"$til count actions;
        pip_factor:(count actions)#10000j)}

/ --- the shape is a registered source under the source contract -----------

.qt.qpipe.event_tape.test_the_event_source_is_registered_on_load:{[t]
    .qunit.assertEquals[`demo_events in .qetl.source.defined[];1b;"loading the source file registers it, so declaration and implementation cannot drift"]};

.qt.qpipe.event_tape.test_the_fixture_satisfies_its_own_contract:{[t]
    .qunit.assertEquals[.qetl.source.validate_fixture `demo_events;1b;"the synthetic tape matches the shape it declares"]};

/ First composite key in this tree: one order_id produces an add and then
/ exactly one terminal event, so the pair is unique where order_id is not.
.qt.qpipe.event_tape.test_the_row_key_is_composite:{[t]
    .qunit.assertEquals[.qetl.source.row_key `demo_events;`order_id`action;"order_id alone does not identify an event"]};

.qt.qpipe.event_tape.test_the_tape_is_a_superset_of_the_trades_shape:{[t]
    trades_cols:`time`sym`side`size`pip_factor;
    .qunit.assertEquals[all trades_cols in .qpipe.source.demo_events.columns;1b;"a tape filtered to trades is trade-shaped, so the markout family keeps working on it"]};

.qt.qpipe.event_tape.test_the_window_is_taken_on_event_time:{[t]
    one:last .qetl.source.fetch_window[`demo_events;0Ni;.qt.qpipe.event_tape.d[0];.qt.qpipe.event_tape.d[1]];
    .qunit.assertEquals[count one;1;"one second of a ten-second tape is one event, not ten"]};

/ --- require_tape: three silent failures, refused ------------------------

.qt.qpipe.event_tape.test_a_well_formed_tape_is_accepted:{[t]
    .qunit.assertEquals[.qf.mkt.require_tape .qt.qpipe.event_tape.tape[`add`trade;1 1;1000 1000f];1b;"the ordinary case"]};

/ A missing column reads as a null in most q code, so a windowed count over
/ it returns 0 rather than erroring.
.qt.qpipe.event_tape.test_a_tape_missing_a_column_is_refused:{[t]
    .qunit.assertThrows[{.qf.mkt.require_tape x};delete side from .qt.qpipe.event_tape.tape[`add`trade;1 1;1000 1000f];"*is missing required column*";"a missing column would make every side-based feature silently report zero"]};

/ A typo'd action is never matched by action=`trade, so every trade-based
/ ratio reports on an empty set with no error at all.
.qt.qpipe.event_tape.test_an_unknown_action_is_refused:{[t]
    .qunit.assertError[{.qf.mkt.require_tape x};update action:`trades from .qt.qpipe.event_tape.tape[`add`trade;1 1;1000 1000f] where i=1;"an unmatched action makes a ratio report on an empty set"]};

.qt.qpipe.event_tape.test_the_unknown_action_error_names_the_offender:{[t]
    bad:update action:`trades from .qt.qpipe.event_tape.tape[`add`trade;1 1;1000 1000f] where i=1;
    err:@[{.qf.mkt.require_tape x; ""};bad;{x}];
    .qunit.assertEquals[err like "*trades*";1b;"the message names the action it did not recognise"]};

/ Rejecting beats sorting: the tape is sorted by construction, so sorting on
/ every call pays O(n log n) to hide a caller's bug - and an unsorted tape
/ makes every rolling window return a plausible wrong number.
.qt.qpipe.event_tape.test_an_unsorted_tape_is_refused:{[t]
    .qunit.assertError[{.qf.mkt.require_tape x};`time xdesc .qt.qpipe.event_tape.tape[`add`trade`cancel;1 1 1;1000 1000 1000f];"a rolling window over an unsorted tape returns a plausible wrong number"]};

/ #2428: an unsized trade double-counted the previous trade's volume in a
/ VPIN bucket (VPIN read 2), shifted large_trade_threshold a rank and
/ counted as an odd lot. A negative size breaks the bucket arithmetic too.
.qt.qpipe.event_tape.test_require_tape_refuses_an_unsized_trade:{[t]
    tp:([] time:2026.01.02D10:00:00+(1000000000*til 3); sym:3#`EURUSD; action:3#`trade; side:1 1 -1; size:5e6 0n 2e6);
    .qunit.assertThrows[.qf.mkt.require_tape;tp;"require_tape: 1 trade(s) with a null or negative size*";"a trade with no size is refused"];
    .qunit.assertThrows[.qf.mkt.vpin[;5e6;1];tp;"require_tape: 1 trade(s) with a null or negative size*";"so VPIN cannot read 2"];
    .qunit.assertThrows[.qf.mkt.require_tape;update size:5e6 -1e6 2e6 from tp;"require_tape: 1 trade(s) with a null or negative size*";"nor a signed size"]};

/ #2531: q orders null below every number, so an unsided trade was booked as
/ a sell (one made a bucket fully one-sided, VPIN 1); side 0 counted as
/ neither side and side 2 doubled the trade's signed flow.
.qt.qpipe.event_tape.test_require_tape_refuses_a_side_other_than_one_or_minus_one:{[t]
    tp:([] time:2026.01.02D10:00:00+(1000000000*til 4); sym:4#`EURUSD; action:4#`trade; side:1 -1 0N 1; size:5 5 10 1f);
    msg:"require_tape: 1 trade(s) with a side other than 1 or -1*";
    .qunit.assertThrows[.qf.mkt.require_tape;tp;msg;"a trade with no side is refused"];
    .qunit.assertThrows[.qf.mkt.vpin[;10f;1];tp;msg;"so VPIN cannot book it as a sell"];
    .qunit.assertThrows[.qf.mkt.signed_trade_flow;update side:1 -1 2 1 from tp;msg;"nor a side of 2, which doubled the flow"];
    .qunit.assertThrows[.qf.mkt.require_tape;update side:1 -1 0 1 from tp;msg;"nor a side of 0, which counted as neither"];
    .qunit.assertThrows[.qf.mkt.require_tape;update side:`buy`sell`buy`buy from tp;"require_tape: 4 trade(s) with a side other than 1 or -1*";"nor a side spelled as a symbol"];
    .qunit.assertEquals[.qf.mkt.require_tape update side:1 -1 0N 1, action:`trade`trade`add`trade from tp;1b;"an add's side is not a trade's aggressor, so it is not checked"]};

.qt.qpipe.event_tape.test_a_non_table_is_refused:{[t]
    .qunit.assertThrows[{.qf.mkt.require_tape x};`not`a`table;"*expected a table*";"the precondition covers shape as well as content"]};

/ --- signed_trade_flow (ROADMAP #19) ------------------------------------

/ Only trades move volume. An add and a cancel of the same size must not
/ net into the flow, which is the whole reason the function filters.
.qt.qpipe.event_tape.test_only_trades_contribute_to_flow:{[t]
    tp:.qt.qpipe.event_tape.tape[`add`cancel`trade;1 1 1;5000 5000 100f];
    .qunit.assertEquals[.qf.mkt.signed_trade_flow tp;100f;"a 5000 add and a 5000 cancel contribute nothing; only the 100 trade counts"]};

.qt.qpipe.event_tape.test_a_buy_aggressor_gives_positive_flow:{[t]
    .qunit.assertEquals[.qf.mkt.signed_trade_flow .qt.qpipe.event_tape.tape[enlist `trade;enlist 1;enlist 1000f];1000f;"buyers crossing the spread is positive pressure"]};

.qt.qpipe.event_tape.test_a_sell_aggressor_gives_negative_flow:{[t]
    .qunit.assertEquals[.qf.mkt.signed_trade_flow .qt.qpipe.event_tape.tape[enlist `trade;enlist -1;enlist 1000f];-1000f;"sellers crossing is negative"]};

.qt.qpipe.event_tape.test_flow_nets_the_two_sides:{[t]
    .qunit.assertEquals[.qf.mkt.signed_trade_flow .qt.qpipe.event_tape.tape[`trade`trade;1 -1;1000 1500f];-500f;"1000 bought against 1500 sold is 500 net sold"]};

.qt.qpipe.event_tape.test_a_tape_with_no_trades_has_zero_flow:{[t]
    .qunit.assertEquals[.qf.mkt.signed_trade_flow .qt.qpipe.event_tape.tape[`add`cancel;1 1;1000 1000f];0f;"no volume moved, so no flow - distinct from an undefined ratio"]};

/ Size is unsigned in the tape and signed by multiplying, per the shape
/ contract. A signed size column would make `sum size` meaningless.
.qt.qpipe.event_tape.test_the_fixture_flow_matches_its_trades:{[t]
    .qunit.assertEquals[.qf.mkt.signed_trade_flow .qpipe.source.demo_events.fixture[];-500000f;"the fixture buys 1M and sells 1.5M aggressively"]};

/ --- cumulative_trade_flow ----------------------------------------------

/ Indexed to trade events only: a cumulative delta carried against add and
/ cancel rows would repeat values and invite a reader to treat the repeats
/ as observations.
.qt.qpipe.event_tape.test_cumulative_flow_has_one_row_per_trade:{[t]
    tp:.qt.qpipe.event_tape.tape[`add`trade`cancel`trade;1 1 1 -1;5000 100 5000 400f];
    .qunit.assertEquals[count .qf.mkt.cumulative_trade_flow tp;2;"two trades, two rows - not four"]};

.qt.qpipe.event_tape.test_cumulative_flow_is_a_running_total:{[t]
    tp:.qt.qpipe.event_tape.tape[`trade`trade`trade;1 1 -1;100 200 50f];
    .qunit.assertEquals[exec cum_flow from .qf.mkt.cumulative_trade_flow tp;100 300 250f;"each row is the net flow up to and including that trade"]};

.qt.qpipe.event_tape.test_cumulative_flow_ends_at_the_scalar_flow:{[t]
    tp:.qpipe.source.demo_events.fixture[];
    .qunit.assertEquals[last exec cum_flow from .qf.mkt.cumulative_trade_flow tp;.qf.mkt.signed_trade_flow tp;"the last cumulative value is the total, or one of the two is wrong"]};

/ --- cancel_to_trade_ratio (ROADMAP #23) --------------------------------

.qt.qpipe.event_tape.test_the_ratio_is_cancels_over_trades:{[t]
    tp:.qt.qpipe.event_tape.tape[`cancel`cancel`cancel`trade`trade;1 1 1 1 1;5#1000f];
    .qunit.assertEquals[.qf.mkt.cancel_to_trade_ratio tp;1.5;"three cancels to two trades"]};

.qt.qpipe.event_tape.test_adds_do_not_affect_the_ratio:{[t]
    with_adds:.qt.qpipe.event_tape.tape[`add`cancel`add`trade;1 1 1 1;4#1000f];
    without:.qt.qpipe.event_tape.tape[`cancel`trade;1 1;2#1000f];
    .qunit.assertEquals[.qf.mkt.cancel_to_trade_ratio[with_adds];.qf.mkt.cancel_to_trade_ratio without;"the ratio is about cancels and trades; adds are neither"]};

/ 0n, not 0 and not 0w. Zero would read as "no cancelling happening", the
/ opposite of the truth when cancels occur with nothing trading; 0w
/ propagates into any average a caller takes.
.qt.qpipe.event_tape.test_no_trades_gives_null_not_zero_or_infinity:{[t]
    r:.qf.mkt.cancel_to_trade_ratio .qt.qpipe.event_tape.tape[`add`cancel`cancel;1 1 1;3#1000f];
    .qunit.assertEquals[(null r;r=0f;r=0w);(1b;0b;0b);"an empty denominator is undefined, not zero and not infinite"]};

.qt.qpipe.event_tape.test_the_fixture_ratio_matches_its_counts:{[t]
    .qunit.assertEquals[.qf.mkt.cancel_to_trade_ratio .qpipe.source.demo_events.fixture[];1.5;"three cancels, two trades"]};

/ --- cancel_to_trade_ratio_by: the hit_ratio_by shape -------------------

.qt.qpipe.event_tape.test_grouping_by_sym_gives_one_row_per_sym:{[t]
    tp:.qt.qpipe.event_tape.tape[`cancel`trade`cancel`trade;1 1 1 1;4#1000f];
    tp:update sym:`EURUSD`EURUSD`GBPUSD`GBPUSD from tp;
    r:.qf.mkt.cancel_to_trade_ratio_by[tp;0Nn;enlist `sym];
    .qunit.assertEquals[count r;2;"two syms, two ratios"]};

.qt.qpipe.event_tape.test_a_null_bucket_size_disables_time_bucketing:{[t]
    tp:.qt.qpipe.event_tape.tape[`cancel`trade;1 1;2#1000f];
    r:.qf.mkt.cancel_to_trade_ratio_by[tp;0Nn;enlist `sym];
    .qunit.assertEquals[`time in cols r;0b;"no time column when bucketing is disabled, matching hit_ratio_by"]};

.qt.qpipe.event_tape.test_bucketing_puts_the_time_back:{[t]
    tp:.qt.qpipe.event_tape.tape[`cancel`trade;1 1;2#1000f];
    r:.qf.mkt.cancel_to_trade_ratio_by[tp;0D01:00:00;enlist `sym];
    .qunit.assertEquals[`time in cols 0!r;1b;"an hourly bucket groups by the floored time as well as the group columns"]};

/ A group with cancels and no trade. The scalar form has returned 0n for
/ this since it was written, and the grouped form returned 0w - the two
/ disagreeing on the same events, against the docstring's own promise that
/ "buckets with no trade get 0n". The neighbouring populated group is the
/ point of the fixture: a guard that nulls everything would pass a test
/ that only checked the quiet group.
.qt.qpipe.event_tape.mixed_tape:{[]
    tp:.qt.qpipe.event_tape.tape[`cancel`cancel`cancel`trade;1 1 1 1;4#1000f];
    update sym:`EURUSD`GBPUSD`GBPUSD`GBPUSD from tp}

.qt.qpipe.event_tape.test_a_group_with_no_trades_is_null_not_infinity:{[t]
    r:.qf.mkt.cancel_to_trade_ratio_by[.qt.qpipe.event_tape.mixed_tape[];0Nn;enlist `sym];
    / the whole column, not its first item: `first` of no rows is 0n too, so a
    / missing EURUSD row passed as a null ratio (#3193)
    .qunit.assertEquals[exec ratio from r where sym=`EURUSD;enlist 0n;
        "one EURUSD row: cancels with nothing trading is undefined, not infinite"];
    .qunit.assertEquals[first exec ratio from r where sym=`GBPUSD;2f;
        "and the group that did trade keeps its ratio - the guard nulls a zero denominator, not every group"]};

.qt.qpipe.event_tape.test_a_bucket_with_no_trades_is_null_not_infinity:{[t]
    r:0!.qf.mkt.cancel_to_trade_ratio_by[.qt.qpipe.event_tape.mixed_tape[];0D01:00:00;enlist `sym];
    .qunit.assertEquals[exec ratio from r where sym=`EURUSD;enlist 0n;
        "one EURUSD bucket: the bucketed form guards too - a quiet bucket is the common case, which is why 0w here would poison an average over buckets"];
    .qunit.assertEquals[first exec ratio from r where sym=`GBPUSD;2f;"the busy bucket is unaffected"]};

.qt.qpipe.event_tape.test_the_grouped_and_scalar_forms_agree_on_a_cancel_only_tape:{[t]
    / The invariant the bug broke: one tape, one group, two code paths,
    / one answer.
    tp:select from .qt.qpipe.event_tape.mixed_tape[] where sym=`EURUSD;
    grouped:first exec ratio from .qf.mkt.cancel_to_trade_ratio_by[tp;0Nn;enlist `sym];
    .qunit.assertEquals[(null grouped;null .qf.mkt.cancel_to_trade_ratio tp);(1b;1b);
        "grouped and ungrouped give the same answer for the same events"]};

.qt.qpipe.event_tape.test_undefined_if_zero_is_the_guard_and_only_the_guard:{[t]
    .qunit.assertTrue[null .qf.mkt.undefined_if_zero 0;"zero becomes undefined"];
    .qunit.assertEquals[.qf.mkt.undefined_if_zero 3;3;"and anything else is untouched"];
    .qunit.assertEquals[.qf.mkt.undefined_if_zero 0 2 0 5;0n 2 0n 5f;"vectorised, because a functional select hands it one value per group"]};

.qt.qpipe.event_tape.test_grouped_ratios_match_the_ungrouped_one_for_a_single_group:{[t]
    tp:.qpipe.source.demo_events.fixture[];
    r:.qf.mkt.cancel_to_trade_ratio_by[tp;0Nn;enlist `sym];
    .qunit.assertEquals[first exec ratio from r;.qf.mkt.cancel_to_trade_ratio tp;"one sym grouped must equal the whole-tape ratio"]};

.qt.qpipe.event_tape.test_the_grouped_form_also_validates_its_tape:{[t]
    .qunit.assertError[{.qf.mkt.cancel_to_trade_ratio_by[x;0Nn;enlist `sym]};`time xdesc .qt.qpipe.event_tape.tape[`cancel`trade`add;1 1 1;3#1000f];"every entry point checks the precondition, not just the scalar one"]};

/ --- the worker over this source (#124's second worker) -----------------

/ The point of the generic shell: this worker is 47 lines, of which the
/ contract globals are most, and it inherits coverage, retry, dry-run,
/ resumption and logging without restating any of it.

.qt.qpipe.event_tape.beforeNamespace_worker:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qpipe.event_tape.setUp_worker:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_DEMO_EVENTS;""];
    .qetl.job.bounded.state.release_lock `demo_events_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_events_backfill;
    `event_tape set 0#.qpipe.source.demo_events.fixture[];
    }

.qt.qpipe.event_tape.tearDown_worker:{[] .qpipe.job.demo_events_backfill.cleanup[];}

.qt.qpipe.event_tape.espec:{[from_n;to_n] `source_version`range_from`range_to!(`v1;.qt.qpipe.event_tape.d[from_n];.qt.qpipe.event_tape.d[to_n])}

.qt.qpipe.event_tape.test_the_worker_satisfies_the_bounded_contract:{[t]
    .qunit.assertEquals[.qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];.qt.support.fixture_spec .qt.qpipe.event_tape.espec[0;10];"a 47-line declaration still satisfies the contract in full"]};

.qt.qpipe.event_tape.test_the_worker_publishes_the_windowed_events:{[t]
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    r:.qpipe.job.demo_events_backfill.run[];
    .qunit.assertEquals[(r`state;r`rows_published;count value `event_tape);(`completed;10;10);"ten seconds of a ten-event tape, published once each"]};

/ Inherited from the shell, not restated in the worker: an already-covered
/ range is idle, and idle is a success.
.qt.qpipe.event_tape.test_a_second_run_is_idle:{[t]
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    .qpipe.job.demo_events_backfill.run[];
    .qunit.assertEquals[(.qpipe.job.demo_events_backfill.run[])`state;`idle;"coverage skipping comes free with the shell"]};

.qt.qpipe.event_tape.test_the_worker_honours_dry_run:{[t]
    setenv[`UQF_DRY_RUN;"true"];
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    .qpipe.job.demo_events_backfill.run[];
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[(count value `event_tape;count value `etl_coverage);(0;0);"dry run comes free too - nothing published, no coverage staged"]};

/ The two workers must not share state. They have separate namespaces and
/ separate `progress` globals for exactly this reason - stamped one set per
/ worker by .qetl.job.bounded.define, so a run of one leaves the other's untouched.
.qt.qpipe.event_tape.test_the_two_workers_have_separate_state:{[t]
    other:.qpipe.job.demo_deals_backfill.progress;
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    .qpipe.job.demo_events_backfill.run[];
    .qunit.assertEquals[.qpipe.job.demo_events_backfill.progress`windows_completed;1;"the run counted its one window"];
    .qunit.assertEquals[.qpipe.job.demo_deals_backfill.progress;other;
        "two workers in one process, two sets of accumulators - the other's is untouched"]};

/ The declared width is hourly, but the fixture's range is ten SECONDS, so
/ the single window is clipped to the range - the final window is never
/ extended past to_ts. The first draft of this test asserted the
/ window was an hour wide and failed, which is the clipping working: a
/ window running past the requested range would record coverage for a range
/ nobody asked for.
.qt.qpipe.event_tape.test_the_worker_uses_its_own_window_width:{[t]
    .qunit.assertEquals[.qetl.job.bounded.def[`demo_events_backfill]`width;0D01:00:00;"an event tape is denser than a deal feed, so its windows are hourly, not daily"]};

.qt.qpipe.event_tape.test_a_short_range_gives_one_clipped_window:{[t]
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    w:first .qpipe.job.demo_events_backfill.plan 0Np;
    .qunit.assertEquals[w`range_to;.qt.qpipe.event_tape.d[10];"the final window is clipped to the range, never extended past it"]};

.qt.qpipe.event_tape.test_a_long_range_is_split_at_the_declared_width:{[t]
    .qpipe.job.demo_events_backfill.init `source_version`range_from`range_to!(`v1;.qt.qpipe.event_tape.d[0];(.qt.qpipe.event_tape.d[0])+0D03:00:00);
    .qunit.assertEquals[count .qpipe.job.demo_events_backfill.plan 0Np;3;"three hours at one hour each"]};

/ --- volume bucketing (ROADMAP #25's primitive) -------------------------

/ The hand-worked example, with a trade that STRADDLES a boundary - the case
/ the whole splitting design exists for. Sizes 100, 250, 100 with V=200:
/ .
/   bucket 0 [0,200):   trade0's 100 buy + trade1's first 100 sell
/   bucket 1 [200,400): trade1's remaining 150 sell + trade2's first 50 buy
/   bucket 2 [400,450): trade2's last 50 - INCOMPLETE, discarded
.qt.qpipe.event_tape.test_a_straddling_trade_is_split_across_buckets:{[t]
    b:.qf.mkt.volume_buckets[.qt.qpipe.event_tape.tape[`trade`trade`trade;1 -1 1;100 250 100f];200f];
    .qunit.assertEquals[
        (exec buy_volume from b;exec sell_volume from b);
        (100 50f;100 150f);
        "trade1's 250 splits 100/150 across the boundary, so each bucket holds exactly 200"]};

.qt.qpipe.event_tape.test_the_incomplete_final_bucket_is_discarded:{[t]
    b:.qf.mkt.volume_buckets[.qt.qpipe.event_tape.tape[`trade`trade`trade;1 -1 1;100 250 100f];200f];
    .qunit.assertEquals[count b;2;"450 of volume at V=200 is two complete buckets; the trailing 50 is not comparable"]};

/ Every complete bucket must hold exactly bucket_volume, or VPIN's
/ denominator (n * bucket_volume) is wrong.
.qt.qpipe.event_tape.test_every_bucket_holds_exactly_the_bucket_volume:{[t]
    b:.qf.mkt.volume_buckets[.qt.qpipe.event_tape.tape[`trade`trade`trade`trade;1 -1 1 -1;70 130 90 110f];100f];
    .qunit.assertEquals[exec buy_volume+sell_volume from b;(count b)#100f;"unequal buckets would make VPIN systematically wrong by however lumpy the tape is"]};

.qt.qpipe.event_tape.test_only_trades_are_bucketed:{[t]
    with_noise:.qt.qpipe.event_tape.tape[`add`trade`cancel`trade;1 1 1 -1;5000 100 5000 100f];
    b:.qf.mkt.volume_buckets[with_noise;100f];
    .qunit.assertEquals[(count b;exec buy_volume from b);(2;100 0f);"a 5000 add does not become 50 buckets of volume"]};

.qt.qpipe.event_tape.test_a_tape_with_less_volume_than_one_bucket_gives_no_buckets:{[t]
    .qunit.assertEquals[count .qf.mkt.volume_buckets[.qt.qpipe.event_tape.tape[enlist `trade;enlist 1;enlist 50f];200f];0;"an incomplete bucket is not an observation"]};

.qt.qpipe.event_tape.test_a_tape_with_no_trades_gives_no_buckets:{[t]
    .qunit.assertEquals[count .qf.mkt.volume_buckets[.qt.qpipe.event_tape.tape[`add`cancel;1 1;100 100f];10f];0;"adds and cancels move no volume"]};

.qt.qpipe.event_tape.test_the_end_time_is_when_the_bucket_filled:{[t]
    b:.qf.mkt.volume_buckets[.qt.qpipe.event_tape.tape[`trade`trade`trade;1 -1 1;100 250 100f];200f];
    .qunit.assertEquals[exec end_time from b;.qt.qpipe.event_tape.d each 1 2;"a bucket's observation completes at the trade that filled it"]};

.qt.qpipe.event_tape.test_a_non_positive_bucket_volume_is_refused:{[t]
    .qunit.assertThrows[{.qf.mkt.volume_buckets[.qt.qpipe.event_tape.tape[enlist `trade;enlist 1;enlist 100f];x]};0f;"*bucket_volume must be positive*";"a zero bucket volume would divide by zero and produce infinitely many buckets"]};

/ --- vpin (ROADMAP #25) -------------------------------------------------

/ With n_buckets=1 each value is just that bucket's imbalance over the
/ bucket volume, which makes the arithmetic checkable by hand: 0/200 and
/ 100/200.
.qt.qpipe.event_tape.test_vpin_is_the_imbalance_as_a_fraction_of_bucket_volume:{[t]
    v:.qf.mkt.vpin[.qt.qpipe.event_tape.tape[`trade`trade`trade;1 -1 1;100 250 100f];200f;1];
    .qunit.assertEquals[exec vpin from v;0 0.5;"a balanced bucket is 0, one 50% one-sided is 0.5"]};

/ The trailing window: (0 + 100) / (2 * 200) = 0.25, and the first bucket
/ has no answer because the window has not filled.
.qt.qpipe.event_tape.test_vpin_averages_over_the_trailing_window:{[t]
    v:.qf.mkt.vpin[.qt.qpipe.event_tape.tape[`trade`trade`trade;1 -1 1;100 250 100f];200f;2];
    .qunit.assertEquals[exec vpin from v;(0n;0.25);"the mean absolute imbalance over two buckets, normalised"]};

/ A partly-filled msum window gives a smaller numerator over the same
/ denominator, which would read as an unusually BALANCED market rather than
/ as "not enough data". Nulled instead.
.qt.qpipe.event_tape.test_vpin_is_null_until_the_window_fills:{[t]
    v:.qf.mkt.vpin[.qt.qpipe.event_tape.tape[`trade`trade`trade`trade;1 -1 1 -1;100 100 100 100f];100f;3];
    .qunit.assertEquals[null exec vpin from v;1100b;"the first two of four buckets have no answer, and 0 would be a wrong one"]};

/ A perfectly one-sided tape is the definitional maximum.
.qt.qpipe.event_tape.test_an_entirely_one_sided_tape_gives_vpin_one:{[t]
    v:.qf.mkt.vpin[.qt.qpipe.event_tape.tape[`trade`trade;1 1;100 100f];100f;1];
    .qunit.assertEquals[exec vpin from v;1 1f;"every bucket entirely one-sided is the maximum toxicity the measure can report"]};

.qt.qpipe.event_tape.test_a_perfectly_balanced_tape_gives_vpin_zero:{[t]
    v:.qf.mkt.vpin[.qt.qpipe.event_tape.tape[`trade`trade;1 -1;100 100f];200f;1];
    .qunit.assertEquals[exec vpin from v;enlist 0f;"buys exactly offsetting sells is zero imbalance"]};

.qt.qpipe.event_tape.test_vpin_is_bounded_by_zero_and_one:{[t]
    v:exec vpin from .qf.mkt.vpin[.qpipe.source.demo_events.fixture[];1000000f;1];
    defined:v where not null v;
    .qunit.assertEquals[all (defined>=0f) and defined<=1f;1b;"a fraction of bucket volume cannot leave 0..1"]};

.qt.qpipe.event_tape.test_a_non_positive_n_buckets_is_refused:{[t]
    .qunit.assertThrows[{.qf.mkt.vpin[.qt.qpipe.event_tape.tape[enlist `trade;enlist 1;enlist 100f];100f;x]};0;"*n_buckets must be a positive integer*";"averaging over zero buckets is not a question"]};

.qt.qpipe.event_tape.test_vpin_on_a_tape_with_no_buckets_is_empty:{[t]
    .qunit.assertEquals[count .qf.mkt.vpin[.qt.qpipe.event_tape.tape[`add`cancel;1 1;100 100f];10f;1];0;"no trades, no buckets, no values - rather than a zero"]};

/ --- trade_arrival_rate (ROADMAP #26) -----------------------------------

/ Three trades one second apart is two intervals over two seconds = 1/s.
/ Intervals, not events: three events do not make three arrivals-per-second.
.qt.qpipe.event_tape.test_the_arrival_rate_counts_intervals_not_events:{[t]
    .qunit.assertEquals[.qf.mkt.trade_arrival_rate .qt.qpipe.event_tape.tape[`trade`trade`trade;1 1 1;3#100f];1f;"three trades one second apart is one arrival per second"]};

.qt.qpipe.event_tape.test_adds_and_cancels_are_not_arrivals:{[t]
    mixed:.qt.qpipe.event_tape.tape[`trade`add`cancel`trade;1 1 1 1;4#100f];
    .qunit.assertEquals[.qf.mkt.trade_arrival_rate mixed;(1%3)*1;"two trades three seconds apart, whatever happened between them"]};

/ One trade gives no information about a rate, and neither do several at the
/ same instant. 0n, not 0w - which would propagate into any average - and
/ not 0, which would read as "no trading".
.qt.qpipe.event_tape.test_a_single_trade_has_no_rate:{[t]
    .qunit.assertEquals[null .qf.mkt.trade_arrival_rate .qt.qpipe.event_tape.tape[enlist `trade;enlist 1;enlist 100f];1b;"one event is not a rate"]};

.qt.qpipe.event_tape.test_a_tape_with_no_trades_has_no_rate:{[t]
    .qunit.assertEquals[null .qf.mkt.trade_arrival_rate .qt.qpipe.event_tape.tape[`add`cancel;1 1;100 100f];1b;"undefined, not zero"]};

.qt.qpipe.event_tape.test_the_grouped_form_counts_trades_per_bucket:{[t]
    r:.qf.mkt.trade_arrival_rate_by[.qpipe.source.demo_events.fixture[];0D01:00:00;enlist `sym];
    .qunit.assertEquals[first exec trades from r;2;"the fixture's two trades fall in one hourly bucket"]};

.qt.qpipe.event_tape.test_the_grouped_form_validates_its_tape:{[t]
    .qunit.assertError[{.qf.mkt.trade_arrival_rate_by[x;0Nn;enlist `sym]};`time xdesc .qt.qpipe.event_tape.tape[`trade`trade`add;1 1 1;3#100f];"every entry point checks the precondition"]};


/ --- the events worker's contract methods (#185 coverage) ----------------

/ Same gap the demo_deals worker had: five delegators that define
/ stamps and nothing calls. qcov reported each as an
/ uncovered statement. The one that matters most here is `facts`, which is
/ this worker's own code rather than a delegation - it is the hook that
/ attaches materialisation metadata, and an empty window must not make it
/ take min/max over nothing.

.qt.qpipe.event_tape.test_the_events_worker_declares_a_callable_contract:{[t]
    ok:all {[nm] 100h=type value ` sv `.qpipe.job.demo_events_backfill,nm} each .qetl.job.bounded.state.bounded_worker_methods;
    .qunit.assertEquals[ok;1b;"every required method is a function, not merely a name"]};

/ Called, not just declared. Existence is what define guarantees; that
/ each one reaches the shell with its arguments intact is what nothing did.
.qt.qpipe.event_tape.test_the_events_worker_spec_delegates:{[t]
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    .qunit.assertEquals[.qpipe.job.demo_events_backfill.spec[];.qetl.job.bounded.spec `demo_events_backfill;
        "the worker's spec is the shell's, not a second copy"]};

.qt.qpipe.event_tape.test_the_events_worker_fetch_delegates_with_its_window_in_order:{[t]
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    r:.qpipe.job.demo_events_backfill.fetch[.qt.qpipe.event_tape.d[0];.qt.qpipe.event_tape.d[1]];
    .qunit.assertEquals[r`state;`ok;"one second of the tape fetches cleanly"];
    .qunit.assertEquals[count r`result;1;
        "one second of a ten-second tape is one event - a swapped window gives none or ten"]};

.qt.qpipe.event_tape.test_the_events_worker_publish_delegates:{[t]
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    batch:(.qpipe.job.demo_events_backfill.fetch[.qt.qpipe.event_tape.d[0];.qt.qpipe.event_tape.d[1]])`result;
    .qunit.assertEquals[.qpipe.job.demo_events_backfill.publish batch;1;"publish reports what it wrote"];
    .qunit.assertEquals[count value `event_tape;1;"and the row reached the target"]};

.qt.qpipe.event_tape.test_the_events_worker_checkpoint_delegates:{[t]
    .qpipe.job.demo_events_backfill.init .qt.qpipe.event_tape.espec[0;10];
    .qpipe.job.demo_events_backfill.checkpoint[.qt.qpipe.event_tape.d[2]];
    .qunit.assertEquals[.qetl.job.bounded.state.load_checkpoint[`demo_events_backfill;.qt.support.fixture_spec .qt.qpipe.event_tape.espec[0;10]];
        .qt.qpipe.event_tape.d[2];
        "the cursor written through the delegator is the one the shell stores"]};

.qt.qpipe.event_tape.test_facts_on_an_empty_window_says_so_rather_than_computing_infinities:{[t]
    / Coverage records a zero-row window deliberately, so `facts` receives one.
    / min/max over an empty column yields infinities, which would be recorded
    / as though they were observations of the data.
    r:.qpipe.job.demo_events_backfill.facts[0#.qpipe.source.demo_events.fixture[]];
    .qunit.assertEquals[r`event_span;"empty window";"an empty window is reported as empty, not as a span"]};

.qt.qpipe.event_tape.test_facts_reports_the_span_and_the_trade_count:{[t]
    tape:.qpipe.source.demo_events.fixture[];
    r:.qpipe.job.demo_events_backfill.facts[tape];
    .qunit.assertEquals[r`distinct_syms;count distinct tape`sym;"one count per distinct symbol"];
    .qunit.assertEquals[r`trade_events;sum "j"$`trade=tape`action;"only trades are counted as trade events"];
    / A long, not an int: run facts are stored as text, and an int read "2i" (#606).
    .qunit.assertEquals[type r`trade_events;-7h;"a long"];
    .qunit.assertEquals[.qetl.run.as_text r`trade_events;string r`trade_events;"stored as a plain number"];
    .qunit.assertTrue[(r[`event_span]) like "*/*";"the span is from/to, not a single instant"]};


/ Grouping by a column other than sym: both functions pre-selected
/ time/sym(/action) only, so `venue threw 'venue.
.qt.qpipe.event_tape.test_ratios_and_rates_group_by_any_column:{[t]
    tp:update venue:`LN`LN`NY`NY from .qt.qpipe.event_tape.tape[`cancel`trade`cancel`trade;1 1 -1 -1;100 100 100 100];
    r:.qf.mkt.cancel_to_trade_ratio_by[tp;0Nn;enlist `venue];
    .qunit.assertEquals[exec ratio from 0!r;1 1f;"one cancel per trade at each venue"];
    a:.qf.mkt.trade_arrival_rate_by[tp;0Nn;enlist `venue];
    .qunit.assertEquals[exec trades from 0!a;1 1;"one trade at each venue"]};

/ #3154: the pooled features summed EURUSD buys and USDJPY sells into one
/ flow - VPIN 0 for a tape whose every sym was entirely one-sided. They refuse
/ a tape whose trades span syms, by name; one sym still computes.
.qt.qpipe.event_tape.two_sym_tape:{[]
    ([] time:2026.10.09D10:00:00+1000000000*til 4; sym:`EURUSD`USDJPY`EURUSD`USDJPY; action:4#`trade; side:1 -1 1 -1; size:4#1e6)}

.qt.qpipe.event_tape.test_pooled_features_refuse_a_tape_of_several_syms:{[t]
    tp:.qt.qpipe.event_tape.two_sym_tape[];
    msg:"tape trades 2 syms (EURUSD, USDJPY)*";
    .qunit.assertThrows[.qf.mkt.vpin[;2e6;1];tp;"vpin: ",msg;"vpin"];
    .qunit.assertThrows[.qf.mkt.volume_buckets[;2e6];tp;"volume_buckets: ",msg;"volume_buckets"];
    .qunit.assertThrows[.qf.mkt.signed_trade_flow;tp;"signed_trade_flow: ",msg;"signed_trade_flow"];
    .qunit.assertThrows[.qf.mkt.cumulative_trade_flow;tp;"cumulative_trade_flow: ",msg;"cumulative_trade_flow"];
    .qunit.assertThrows[.qf.mkt.large_trade_threshold[;0.9];tp;"large_trade_threshold: ",msg;"large_trade_threshold"];
    .qunit.assertThrows[.qf.mkt.odd_lot_imbalance[;2e6];tp;"odd_lot_imbalance: ",msg;"odd_lot_imbalance"];
    .qunit.assertEquals[exec vpin from .qf.mkt.vpin[select from tp where sym=`EURUSD;2e6;1];enlist 1f;"one sym: entirely one-sided"]};

/ #3401 MKTDATA3-16: integer sizes gave a long flow, where the cumulative
/ series and the stream are float, so the scalar did not match the series' last.
.qt.qpipe.event_tape.test_signed_trade_flow_is_a_float_as_the_cumulative_series_is:{[t]
    tp:.qt.qpipe.event_tape.tape[`trade`trade`trade;1 -1 1;3 1 2];
    .qunit.assertEquals[.qf.mkt.signed_trade_flow tp;4f;"a float, whatever the size type"];
    .qunit.assertEquals[.qf.mkt.signed_trade_flow tp;last exec cum_flow from .qf.mkt.cumulative_trade_flow tp;"the last of the cumulative series"]};

.qt.qpipe.event_tape.test_signed_trade_flow_widens_ints_before_summing:{[t]
    tp:.qt.qpipe.event_tape.tape[`trade`trade;1 1i;2000000000 2000000000i];
    .qunit.assertEquals[.qf.mkt.signed_trade_flow tp;4000000000f;"the sum of two int clips exceeds the int range"];
    .qunit.assertEquals[.qf.mkt.signed_trade_flow tp;last exec cum_flow from .qf.mkt.cumulative_trade_flow tp;"total agrees with running flow"]};

.qt.qpipe.event_tape.test_volume_clock_slack_is_bounded:{[t]
    .qunit.assertEquals[.qf.mkt.complete_buckets[1000000000f;1f];1000000000;"a billion units fill exactly a billion buckets"];
    .qunit.assertEquals[.qf.mkt.complete_buckets[sum 6#0.1;0.1];6;"roundoff at 0.6 still counts"];
    tp:.qt.qpipe.event_tape.tape[2#`trade;2#1;4999.999998 0.000002];
    .qunit.assertEquals[last .qf.mkt.bucket_closes[sums tp`size;1f;5000];1;"the final bucket needs the final trade"];
    .qunit.assertEquals[last (.qf.mkt.volume_buckets[tp;1f])`end_time;last tp`time;"VPIN uses the same close"]};

/ --- r3b: shared refusals and int sizes ---------------------------------

.qt.qpipe.event_tape.test_require_tape_refuses_a_null_time:{[t]
    tp:.qt.qpipe.event_tape.tape[`trade`trade;1 -1;2#1000f];
    .qunit.assertThrows[.qf.mkt.require_tape;@[tp;`time;{0Np,1_x}];"*null or infinite time*";"null time sorts first"]};

.qt.qpipe.event_tape.test_int_sizes_do_not_overflow_tape_sums:{[t]
    tp:update size:6#1000000000i from .qt.qpipe.event_tape.tape[6#`trade;1 -1 1 1 -1 1;6#1f];
    tf:update `float$size from tp;
    .qunit.assertEquals[.qf.mkt.volume_buckets[tp;2e9];.qf.mkt.volume_buckets[tf;2e9];"volume_buckets"];
    .qunit.assertEquals[.qf.mkt.large_trade_volume_share[tp;0.5];.qf.mkt.large_trade_volume_share[tf;0.5];"large share"];
    .qunit.assertEquals[.qf.mkt.odd_lot_imbalance[tp;2e9];.qf.mkt.odd_lot_imbalance[tf;2e9];"odd lot imbalance"]};

.qt.qpipe.event_tape.test_by_functions_refuse_a_bad_bucket_size_and_a_clashing_group:{[t]
    tp:update sym:`EURUSD from .qt.qpipe.event_tape.tape[`cancel`trade;1 1;2#1000f];
    .qunit.assertThrows[.qf.mkt.cancel_to_trade_ratio_by[tp;;enlist `sym];neg 0D00:30;"cancel_to_trade_ratio_by: bucket_size must be positive";"negative"];
    .qunit.assertThrows[.qf.mkt.cancel_to_trade_ratio_by[tp;;enlist `sym];0D;"cancel_to_trade_ratio_by: bucket_size must be positive";"zero"];
    .qunit.assertThrows[.qf.mkt.trade_arrival_rate_by[tp;;enlist `sym];neg 0D00:30;"trade_arrival_rate_by: bucket_size must be positive";"negative"];
    .qunit.assertThrows[.qf.mkt.trade_arrival_rate_by[tp;0Nn;];`trades;"*group column(s) trades would collide*";"output name"];
    .qunit.assertThrows[.qf.mkt.cancel_to_trade_ratio_by[tp;0D01:00:00;];`time;"*group column(s) time would collide*";"time"]};

.qt.qpipe.event_tape.test_by_functions_read_a_keyed_tape:{[t]
    tp:update sym:`EURUSD, id:til 2 from .qt.qpipe.event_tape.tape[`cancel`trade;1 1;2#1000f];
    .qunit.assertEquals[.qf.mkt.cancel_to_trade_ratio_by[`id xkey tp;0Nn;enlist `sym];.qf.mkt.cancel_to_trade_ratio_by[tp;0Nn;enlist `sym];"ctr_by"];
    .qunit.assertEquals[.qf.mkt.trade_arrival_rate_by[`id xkey tp;0Nn;enlist `sym];.qf.mkt.trade_arrival_rate_by[tp;0Nn;enlist `sym];"arrival_by"]};

.qt.qpipe.event_tape.test_a_group_column_named_bucket_size_shadows_nothing:{[t]
    / the bucketing read the column, not the parameter
    tp:([] time:.qt.qpipe.event_tape.d til 8; sym:8#`A; action:`cancel`trade`trade`cancel`trade`add`trade`cancel; side:8#1; size:8#1f; bucket_size:`a`a`b`b`a`b`a`b);
    r:.qf.mkt.cancel_to_trade_ratio_by[tp;0D00:00:04;enlist `bucket_size];
    .qunit.assertEquals[count r;4;"two time buckets by two groups"];
    .qunit.assertEquals[exec trades from .qf.mkt.trade_arrival_rate_by[tp;0D00:00:04;enlist `bucket_size];1 1 2;"trades per bucket and group"]};
