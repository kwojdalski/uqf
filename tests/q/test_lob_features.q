/ test_lob_features.q - the lob_ feature family's API in src/market_data/lob.q: the registry, the
/ dispatcher, the window (lob_book), the time weights (lob_durations), the reductions (lob_agg), cover and
/ thinness, and computing a state feature once and reducing it per window (#3125). The features' own values
/ are in test_lob_features_price.q, _depth.q, _flow.q and _quality.q.
/ .
/ The shared window is .qf.demo.lob_window (src/examples/example_defaults.q), over .qf.demo.lob_span,
/ 10:00:00 to 10:00:10, max_age 5s:
/ .
/   B0 09:59:58  bid 99.99 1m, 99.98 2m, 99.97 3m   ask 100.01 1m, 100.02 2m, 100.03 3m  in force 3s
/   B1 10:00:03  bid 99.98 2m, 99.97 2m             ask 100.02 1m, 100.04 4m             in force 3s
/   B2 10:00:06  bid 99.99 1m                       ask none (one-sided)                 in force 2s
/   B3 10:00:08  bid 99.96 1m, 99.95 1m             ask 99.96 3m, 99.97 1m (locked)      in force 2s

.qt.qf.mkt.lob_features.tol:1e-9

/ The demo window of one ladder kind.
.qt.qf.mkt.lob_features.w:{[kind] .qf.demo.lob_window kind}

/ The demo span with extra params laid over it.
.qt.qf.mkt.lob_features.p:{[extra] .qf.demo.lob_span,extra}

/ Books of one level a side, as the plant holds them: times, bids, asks (a null price is an absent side), each 1m.
.qt.qf.mkt.lob_features.books:{[times;bids;asks]
    n:count times;
    side:{[px] {$[null x; `float$(); enlist x]} each "f"$px};
    sizes:{[px] {$[null x; `float$(); enlist 1e6]} each "f"$px};
    ([] source_time:times; bid_prices:side bids; bid_sizes:sizes bids; ask_prices:side asks; ask_sizes:sizes asks; ladder:n#`additive)}

/ ---- the registry ----

.qt.qf.mkt.lob_features.test_the_registry_holds_the_thirty_features_of_the_issue:{[t]
    want:`spread_bps`sweep_spread_bps`sweep_cost_bps`microprice_offset_bps`mid_last`mid_return_bps,
        `depth_size`depth_within_bps`levels_quoted`unfillable_share`size_at_cost,
        `obi_l1`obi`obi_decay`obi_within_bps,
        `slope_bps`slope_asymmetry`book_lambda`impact_convexity,
        `ofi_sum`ofi_norm`ofi_beta`top_change_rate`top_lifetime_s,
        `crossed_share`locked_share`one_sided_share`two_sided_coverage`stale_share`max_gap_s;
    .qunit.assertEquals[count want;30;"the issue names thirty"];
    .qunit.assertEquals[asc (key .qf.mkt.lob_measures)`name;asc want;"exactly those are registered"];
    .qunit.assertEquals[cols .qf.mkt.lob_measures;`name`kind`needs`defaults`agg`aggs`min_obs`min_cover`unit`fn`series;"the declared columns"]};

.qt.qf.mkt.lob_features.test_a_window_cut_to_a_rows_declared_needs_is_enough_for_unfillable_share_and_sweep_cost_bps:{[t]
    w:.qf.demo.lob_window`additive;
    {[w;name]
        narrow:((cols w) except .qf.mkt.lob_measures[name]`needs) _ w;
        .qunit.assertEquals[.qf.mkt.lob_measure[name;narrow;.qf.demo.lob_span];.qf.mkt.lob_measure[name;w;.qf.demo.lob_span];string[name]," reads only what it declares"]}[w] each `unfillable_share`sweep_cost_bps};

.qt.qf.mkt.lob_features.test_every_registry_row_is_consistent_with_a_unit_and_a_default_agg:{[t]
    names:(key .qf.mkt.lob_measures)`name;
    problems:names!.qf.mkt.lob_problems each names;
    .qunit.assertEquals[where 0<count each problems;`symbol$();"no row has a missing function, a need, unit or kind outside the vocabulary, or a bad agg"];
    reg:0!.qf.mkt.lob_measures;
    .qunit.assertTrue[all (reg`unit) in .qf.mkt.lob_units;"every row has an allowed unit"];
    state:`state=reg`kind;
    .qunit.assertTrue[all (reg[`agg] where state) in .qf.mkt.lob_aggs;"every state feature has a default agg"];
    .qunit.assertTrue[all `none=reg[`agg] where not state;"a flow or window feature's agg is none"];
    .qunit.assertEquals[reg`fn;`$".qf.mkt.lob_",/:string names;"the fn of a feature is .qf.mkt.lob_<name>"];
    .qunit.assertTrue[all {all `start`end`max_age in key x} each reg`defaults;"every feature takes the window's params"];
    .qunit.assertEquals[(exec defaults from reg where kind=`state)[;`agg];exec agg from reg where kind=`state;"a state feature's agg param defaults to its row's agg"]};

/ Every registered feature has a hand-computed test, named test_<feature>__<what it shows>, in a lob_features suite.
.qt.qf.mkt.lob_features.test_every_registered_feature_has_its_own_test:{[t]
    names:(key .qf.mkt.lob_measures)`name;
    ks:key `.qt.qf.mkt;
    suites:ks where (string ks) like "lob_features*";
    tests:raze {string key `$".qt.qf.mkt.",string x} each suites;
    untested:names where {[tests;n] not any tests like "test_",string[n],"__*"}[tests] each names;
    .qunit.assertEquals[untested;`symbol$();"a feature with no test_<feature>__ test"]};

.qt.qf.mkt.lob_features.test_register_refuses_a_malformed_row_by_its_field:{[t]
    spec:`name`kind`needs`defaults`min_obs`min_cover`unit!(`probe;`state;enlist `time;()!();1;0.5;`bps);
    .qunit.assertThrows[.qf.mkt.lob_register;`name`kind!(`probe;`state);"lob_register: spec lacks needs, defaults, min_obs, min_cover, unit";"a missing field"];
    .qunit.assertThrows[.qf.mkt.lob_register;@[spec;`kind;:;`estimator];"lob_register: probe: kind must be one of state, flow, window";"a kind outside the vocabulary"];
    .qunit.assertThrows[.qf.mkt.lob_register;@[spec;`unit;:;`vol];"lob_register: probe: unit must be one of *";"a unit outside the vocabulary"];
    .qunit.assertThrows[.qf.mkt.lob_register;@[spec;`needs;:;`time`price];"lob_register: probe: needs outside the vocabulary: price";"a column outside the vocabulary"];
    .qunit.assertThrows[.qf.mkt.lob_register;@[spec;`min_cover;:;1.5];"lob_register: probe: min_cover must be a float from 0 to 1";"a cover above 1"];
    .qunit.assertThrows[.qf.mkt.lob_register;spec,enlist[`agg]!enlist `median;"lob_register: probe: agg must be one of its aggs";"an agg it does not allow"];
    .qunit.assertThrows[.qf.mkt.lob_register;(@[spec;`kind;:;`window]),enlist[`agg]!enlist `twa;"lob_register: probe: only a state feature has an agg, aggs or series";"a window feature with an agg"];
    .qunit.assertEquals[`probe in (key .qf.mkt.lob_measures)`name;0b;"nothing refused was registered"]};

.qt.qf.mkt.lob_features.test_the_dispatcher_refuses_an_unknown_feature_and_agrees_with_a_direct_call:{[t]
    .qunit.assertThrows[{.qf.mkt.lob_measure[`nope;x;::]};.qt.qf.mkt.lob_features.w`additive;"lob_measure: unknown feature `nope - registered: *";"an unknown name"];
    names:(key .qf.mkt.lob_measures)`name;
    w:.qt.qf.mkt.lob_features.w`additive;
    via:{[w;n] .qf.mkt.lob_measure[n;w;.qf.demo.lob_span]}[w] each names;
    direct:{[w;n] value[(.qf.mkt.lob_measures n)`fn][w;.qf.demo.lob_span]}[w] each names;
    .qunit.assertEquals[distinct type each via;enlist -9h;"one float atom each"];
    .qunit.assertEquals[via;direct;"the dispatcher and a direct call agree"]};

/ ---- the params ----

.qt.qf.mkt.lob_features.test_params_refuse_a_bad_window_or_param_whatever_the_window:{[t]
    w:.qt.qf.mkt.lob_features.w`additive;
    .qunit.assertThrows[{.qf.mkt.lob_spread_bps[x;::]};delete bid from w;"lob_spread_bps: w is missing required column(s) bid";"a missing column"];
    .qunit.assertThrows[{.qf.mkt.lob_spread_bps[x;::]};reverse w;"lob_spread_bps: w must be ordered by time";"an unordered window"];
    .qunit.assertThrows[{.qf.mkt.lob_spread_bps[x;enlist[`levels]!enlist 3]};w;"lob_spread_bps: unknown option(s) levels - known: *";"an unknown param"];
    .qunit.assertThrows[{.qf.mkt.lob_spread_bps[x;enlist[`max_age]!enlist 5]};w;"lob_spread_bps: param max_age has the wrong type - it must have the type of its default";"a param of the wrong type"];
    .qunit.assertThrows[{.qf.mkt.lob_spread_bps[x;enlist[`max_age]!enlist 0D]};0#w;"lob_spread_bps: param max_age must be a positive timespan";"a bad max_age on an empty window"];
    .qunit.assertThrows[{.qf.mkt.lob_spread_bps[x;`start`end!2026.09.17D10:00:10 2026.09.17D10:00:00]};w;"lob_spread_bps: param end must not be before start";"bounds the wrong way round"];
    .qunit.assertTrue[null .qf.mkt.lob_spread_bps[0#w;::];"an empty window is null, not an error"]};

.qt.qf.mkt.lob_features.test_null_bounds_are_the_windows_first_and_last_time:{[t]
    w:.qt.qf.mkt.lob_features.w`additive;
    q:.qf.mkt.lob_params[`spread_bps;w;::];
    .qunit.assertEquals[(q`start;q`end);(first w`time;last w`time);"start and end from the window"];
    .qunit.assertEquals[q`max_age;.qf.mkt.reference_max_age;"max_age is the reference age"]};

/ ---- the window ----

.qt.qf.mkt.lob_features.test_lob_book_puts_the_opening_book_first_and_carries_the_ladder:{[t]
    / books at 09:59:00, 09:59:58, 10:00:03, 10:00:12 for the window (10:00:00, 10:00:10]: 09:59:58 opens it,
    / 10:00:03 is inside, 09:59:00 is superseded and 10:00:12 is after the end
    x:.qt.qf.mkt.lob_features.books[2026.09.17D10:00:12 2026.09.17D09:59:00 2026.09.17D10:00:03 2026.09.17D09:59:58;99.9 99.8 99.7 99.6;100.1 100.2 100.3 100.4];
    x:update ladder:`full_amount`additive`additive`full_amount from x;
    w:.qf.mkt.lob_book[x;`source_time;2026.09.17D10:00:00;2026.09.17D10:00:10];
    .qunit.assertEquals[w`time;2026.09.17D09:59:58 2026.09.17D10:00:03;"the opening book, then the book inside"];
    .qunit.assertEquals[w`ladder;`full_amount`additive;"each book's own ladder kind"];
    .qunit.assertEquals[w`mid;100 100f;"the touch by top_sides"];
    .qunit.assertEquals[cols w;.qf.mkt.lob_columns;"exactly the vocabulary"];
    .qunit.assertEquals[count .qf.mkt.lob_book[x;`source_time;0Np;0Np];4;"null bounds keep every book"];
    .qunit.assertThrows[{.qf.mkt.lob_book[x;`source_time;2026.09.17D10:00:00;2026.09.17D10:00:10]};delete ladder from x;"lob_book: x is missing required column(s) ladder";"no ladder kind"];
    .qunit.assertThrows[{.qf.mkt.lob_book[x;`source_time;2026.09.17D10:00:10;2026.09.17D10:00:00]};x;"lob_book: end must not be before start";"bounds the wrong way round"];
    .qunit.assertThrows[{.qf.mkt.lob_book[x;`source_time;2026.09.17;2026.09.18]};x;"lob_book: start and end must be timestamps, null for none";"dates for bounds"]};

/ ---- time ----

.qt.qf.mkt.lob_features.test_durations_run_from_start_to_end_and_stop_at_max_age:{[t]
    w:.qt.qf.mkt.lob_features.w`additive;
    / 09:59:58 counts from 10:00:00 to 10:00:03; the last book counts to the window's end, not its own time
    .qunit.assertEquals[.qf.mkt.lob_durations[w;.qt.qf.mkt.lob_features.p enlist[`max_age]!enlist 0D00:00:05];3 3 2 2f;"3, 3, 2 and 2 seconds"];
    / max_age 2s: 09:59:58 is stale from 10:00:00 (0s), 10:00:03 fresh to 10:00:05 (2s), the others 2s
    .qunit.assertEquals[.qf.mkt.lob_durations[w;.qt.qf.mkt.lob_features.p enlist[`max_age]!enlist 0D00:00:02];0 2 2 2f;"capped at max_age"];
    / a shorter window from 10:00:05: B0 is wholly before it (0), B1 opens it (10:00:05 to 10:00:06)
    .qunit.assertEquals[.qf.mkt.lob_durations[w;`start`end`max_age!(2026.09.17D10:00:05;2026.09.17D10:00:10;0D00:00:05)];0 1 2 2f;"bounded by the window's own start"];
    .qunit.assertEquals[.qf.mkt.lob_in_force[w;`start`end!(2026.09.17D10:00:05;2026.09.17D10:00:10)];0111b;"B1 opens the shorter window"]};

.qt.qf.mkt.lob_features.test_agg_weighs_time_or_books_as_named:{[t]
    x:2 4 0n 0;
    dur:3 3 2 2f;
    / twa (2*3+4*3+0*2)/8, the null's time left out; mean (2+4+0)/3; p95 the nearest rank, ceiling(0.95*3) = 3rd of 0 2 4
    .qunit.assertEquals[.qf.mkt.lob_agg[;x;dur] each .qf.mkt.lob_aggs;2.25 0 2 0 4 4;"twa last mean min max p95"];
    .qunit.assertEquals[.qf.mkt.lob_agg[`mean;2 4 6f;1 0 1f];4f;"a book of no duration is left out"];
    .qunit.assertTrue[null .qf.mkt.lob_agg[`twa;0n 0n;1 1f];"no value, no number"];
    .qunit.assertThrows[{.qf.mkt.lob_agg[`median;x;x]};1 2f;"lob_agg: agg must be one of twa, last, mean, min, max, p95";"an unknown agg"];
    .qunit.assertThrows[{.qf.mkt.lob_agg[`twa;x;1#x]};1 2f;"lob_agg: x and dur must hold one value per book";"misaligned"]};

/ ---- support ----

.qt.qf.mkt.lob_features.test_a_state_feature_is_null_below_its_cover_not_below_a_row_count:{[t]
    / one book at 10:00:00 standing ten seconds, max_age 1m: full cover from a single row
    one:.qf.mkt.lob_book[.qt.qf.mkt.lob_features.books[enlist 2026.09.17D10:00:00;enlist 99.99;enlist 100.01];`source_time;0Np;0Np];
    p:`start`end`max_age!(2026.09.17D10:00:00;2026.09.17D10:00:10;0D00:01);
    .qunit.assertEquals[.qf.mkt.lob_cover[one;p];1f;"one book, full cover"];
    .qt.support.assertApprox[.qf.mkt.lob_spread_bps[one;p];2f;.qt.qf.mkt.lob_features.tol;"a value from one row"];
    / two-sided 10:00:00-10:00:04, one-sided after: cover 0.4, below the 0.5 a state feature needs
    thin:.qf.mkt.lob_book[.qt.qf.mkt.lob_features.books[2026.09.17D10:00:00 2026.09.17D10:00:04;99.99 99.99;100.01 0n];`source_time;0Np;0Np];
    .qunit.assertEquals[.qf.mkt.lob_cover[thin;p];0.4;"two-sided for 4s of 10"];
    .qunit.assertTrue[null .qf.mkt.lob_spread_bps[thin;p];"below min_cover the feature is null"];
    .qunit.assertEquals[.qf.mkt.lob_one_sided_share[thin;p];0.6;"a quality feature still reports it"]};

/ ---- computed once, reduced per window ----

.qt.qf.mkt.lob_features.test_a_series_over_the_longest_window_reduces_to_each_shorter_window:{[t]
    w:.qt.qf.mkt.lob_features.w`additive;
    v:.qf.mkt.lob_series[`spread_bps;w;::];
    .qt.support.assertApprox[v;2 4 0n 0;.qt.qf.mkt.lob_features.tol;"spread per book: 2, 4, one-sided, locked"];
    short:`start`end!2026.09.17D10:00:05 2026.09.17D10:00:10;
    / from 10:00:05: B1 1s at 4, B2 one-sided, B3 2s at 0: (4*1+0*2)/3
    .qt.support.assertApprox[.qf.mkt.lob_reduce[`spread_bps;w;v;short];4%3;.qt.qf.mkt.lob_features.tol;"the shorter window's twa"];
    afresh:.qf.mkt.lob_book[w;`time;short`start;short`end];
    .qunit.assertEquals[.qf.mkt.lob_reduce[`spread_bps;w;v;short];.qf.mkt.lob_spread_bps[afresh;short];"the same as computing the shorter window afresh"];
    .qunit.assertEquals[.qf.mkt.lob_ofi_sum[w;short];.qf.mkt.lob_ofi_sum[afresh;short];"a flow feature slices by its bounds too"];
    .qunit.assertThrows[{.qf.mkt.lob_series[`ofi_sum;x;::]};w;"lob_series: ofi_sum is a flow feature - only a state feature has a value per book";"no series for a flow feature"];
    .qunit.assertThrows[{.qf.mkt.lob_reduce[`spread_bps;x;1 2f;::]};w;"lob_reduce: spread_bps: v must hold one value per book of w";"values of another window"]};

/ ---- the shared per-book blocks ----

.qt.qf.mkt.lob_features.test_marginal_sizes_make_a_full_amount_ladder_additive:{[t]
    / sizes 1 3 2: additive adds each; full amount: 1, then 3 raises the largest by 2, then 2 adds nothing
    ladder:.qf.mkt.lob_ladder[`ask;2#enlist 1.1 1.2 1.3;2#enlist 1 3 2f;`additive`full_amount];
    .qunit.assertEquals[.qf.mkt.lob_marginal ladder;1 3 2 1 2 0f;"marginal sizes"];
    .qunit.assertEquals[.qf.mkt.lob_by_book[ladder;.qf.mkt.lob_marginal ladder];ladder`depth;"summed, the ladder's own depth: 6 and 3"];
    .qunit.assertEquals[.qf.mkt.lob_rank ladder;0 1 2 0 1 2;"each level's index in its book"]};
