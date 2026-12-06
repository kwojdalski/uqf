/ lob_features_flow.q - the order-book features of order flow and quote activity (.qf.mkt, #3125). The
/ contract is lob.q's.
/ .
/ A TRANSITION is a book that arrives inside the window, (start, end], compared with the book before it -
/ for the first, the window's opening book. A window whose first book has no predecessor counts one
/ transition fewer, never a guess. Order flow is microstructure.q's Cont-Kukanov-Stoikov OFI
/ (ofi_multilevel) on the clean ladders (lob.q's lob_clean): every unusable level gone, a full-amount
/ ladder's sizes made marginal, and an absent level read as zero size by side_transition.
/ .
/ Rates and lifetimes measure the source's snapshot cadence and conflation as much as the market, so
/ they compare a venue with itself over time more safely than one venue with another.

\d .

/ Private: the OFI of every book of the window over its best `levels` levels, null
/ for the first book.
/ @param w the window
/ @param levels how many levels
/ @return a float per book
/ @private
.qf.mkt.lob_ofi:{[w;levels] .qf.mkt.ofi_multilevel[.qf.mkt.lob_quotes[w;levels];`lob;levels]};

/ Private: the window's OFI summed over its transitions.
/ @param w the window
/ @param q merged params with start and end
/ @param levels how many levels
/ @return a float
/ @private
.qf.mkt.lob_ofi_total:{[w;q;levels] "f"$sum (.qf.mkt.lob_ofi[w;levels]) .qf.mkt.lob_transitions[w;q]};

/ Net order pressure over the window: the sum of the Cont-Kukanov-Stoikov order flow
/ imbalance of its transitions over the best `levels` levels (per side: the new size
/ when the price improved, the size change when it held, minus the old size when it
/ worsened; bid minus ask). 0 when no book arrived.
/ @param w the window
/ @param p levels (1), start, end, max_age
/ @return one float (size, signed)
/ @throws error when levels is not a whole number of at least 1, or as lob_params
/ @eg .qf.mkt.lob_ofi_sum[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> -2000000f
.qf.mkt.lob_ofi_sum:{[w;p]
    q:.qf.mkt.lob_params[`ofi_sum;w;p];
    levels:.qf.util.param_whole[`lob;`ofi_sum;q;`levels;1];
    if[.qf.mkt.lob_thin[`ofi_sum;w;q]; :0n];
    .qf.mkt.lob_finish[`ofi_sum;.qf.mkt.lob_ofi_total[w;q;levels]]};

/ Order flow comparable across instruments and venues: ofi_sum over the time-weighted
/ depth of the same levels, both sides (depth_size). Null when that depth is zero.
/ @param w the window
/ @param p levels (1), start, end, max_age
/ @return one float (ratio)
/ @throws error when levels is not a whole number of at least 1, or as lob_params
/ @eg .qf.mkt.lob_ofi_norm[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> -0.8
.qf.mkt.lob_ofi_norm:{[w;p]
    q:.qf.mkt.lob_params[`ofi_norm;w;p];
    levels:.qf.util.param_whole[`lob;`ofi_norm;q;`levels;1];
    if[.qf.mkt.lob_thin[`ofi_norm;w;q]; :0n];
    s:.qf.mkt.lob_sides w;
    depth:(.qf.mkt.lob_depth_levels[s`bid;levels])+.qf.mkt.lob_depth_levels[s`ask;levels];
    keep:.qf.mkt.lob_in_force[w;q];
    mean_depth:.qf.mkt.lob_agg[`twa;depth where keep;(.qf.mkt.lob_durations[w;q]) where keep];
    .qf.mkt.lob_finish[`ofi_norm;$[mean_depth>0f; (.qf.mkt.lob_ofi_total[w;q;levels])%mean_depth; 0n]]};

/ The price's sensitivity to flow: the OLS slope of the mid's move (1e4*(m1-m0)/m0)
/ on the OFI summed over each interval of `step` from start (the mids as-of the
/ grid, vol_grid_span's). An interval whose either end has no mid is left out. Null
/ with fewer than two intervals or no variation in their OFI.
/ @param w the window
/ @param p levels (1), step (1s), start, end, max_age
/ @return one float (bps per unit size)
/ @throws error when levels is not a whole number of at least 1, step not a positive timespan, or as lob_params
/ @eg .qf.mkt.lob_ofi_beta[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`step]!enlist 0D00:00:05]  -> 2e-06
.qf.mkt.lob_ofi_beta:{[w;p]
    q:.qf.mkt.lob_params[`ofi_beta;w;p];
    levels:.qf.util.param_whole[`lob;`ofi_beta;q;`levels;1];
    step:.qf.util.param_span[`lob;`ofi_beta;q;`step];
    if[.qf.mkt.lob_thin[`ofi_beta;w;q]; :0n];
    g:.qf.mkt.vol_grid_span[w;q`start;q`end;step];
    intervals:(count g)-1;
    if[intervals<2; :0n];
    i:.qf.mkt.lob_transitions[w;q];
    k:((g`time) binr (w`time) i)-1;
    ofi:(.qf.mkt.lob_ofi[w;levels]) i;
    inside:(k>=0) and k<intervals;
    x:@[intervals#0f;k where inside;+;ofi where inside];
    m:g`mid;
    m0:(neg 1)_m;
    y:1e4*((1_m)-m0)%m0;
    ok:not null y;
    x:x where ok;
    y:y where ok;
    / is_flat, not var x=0: a constant flow's variance is float noise, of a size that differs by interpreter (#3265)
    if[(2>count x) or .qf.math.is_flat x; :0n];
    .qf.mkt.lob_finish[`ofi_beta;(cov[x;y])%var x]};

/ Activity at the touch: the transitions that changed the best bid or ask price or
/ size, per second of the window.
/ @param w the window
/ @param p start, end, max_age
/ @return one float (rate_per_s)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_top_change_rate[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 0.3
.qf.mkt.lob_top_change_rate:{[w;p]
    q:.qf.mkt.lob_params[`top_change_rate;w;p];
    if[.qf.mkt.lob_thin[`top_change_rate;w;q]; :0n];
    len:.qf.mkt.lob_length q;
    if[not len>0f; :0n];
    moved:{[x] x<>prev x};
    changed:(moved "f"$w`bid)|(moved "f"$w`ask)|(moved "f"$w`bid_size)|moved "f"$w`ask_size;
    .qf.mkt.lob_finish[`top_change_rate;(sum changed .qf.mkt.lob_transitions[w;q])%len]};

/ How long a best price stands: the median (or mean) time between consecutive changes
/ of each side's best price within the window, both sides pooled - only whole
/ lifetimes, from one change to the next. A side appearing or vanishing is a change.
/ Null with no whole lifetime.
/ @param w the window
/ @param p stat (median or mean, median), start, end, max_age
/ @return one float (seconds)
/ @throws error when stat is not median or mean, or as lob_params
/ @eg .qf.mkt.lob_top_lifetime_s[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 2.5
.qf.mkt.lob_top_lifetime_s:{[w;p]
    q:.qf.mkt.lob_params[`top_lifetime_s;w;p];
    stat:.qf.util.param_choice[`lob;`top_lifetime_s;q;`stat;`median`mean];
    if[.qf.mkt.lob_thin[`top_lifetime_s;w;q]; :0n];
    i:.qf.mkt.lob_transitions[w;q];
    t:w`time;
    lives:{[t;i;px]
        at:t i where (px i)<>px i-1;
        1e-9*"f"$((1_at)-(neg 1)_at)}[t;i];
    v:(lives "f"$w`bid),lives "f"$w`ask;
    if[0=count v; :0n];
    .qf.mkt.lob_finish[`top_lifetime_s;$[stat=`median; med v; avg v]]};

/ ---- the registry rows ----

.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`ofi_sum;`flow;`time`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;enlist[`levels]!enlist 1;1;0.5;`size);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`ofi_norm;`flow;`time`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;enlist[`levels]!enlist 1;1;0.5;`ratio);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`ofi_beta;`flow;`time`mid`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`levels`step!(1;0D00:00:01);2;0.5;`bps_per_size);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`top_change_rate;`flow;`time`bid`ask`bid_size`ask_size;()!();1;0.5;`rate_per_s);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`top_lifetime_s;`window;`time`bid`ask;enlist[`stat]!enlist `median;1;0f;`seconds);

\d .
