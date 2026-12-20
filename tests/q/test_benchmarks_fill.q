// test_benchmarks_fill.q - tests for src/execution/benchmarks_fill.q: the pre-trade cost estimate fitted on our own
// fills and the two queue-position benchmarks (#3067, phase 2). Values are worked by hand in the comment above each; the
// shared fixtures are in test_benchmarks.q.

/ Twenty-four fills of EURUSD whose cost against the mid at placement is EXACTLY intercept + spread*spread_bps +
/ impact*impact_bps (0.3, 0.8, 1.5), plus `noise` * sin(i): no random numbers, so both interpreters see the same history.
/ Fill i is placed at second 10 i, where a book of mid 1.1 + 0.0001 (i mod 5) and half-spread 0.00005 (1 + i mod 4) stands,
/ and filled five seconds later at the price that makes its cost what it is. Returns (the fills; the market; the params).
.qt.qf.exec.benchmarks_fill.history:{[noise]
    n:24;
    i:til n;
    mid:1.1+0.0001*i mod 5;
    half:0.00005*1+i mod 4;
    side:n#1 -1;
    size:1e6*1+i mod 7;
    volume:1e8*1+i mod 3;
    spread_bps:1e4*(2f*half)%mid;
    impact_bps:1e4*0.004*sqrt size%volume;
    cost:0.3+(0.8*spread_bps)+1.5*impact_bps;
    cost:cost+noise*sin `float$i;
    price:mid*1f+side*cost%1e4;
    placed:.qt.qf.exec.benchmarks.at 10*i;
    fill_rows:([] time:placed+5000000000; sym:n#`EURUSD; venue:n#`a; price:price; size:size; side:side; level:n#`fill; placed_time:placed; liquidity:n#`passive`aggressive);
    book:([] time:placed; sym:n#`EURUSD; mid:mid; bid:mid-half; ask:mid+half);
    (fill_rows;enlist[`book]!enlist book;`sigma`volume!(0.004;volume))}

/ One fill placed at second 0 and filled at second 30, passive, a buy at 1.1.
.qt.qf.exec.benchmarks_fill.one:{[liquidity]
    update level:`fill, placed_time:.qt.qf.exec.benchmarks.at 0, liquidity:liquidity from .qt.qf.exec.benchmarks.trade[30;1.1;1e6;1]}

.qt.qf.exec.benchmarks_fill.test_the_fit_recovers_the_known_coefficients_of_a_noiseless_history:{[t]
    h:.qt.qf.exec.benchmarks_fill.history[0f];
    f:.qf.exec.bench_pretrade_cost_fit[h 0;h 1;h 2];
    .qt.support.assertApprox[(f`intercept;f`spread;f`impact);0.3 0.8 1.5;1e-6;"the coefficients the history was made from"];
    .qunit.assertEquals[f`nobs;24;"every fill used"];
    .qt.support.assertApprox[(f`rmse;f`r2);0 1f;1e-6;"an exact fit"];
    .qunit.assertEquals[key f;`intercept`spread`impact`nobs`rmse`r2;"the dictionary that is passed as p`params"];
    .qunit.assertEquals[f;.qf.exec.bench_pretrade_cost_fit[h 0;h 1;h 2];"deterministic: the same history, the same dictionary"]};

.qt.qf.exec.benchmarks_fill.test_a_fitted_model_makes_the_residuals_orthogonal_to_the_features_it_was_fitted_on:{[t]
    / with noise the coefficients are not known, but the normal equations are an identity: the residuals sum to zero and
    / are orthogonal to the spread and the impact feature
    h:.qt.qf.exec.benchmarks_fill.history[0.2];
    f:.qf.exec.bench_pretrade_cost_fit[h 0;h 1;h 2];
    fill_rows:h 0;
    features:.qf.exec.bench_cost_features[`pretrade_cost;fill_rows;h 1;.qf.exec.bench_params[`pretrade_cost;fill_rows;h 1;h 2]];
    realised:.qf.exec.bench_cost[fill_rows`side;`float$fill_rows`price;features`mid];
    expected:.qf.exec.bench_pretrade_cost[fill_rows;h 1;(h 2),enlist[`params]!enlist f];
    resid:realised-expected;
    .qt.support.assertApprox[(sum resid;sum resid*features`spread_bps;sum resid*features`impact_bps);0 0 0f;1e-7;"the normal equations"];
    .qunit.assertTrue[(f`r2)<1f;"noise leaves something unexplained"];
    .qt.support.assertApprox[f`rmse;sqrt avg resid*resid;1e-9;"rmse is the root mean square of those residuals"];
    .qt.support.assertApprox[expected;.qf.exec.bench_pretrade_cost[fill_rows;h 1;(h 2),enlist[`params]!enlist `intercept`spread`impact#f];1e-12;"p`params may be the whole fit dictionary or just the three coefficients"]};

.qt.qf.exec.benchmarks_fill.test_the_fit_uses_only_the_fills_it_can_form_features_for:{[t]
    h:.qt.qf.exec.benchmarks_fill.history[0f];
    fill_rows:h 0;
    / a fill with no placement time and one at the market level are left out, not guessed
    mixed:fill_rows,update placed_time:0Np from 1#fill_rows;
    mixed:mixed,update level:`market from 1#fill_rows;
    f:.qf.exec.bench_pretrade_cost_fit[mixed;h 1;`sigma`volume!(0.004;(h 2)[`volume],2#1e8)];
    .qunit.assertEquals[f`nobs;24;"26 rows, 24 usable"];
    .qt.support.assertApprox[(f`intercept;f`spread;f`impact);0.3 0.8 1.5;1e-6;"and the same coefficients"]};

.qt.qf.exec.benchmarks_fill.test_the_fit_refuses_by_name_too_few_fills_or_features_that_do_not_vary:{[t]
    h:.qt.qf.exec.benchmarks_fill.history[0f];
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost_fit[19#h 0;h 1;`sigma`volume!(0.004;19#(h 2)`volume)]};h;"bench_pretrade_cost_fit: needs at least 20 usable fills (a placement time and a book at it), got 19";"fewer than twenty fills"];
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost_fit[h 0;::;h 2]};h;"bench_pretrade_cost_fit: needs at least 20 usable fills*, got 0";"no book at all"];
    / every book alike: the spread feature is a constant and cannot be told from the intercept
    flat:update mid:1.1, bid:1.09995, ask:1.10005 from (h 1)`book;
    .qunit.assertThrows[{[h;flat] .qf.exec.bench_pretrade_cost_fit[h 0;enlist[`book]!enlist flat;h 2]}[h];flat;"bench_pretrade_cost_fit: the features are collinear - the spread or the impact feature does not vary across the fills";"a constant spread"];
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost_fit[h 0;h 1;enlist[`volume]!enlist (h 2)`volume]};h;"bench_pretrade_cost_fit: param sigma must be a positive number (a null is refused)";"sigma is the caller's"]};

.qt.qf.exec.benchmarks_fill.test_the_estimate_is_the_fitted_cost_at_the_spread_and_participation_of_the_fill:{[t]
    / bid 1.0999 ask 1.1001 at placement: spread 0.0002 over mid 1.1 = 1.8181818 bps; sigma 0.004, 1e6 of 1e8: 1e4*0.004*0.1 = 4 bps
    / 0.3 + 0.5*1.8181818 + 1.0*4 = 5.2090909
    book:enlist[`book]!enlist ([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; mid:enlist 1.1; bid:enlist 1.0999; ask:enlist 1.1001);
    fill_rows:.qt.qf.exec.benchmarks_fill.one`passive;
    params:enlist[`params]!enlist `intercept`spread`impact!0.3 0.5 1f;
    p:params,`sigma`volume!(0.004;1e8);
    .qt.support.assertApprox[.qf.exec.bench_pretrade_cost[fill_rows;book;p];enlist 5.209090909;1e-8;"intercept + spread + impact"];
    / the impact is the square root of the share: four times the size, twice the impact feature: 0.3 + 0.9090909 + 8
    big:update size:4e6 from fill_rows;
    .qt.support.assertApprox[.qf.exec.bench_pretrade_cost[big;book;p];enlist 9.209090909;1e-8;"the root of the share, not the share"];
    / the volume read off the tape: 1e8 the session printed before the placement (second 0), the same estimate
    tape:enlist[`trades]!enlist ([] time:.qt.qf.exec.benchmarks.at -2 -1; sym:2#`EURUSD; size:4e7 6e7);
    .qt.support.assertApprox[.qf.exec.bench_pretrade_cost[fill_rows;book,tape;params,enlist[`sigma]!enlist 0.004];enlist 5.209090909;1e-8;"the session's tape volume before the placement"];
    / a side does not change a cost estimate; a sigma per fill does
    sell:update side:-1 from fill_rows;
    .qt.support.assertApprox[.qf.exec.bench_pretrade_cost[sell;book;p];enlist 5.209090909;1e-8;"the estimate is the same for a seller"];
    two:fill_rows,fill_rows;
    .qt.support.assertApprox[.qf.exec.bench_pretrade_cost[two;book;params,`sigma`volume!(0.004 0.008;1e8)];5.209090909 9.209090909;1e-8;"a sigma for each fill"]};

.qt.qf.exec.benchmarks_fill.test_the_estimate_is_null_where_its_inputs_are_absent:{[t]
    book:enlist[`book]!enlist ([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; mid:enlist 1.1; bid:enlist 1.0999; ask:enlist 1.1001);
    fill_rows:.qt.qf.exec.benchmarks_fill.one`passive;
    p:`params`sigma`volume!(`intercept`spread`impact!0.3 0.5 1f;0.004;1e8);
    .qunit.assertTrue[null first .qf.exec.bench_pretrade_cost[update placed_time:0Np from fill_rows;book;p];"no placement time"];
    .qunit.assertTrue[null first .qf.exec.bench_pretrade_cost[update placed_time:.qt.qf.exec.benchmarks.at 100 from fill_rows;book;p];"a placement with no book before it"];
    .qunit.assertTrue[null first .qf.exec.bench_pretrade_cost[fill_rows;::;p];"no book"];
    .qunit.assertTrue[null first .qf.exec.bench_pretrade_cost[fill_rows;book;`params`sigma!(p`params;0.004)];"no volume given and no tape"];
    locked:enlist[`book]!enlist ([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; mid:enlist 1.1; bid:enlist 1.1; ask:enlist 1.1);
    .qt.support.assertApprox[first .qf.exec.bench_pretrade_cost[fill_rows;locked;p];4.3;1e-8;"a locked book is a fresh one with a spread of 0 bps: the intercept and the impact"];
    crossed:enlist[`book]!enlist ([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; mid:enlist 1.1; bid:enlist 1.1002; ask:enlist 1.0998);
    .qunit.assertTrue[null first .qf.exec.bench_pretrade_cost[fill_rows;crossed;p];"a crossed book has no spread to read"];
    .qunit.assertTrue[null first .qf.exec.bench_pretrade_cost[update level:`market from fill_rows;book;p];"a row that is a public print has no placement: the level gate"]};

.qt.qf.exec.benchmarks_fill.test_the_estimate_refuses_to_run_without_a_fit:{[t]
    book:enlist[`book]!enlist ([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; mid:enlist 1.1; bid:enlist 1.0999; ask:enlist 1.1001);
    fill_rows:.qt.qf.exec.benchmarks_fill.one`passive;
    run:{[fill_rows;book;p] .qf.exec.bench_pretrade_cost[fill_rows;book;p]};
    msg:"bench_pretrade_cost: param params is required - the dictionary bench_pretrade_cost_fit returns, fitted on our own fills; a model is never run on defaults";
    .qunit.assertThrows[run[fill_rows;book];`sigma`volume!(0.004;1e8);msg;"no params: a default never stands in for a fit"];
    .qunit.assertThrows[run[fill_rows;book];`params`sigma`volume!(5;0.004;1e8);"bench_pretrade_cost: param params has the wrong type*";"params that is not a dictionary"];
    .qunit.assertThrows[run[fill_rows;book];`params`sigma`volume!(`intercept`spread!0.3 0.5;0.004;1e8);"bench_pretrade_cost: param params lacks impact";"an incomplete fit"];
    .qunit.assertThrows[run[fill_rows;book];`params`sigma`volume!(`intercept`spread`impact!(0.3;0n;1f);0.004;1e8);"bench_pretrade_cost: param params must be finite numbers";"a coefficient that is not a number"];
    .qunit.assertThrows[run[fill_rows;book];`params`sigma`volume!(`intercept`spread`impact!(0.3;0w;1f);0.004;1e8);"bench_pretrade_cost: param params must be finite numbers";"an infinite coefficient"];
    .qunit.assertThrows[run[fill_rows;book];`params`sigma`volume!(`intercept`spread`impact!(0.3;`a;1f);0.004;1e8);"bench_pretrade_cost: param params must be numbers";"a coefficient that is a symbol"];
    .qunit.assertThrows[run[fill_rows;book];enlist[`params]!enlist `intercept`spread`impact!0.3 0.5 1f;"bench_pretrade_cost: param sigma must be a positive number (a null is refused)";"sigma is the caller's too"];
    .qunit.assertThrows[run[update level:`fill from 1#.qt.qf.exec.benchmarks.trade[30;1.1;1e6;1];book];`params`sigma`volume!(`intercept`spread`impact!0.3 0.5 1f;0.004;1e8);"bench_pretrade_cost: t is missing required column(s) placed_time";"a row declared a fill without a placement time column"]};

.qt.qf.exec.benchmarks_fill.test_queue_wait_is_the_time_waited_over_the_time_expected_for_a_passive_fill:{[t]
    / placed at second 0, filled at second 30; expected 20 seconds: 30 / 20 = 1.5 - it waited half as long again
    p:enlist[`expected_wait]!enlist 0D00:00:20;
    .qunit.assertEquals[.qf.exec.bench_queue_wait[.qt.qf.exec.benchmarks_fill.one`passive;::;p];enlist 1.5;"waited longer than expected: above 1"];
    .qunit.assertEquals[.qf.exec.bench_queue_wait[.qt.qf.exec.benchmarks_fill.one`passive;::;enlist[`expected_wait]!enlist 0D00:01];enlist 0.5;"filled in half the expected time: 0.5"];
    / an expected wait for each fill
    two:(.qt.qf.exec.benchmarks_fill.one`passive),.qt.qf.exec.benchmarks_fill.one`passive;
    .qunit.assertEquals[.qf.exec.bench_queue_wait[two;::;enlist[`expected_wait]!enlist 0D00:00:10 0D00:01];3 0.5;"one expectation per fill"];
    .qunit.assertTrue[null last .qf.exec.bench_queue_wait[two;::;enlist[`expected_wait]!enlist 0D00:00:10 0D];"a non-positive expectation leaves its fill null"]};

.qt.qf.exec.benchmarks_fill.test_the_queue_benchmarks_are_null_for_a_fill_that_did_not_rest:{[t]
    p:enlist[`expected_wait]!enlist 0D00:00:20;
    book:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[0 30;1.1 1.0998];
    .qunit.assertTrue[null first .qf.exec.bench_queue_wait[.qt.qf.exec.benchmarks_fill.one`aggressive;::;p];"an aggressive fill did not wait in a queue"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_wait[.qt.qf.exec.benchmarks_fill.one`;::;p];"a fill of unknown liquidity is not known to have rested"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_drift[.qt.qf.exec.benchmarks_fill.one`aggressive;book;::];"nor did it drift in one"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_drift[.qt.qf.exec.benchmarks_fill.one`;book;::];"nor an unflagged one"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_wait[update placed_time:0Np from .qt.qf.exec.benchmarks_fill.one`passive;::;p];"no placement time"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_wait[update placed_time:.qt.qf.exec.benchmarks.at 60 from .qt.qf.exec.benchmarks_fill.one`passive;::;p];"placed after it was filled"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_wait[update level:`market from .qt.qf.exec.benchmarks_fill.one`passive;::;p];"a public print: the level gate"]};

.qt.qf.exec.benchmarks_fill.test_queue_wait_refuses_an_expectation_it_cannot_use:{[t]
    one:.qt.qf.exec.benchmarks_fill.one`passive;
    msg:"bench_queue_wait: param expected_wait must be a positive timespan, an atom or one per fill (a null is refused)";
    .qunit.assertThrows[{[x] .qf.exec.bench_queue_wait[x;::;::]};one;msg;"the expected wait is the caller's model: never defaulted"];
    .qunit.assertThrows[{[x] .qf.exec.bench_queue_wait[x;::;enlist[`expected_wait]!enlist 0D]};one;msg;"zero"];
    .qunit.assertThrows[{[x] .qf.exec.bench_queue_wait[x;::;enlist[`expected_wait]!enlist 20]};one;"bench_queue_wait: param expected_wait has the wrong type*";"a number is not a timespan"];
    .qunit.assertThrows[{[x] .qf.exec.bench_queue_wait[x;::;enlist[`expected_wait]!enlist 0D00:00:10 0D00:00:20]};one;"bench_queue_wait: param expected_wait must be an atom or one per fill (1), got 2";"a vector of the wrong length"];
    .qunit.assertThrows[{[x] .qf.exec.bench_queue_wait[update liquidity:`maker from x;::;enlist[`expected_wait]!enlist 0D00:00:20]};one;"bench_queue_wait: t liquidity must be one of passive, aggressive, got maker";"a liquidity flag outside the vocabulary"];
    .qunit.assertThrows[{[x] .qf.exec.bench_queue_wait[delete liquidity from x;::;enlist[`expected_wait]!enlist 0D00:00:20]};one;"bench_queue_wait: t is missing required column(s) liquidity";"a fill without the flag"]};

.qt.qf.exec.benchmarks_fill.test_queue_drift_is_the_mid_move_against_the_trader_between_placement_and_fill:{[t]
    / a buy placed with the mid at 1.1 and filled with the mid at 1.0998: the market came down to the bid. By
    / bench_cost, 1e4*(1.1-1.0998)/1.0998 = 1.8185 bps against the buyer (a fill bought just before the price fell further)
    book:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[0 30;1.1 1.0998];
    buy:.qt.qf.exec.benchmarks_fill.one`passive;
    .qt.support.assertApprox[.qf.exec.bench_queue_drift[buy;book;::];enlist 1.818512457;1e-6;"the mid fell after a buy rested"];
    / a sell with the mid rising from 1.1 to 1.1002: -1*1e4*(1.1-1.1002)/1.1002 = 1.8178 bps
    up:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[0 30;1.1 1.1002];
    sell:update side:-1 from buy;
    .qt.support.assertApprox[.qf.exec.bench_queue_drift[sell;up;::];enlist 1.817851300;1e-6;"the mid rose after a sell rested"];
    / the market moved the other way: negative, the resting was not adverse
    .qt.support.assertApprox[.qf.exec.bench_queue_drift[buy;up;::];enlist -1.817851300;1e-6;"a buy whose mid rose: the sign flips"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_drift[buy;::;::];"no book"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_drift[buy;enlist[`book]!enlist .qt.qf.exec.benchmarks.book[0;1.1];::];"no fresh book at the fill: 30 seconds past the only one"];
    .qt.support.assertApprox[.qf.exec.bench_queue_drift[buy;book;::];enlist .qf.exec.bench_cost[1;1.1;1.0998];1e-12;"it is bench_cost of the mid at placement against the mid at the fill"]};

.qt.qf.exec.benchmarks_fill.test_the_levels_of_the_fill_benchmarks_and_the_columns_a_market_row_need_not_carry:{[t]
    p:enlist[`expected_wait]!enlist 0D00:00:20;
    rows:update level:`market`fill`parent from .qt.qf.exec.benchmarks.rows[0 30 30;1.1 1.1 1.1;1e6 1e6 1e6;1 1 1];
    full:update placed_time:.qt.qf.exec.benchmarks.at 0, liquidity:`passive from rows;
    .qunit.assertEquals[.qf.exec.bench_judged_at[`queue_wait;full];``fill`fill;"judged at fill for a fill and a parent row; none for a market row"];
    .qunit.assertTrue[null first .qf.exec.bench_queue_wait[full;::;p];"a market row is null"];
    .qunit.assertEquals[1_ .qf.exec.bench_queue_wait[full;::;p];2#1.5;"a fill row and a parent row (a parent's fills are fills) are judged"];
    / a t of public prints needs neither placed_time nor liquidity: the benchmark is null, it does not throw
    prints:.qt.qf.exec.benchmarks.rows[0 30;1.1 1.1;1e6 1e6;1 1];
    .qunit.assertEquals[.qf.exec.bench_queue_wait[prints;::;p];2#0n;"public prints: null"];
    .qunit.assertEquals[.qf.exec.bench_measure[`queue_drift;prints;::;::];2#0n;"through the dispatcher too"];
    / but a row that declares a fill and cannot say when its order was placed is a structural mistake
    .qunit.assertThrows[{[x;p] .qf.exec.bench_queue_wait[update level:`fill from x;::;p]}[prints];p;"bench_queue_wait: t is missing required column(s) placed_time, liquidity";"a declared fill without its columns"]};

.qt.qf.exec.benchmarks_fill.test_the_fit_names_itself_in_every_refusal_not_the_estimate:{[t]
    h:.qt.qf.exec.benchmarks_fill.history[0f];
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost_fit[h 0;h 1;`sigma`volume`nope!(0.004;(h 2)`volume;1)]};h;"bench_pretrade_cost_fit: unknown option(s) nope*";"an unknown param"];
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost_fit[h 0;h 1;`sigma`volume!(`a;(h 2)`volume)]};h;"bench_pretrade_cost_fit: param sigma has the wrong type*";"a param of the wrong type"];
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost_fit[h 0;h 1;`sigma`max_age!(0.004;0D)]};h;"bench_pretrade_cost_fit: param max_age must be a positive timespan";"a bad max_age"];
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost_fit[(enlist `time)#h 0;h 1;h 2]};h;"bench_pretrade_cost_fit: t is missing required column(s)*";"a trade table lacking columns"];
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost_fit[h 0;enlist[`book]!enlist `time`sym xcols (`time`sym#(h 1)`book);h 2]};h;"bench_pretrade_cost_fit: m.book is missing required column(s)*";"a book lacking columns"];
    / the estimate keeps its own name
    .qunit.assertThrows[{[h] .qf.exec.bench_pretrade_cost[h 0;h 1;`sigma`params!(0.004;`a`b!1 2)]};h;"bench_pretrade_cost: param params lacks*";"bench_pretrade_cost"]};

.qt.qf.exec.benchmarks_fill.test_the_estimate_and_its_fit_read_only_the_volume_printed_before_the_placement:{[t]
    / #3200: the pre-trade estimate read the WHOLE session's volume, so a print five hours after the fill changed it.
    / Placed at second 0: the tape before it is 1e8 (two prints at -60 and -1), so 1e6 of 1e8 is 4 bps, 5.2090909 in all;
    / a print at the placement itself and one 5h after the fill are not known at the placement and change nothing.
    book:enlist[`book]!enlist ([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; mid:enlist 1.1; bid:enlist 1.0999; ask:enlist 1.1001);
    fill_rows:.qt.qf.exec.benchmarks_fill.one`passive;
    p:`params`sigma!(`intercept`spread`impact!0.3 0.5 1f;0.004);
    before:([] time:.qt.qf.exec.benchmarks.at -60 -1; sym:2#`EURUSD; size:5e7 5e7);
    later:before,([] time:.qt.qf.exec.benchmarks.at 0 18000; sym:2#`EURUSD; size:1e8 1e10);
    .qt.support.assertApprox[.qf.exec.bench_pretrade_cost[fill_rows;book,enlist[`trades]!enlist before;p];enlist 5.209090909;1e-8;"the volume before the placement"];
    .qt.support.assertApprox[.qf.exec.bench_pretrade_cost[fill_rows;book,enlist[`trades]!enlist later;p];enlist 5.209090909;1e-8;"prints at and after the placement are not known then"];
    / the fit reads the same features: its impact feature is the same with or without the later prints
    q:.qf.exec.bench_params[`pretrade_cost;fill_rows;book;p];
    f_before:.qf.exec.bench_cost_features[`pretrade_cost_fit;fill_rows;book,enlist[`trades]!enlist before;q];
    f_later:.qf.exec.bench_cost_features[`pretrade_cost_fit;fill_rows;book,enlist[`trades]!enlist later;q];
    .qunit.assertEquals[f_later`impact_bps;f_before`impact_bps;"the fit's impact feature is pre-trade too"];
    / nothing printed before the placement in its session: no volume, so no estimate
    .qunit.assertTrue[null first .qf.exec.bench_pretrade_cost[fill_rows;book,enlist[`trades]!enlist ([] time:.qt.qf.exec.benchmarks.at 1 2; sym:2#`EURUSD; size:4e7 6e7);p];"only later prints: no volume known"];
    / the session is the placement's: yesterday's prints are not today's volume
    .qunit.assertTrue[null first .qf.exec.bench_pretrade_cost[fill_rows;book,enlist[`trades]!enlist ([] time:enlist (.qt.qf.exec.benchmarks.at 0)-1D; sym:enlist `EURUSD; size:enlist 1e8);p];"a print of the session before"]};

/ A zero mid at the placement is no mid (mid_at_trade nulls it): the drift is null, not -10000 bps.
.qt.qf.exec.benchmarks_fill.test_queue_drift_with_a_zero_mid_at_placement_is_null:{[t]
    bk:.qt.qf.exec.benchmarks.book[0 2;0 1.1];
    t:update level:`fill, placed_time:.qt.qf.exec.benchmarks.at 0, liquidity:`passive from .qt.qf.exec.benchmarks.trade[2;1.1;1e6;1];
    .qunit.assertEquals[.qf.exec.bench_queue_drift[t;enlist[`book]!enlist bk;::];enlist 0n;"no mid at placement, no drift"]};

/ hunt 1220 execbench #6: an order placed after its fill is a bad row - queue_drift and pretrade_cost null it, as queue_wait does,
/ rather than reading the book after the fill (queue_drift gave -1.818182, pretrade_cost 5.209256)
.qt.qf.exec.benchmarks_fill.test_a_fill_placed_after_it_was_filled_has_no_queue_drift_or_pretrade_cost:{[t]
    tr:([] time:enlist 2026.09.17D10:00:00; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.0999; size:enlist 1e6; side:enlist 1; level:enlist `fill; placed_time:enlist 2026.09.17D10:00:30; liquidity:enlist `passive);
    bk:([] time:2026.09.17D10:00:00 2026.09.17D10:00:30; sym:2#`EURUSD; mid:1.1000 1.0998; bid:1.0999 1.0997; ask:1.1001 1.0999);
    m:enlist[`book]!enlist bk;
    .qunit.assertTrue[all null .qf.exec.bench_queue_drift[tr;m;::];"no queue_drift"];
    .qunit.assertTrue[all null .qf.exec.bench_pretrade_cost[tr;m;`params`sigma`volume!(`intercept`spread`impact!0.3 0.5 1.0;0.004;1e8)];"no pretrade_cost"];
    ok:update time:2026.09.17D10:00:30, placed_time:2026.09.17D10:00:00 from tr;
    .qunit.assertFalse[any null .qf.exec.bench_queue_drift[ok;m;::];"placed before the fill, it has one"]};
