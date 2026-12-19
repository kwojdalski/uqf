/ lob_features_depth.q - the order-book features of depth and imbalance (.qf.mkt, #3125). The contract is
/ lob.q's.
/ .
/ ONE RULE FOR SIZE. Every size here is a usable level's MARGINAL size (lob.q's lob_marginal): its own size
/ on an additive ladder, and on a full-amount ladder how far it raises the largest level before it. Summed
/ over a best-first run of levels that is the sum of the sizes when additive and the largest level when
/ full_amount, so depth never counts one provider's full-amount quote several times, and the imbalances
/ weigh the same sizes the depths add. A level that is absent, or not usable by level_ok, is zero size:
/ never a null, so a shallow book is weighed rather than dropped (microstructure.q's order_book_imbalance
/ already sums an absent level as nothing, and every imbalance here goes through it).

\d .

/ ---- depth ----

/ Private: a per-side quantity per book, summed over both sides for `both`.
/ @param s the sides, from lob_sides
/ @param book_side bid, ask or both
/ @param f a function of one side's ladder, giving a float per book
/ @return a float per book
/ @private
.qf.mkt.lob_on_sides:{[s;book_side;f] $[book_side=`both; (f s`bid)+f s`ask; f s book_side]};

/ Private: depth_size per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_depth_size_series:{[w;q]
    levels:.qf.util.param_whole[`lob;`depth_size;q;`levels;1];
    book_side:.qf.util.param_choice[`lob;`depth_size;q;`book_side;`bid`ask`both];
    .qf.mkt.lob_on_sides[.qf.mkt.lob_sides w;book_side;.qf.mkt.lob_depth_levels[;levels]]};

/ How much stands in the book: the size of the best `levels` usable levels of the
/ side(s), an absent level counting zero - the sum on an additive ladder, the largest
/ level on a full-amount one.
/ @param w the window
/ @param p levels (5), book_side (bid, ask or both, both), agg (twa), start, end, max_age
/ @return one float (size)
/ @throws error when levels is not a whole number of at least 1, book_side not bid, ask or both, or as lob_params
/ @eg .qf.mkt.lob_depth_size[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 7700000f
.qf.mkt.lob_depth_size:{[w;p] .qf.mkt.lob_state[`depth_size;w;p]};

/ Private: depth_within_bps per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_depth_within_bps_series:{[w;q]
    bps:.qf.util.param_positive[`lob;`depth_within_bps;q;`bps];
    book_side:.qf.util.param_choice[`lob;`depth_within_bps;q;`book_side;`bid`ask`both];
    .qf.mkt.lob_on_sides[.qf.mkt.lob_sides w;book_side;.qf.mkt.lob_depth_near[;"f"$w`mid;bps]]};

/ Depth by price distance, comparable across venues whose ladders are spaced
/ differently: the size of the usable levels within `bps` of the mid,
/ 1e4*|p-mid|/mid <= bps. Null for a one-sided book (no mid).
/ @param w the window
/ @param p bps (10), book_side (bid, ask or both, both), agg (twa), start, end, max_age
/ @return one float (size)
/ @throws error when bps is not positive, book_side not bid, ask or both, or as lob_params
/ @eg .qf.mkt.lob_depth_within_bps[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`bps]!enlist 2.5]  -> 4875000f
.qf.mkt.lob_depth_within_bps:{[w;p] .qf.mkt.lob_state[`depth_within_bps;w;p]};

/ Private: levels_quoted per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_levels_quoted_series:{[w;q]
    book_side:.qf.util.param_choice[`lob;`levels_quoted;q;`book_side;`bid`ask`both];
    .qf.mkt.lob_on_sides[.qf.mkt.lob_sides w;book_side;{"f"$x`levels}]};

/ How deep the source quotes: the number of usable levels (level_ok, best first) of
/ the side(s). A ragged or out-of-order side has none.
/ @param w the window
/ @param p book_side (bid, ask or both, both), agg (twa), start, end, max_age
/ @return one float (count)
/ @throws error when book_side is not bid, ask or both, or as lob_params
/ @eg .qf.mkt.lob_levels_quoted[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 4f
.qf.mkt.lob_levels_quoted:{[w;p] .qf.mkt.lob_state[`levels_quoted;w;p]};

/ How often a clip cannot be priced from the book: the share of the time a fresh book
/ was in force in which the side (both: either side) could not fill `size`. A missing
/ side cannot fill. Null when no fresh book was in force.
/ @param w the window
/ @param p size (1e6), book_side (bid, ask or both, both), start, end, max_age
/ @return one float (share)
/ @throws error when size is not positive and finite, book_side not bid, ask or both, or as lob_params
/ @eg .qf.mkt.lob_unfillable_share[.qf.demo.lob_window`full_amount;.qf.demo.lob_span,enlist[`size]!enlist 2e6]  -> 0.4
.qf.mkt.lob_unfillable_share:{[w;p]
    q:.qf.mkt.lob_params[`unfillable_share;w;p];
    size:.qf.mkt.lob_size_param[`unfillable_share;q;`size];
    book_side:.qf.util.param_choice[`lob;`unfillable_share;q;`book_side;`bid`ask`both];
    if[.qf.mkt.lob_thin[`unfillable_share;w;q]; :0n];
    s:.qf.mkt.lob_sides w;
    short:{[size;ladder] "f"$not exec full from .qf.mkt.lob_sweep[ladder;size]}[size];
    / a side with no touch (a withdrawn level 0, which two_sided_coverage and one_sided_share count as missing) cannot fill,
    / whatever the levels behind it hold
    gone:`bid`ask!"f"$(null w`bid;null w`ask);
    miss:$[book_side=`both; (short s`bid)|(short s`ask)|gone[`bid]|gone`ask; (short s book_side)|gone book_side];
    keep:.qf.mkt.lob_in_force[w;q];
    dur:.qf.mkt.lob_durations[w;q];
    .qf.mkt.lob_finish[`unfillable_share;.qf.mkt.lob_agg[`twa;miss where keep;dur where keep]]};

/ Private: the largest size each book of one side deals within a price limit.
/ Additive: VWAP(Q) rises with Q, so the answer lies in the first level whose
/ cumulative VWAP passes the limit L: with C and N the size and notional before that
/ level and p its price, VWAP(Q) = L at Q = (p*C-N)/(p-L); none passes, the whole
/ depth. Full amount: the largest level priced within L, 0 when none is.
/ @param ladder one side, from lob_ladder
/ @param limit the price limit per book (null for none: the book is null)
/ @return a float per book
/ @private
.qf.mkt.lob_size_within:{[ladder;limit]
    rid:ladder`rid;
    p:ladder`p;
    z:ladder`z;
    cum:ladder`cum;
    nt:ladder`notional;
    lim:limit rid;
    buy:`ask=ladder`side;
    passes:$[buy; nt>lim*cum; nt<lim*cum];
    j:.qf.mkt.lob_first_flagged[rid;passes;ladder`n];
    before_size:cum-z;
    before_notional:nt-(z*p);
    solved:((before_size*p)-before_notional)%(p-lim);
    additive:?[null j;ladder`depth;0f|solved j];
    priced_in:$[buy; p<=lim; p>=lim];
    full:0f|"f"$max each (ladder`starts) cut z*priced_in;
    ?[null limit;0n;?[ladder`fa;full;additive]]};

/ Private: size_at_cost per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_size_at_cost_series:{[w;q]
    bps:.qf.util.param_positive[`lob;`size_at_cost;q;`bps];
    direction:.qf.util.param_choice[`lob;`size_at_cost;q;`direction;`buy`sell];
    mid:"f"$w`mid;
    s:.qf.mkt.lob_sides w;
    $[direction=`buy; .qf.mkt.lob_size_within[s`ask;mid*(1f+(bps%1e4))]; .qf.mkt.lob_size_within[s`bid;mid*(1f-(bps%1e4))]]};

/ The size that can be done within a cost budget: the largest Q whose sweep_cost_bps
/ is at most `bps` - solved on the ladder, not searched. 0 when even the touch costs
/ more; the whole depth when all of it is within. Null for a one-sided book.
/ @param w the window
/ @param p bps (2), direction (buy or sell, buy), agg (twa), start, end, max_age
/ @return one float (size)
/ @throws error when bps is not positive, direction not buy or sell, or as lob_params
/ @eg .qf.mkt.lob_size_at_cost[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`bps]!enlist 1.5]  -> 1750000f
.qf.mkt.lob_size_at_cost:{[w;p] .qf.mkt.lob_state[`size_at_cost;w;p]};

/ ---- imbalance ----

/ Private: the imbalance of the best `levels` usable levels per book, by
/ microstructure.q's order_book_imbalance on the clean marginal ladders.
/ @param w the window
/ @param levels how many levels
/ @return a float per book
/ @private
.qf.mkt.lob_imbalance_levels:{[w;levels]
    s:.qf.mkt.lob_sides w;
    .qf.mkt.order_book_imbalance[(.qf.mkt.lob_clean[s`bid;levels]) 1;(.qf.mkt.lob_clean[s`ask;levels]) 1;levels]};

/ Private: order_book_imbalance of one size per side per book.
/ @param bid a float per book
/ @param ask a float per book
/ @return a float per book
/ @private
.qf.mkt.lob_imbalance_of:{[bid;ask] .qf.mkt.order_book_imbalance[enlist each bid;enlist each ask;1]};

/ Private: obi_l1 per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_obi_l1_series:{[w;q] .qf.mkt.lob_imbalance_levels[w;1]}; / noqa: QF016 the series signature every state feature shares

/ The touch-queue pressure: (Vb0-Va0)/(Vb0+Va0) of the best usable level of each side,
/ an absent side counting zero (so a one-sided book is +1 or -1), 0 when neither side
/ has size.
/ @param w the window
/ @param p agg (twa), start, end, max_age
/ @return one float (ratio, -1 to 1)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_obi_l1[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 0.2
.qf.mkt.lob_obi_l1:{[w;p] .qf.mkt.lob_state[`obi_l1;w;p]};

/ Private: obi per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_obi_series:{[w;q] .qf.mkt.lob_imbalance_levels[w;.qf.util.param_whole[`lob;`obi;q;`levels;1]]};

/ The pressure over a deeper book: (sum Vb - sum Va)/(sum Vb + sum Va) over the best
/ `levels` usable levels, absent levels counting zero.
/ @param w the window
/ @param p levels (5), agg (twa), start, end, max_age
/ @return one float (ratio, -1 to 1)
/ @throws error when levels is not a whole number of at least 1, or as lob_params
/ @eg .qf.mkt.lob_obi[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 0.1
.qf.mkt.lob_obi:{[w;p] .qf.mkt.lob_state[`obi;w;p]};

/ Private: obi_decay per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_obi_decay_series:{[w;q]
    levels:.qf.util.param_whole[`lob;`obi_decay;q;`levels;1];
    decay:.qf.util.param_at_least[`lob;`obi_decay;q;`decay;0];
    weighed:{[levels;decay;ladder]
        at:.qf.mkt.lob_rank ladder;
        .qf.mkt.lob_by_book[ladder;(.qf.mkt.lob_marginal ladder)*(at<levels)*exp neg decay*at]}[levels;decay];
    s:.qf.mkt.lob_sides w;
    .qf.mkt.lob_imbalance_of[weighed s`bid;weighed s`ask]};

/ An imbalance that weighs near levels more: sum e^(-decay*i)(Vb_i-Va_i) / sum
/ e^(-decay*i)(Vb_i+Va_i) over the best `levels` usable levels, i = 0 at the touch.
/ @param w the window
/ @param p levels (10), decay (0.5, at least 0), agg (twa), start, end, max_age
/ @return one float (ratio, -1 to 1)
/ @throws error when levels is not a whole number of at least 1, decay is below 0, or as lob_params
/ @eg .qf.mkt.lob_obi_decay[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`decay]!enlist log 2]  -> 0.12
.qf.mkt.lob_obi_decay:{[w;p] .qf.mkt.lob_state[`obi_decay;w;p]};

/ Private: obi_within_bps per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_obi_within_bps_series:{[w;q]
    bps:.qf.util.param_positive[`lob;`obi_within_bps;q;`bps];
    s:.qf.mkt.lob_sides w;
    mid:"f"$w`mid;
    .qf.mkt.lob_imbalance_of[.qf.mkt.lob_depth_near[s`bid;mid;bps];.qf.mkt.lob_depth_near[s`ask;mid;bps]]};

/ A venue-comparable imbalance: the imbalance of the depth within `bps` of the mid
/ (depth_within_bps of each side). Null for a one-sided book.
/ @param w the window
/ @param p bps (10), agg (twa), start, end, max_age
/ @return one float (ratio, -1 to 1)
/ @throws error when bps is not positive, or as lob_params
/ @eg .qf.mkt.lob_obi_within_bps[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`bps]!enlist 2.5]  -> 0.04166667
.qf.mkt.lob_obi_within_bps:{[w;p] .qf.mkt.lob_state[`obi_within_bps;w;p]};

/ ---- the registry rows ----

.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`depth_size;`state;`time`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`levels`book_side!(5;`both);1;0.5;`size);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`depth_within_bps;`state;`time`mid`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`bps`book_side!(10f;`both);1;0.5;`size);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`levels_quoted;`state;`time`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;enlist[`book_side]!enlist `both;1;0.5;`count);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`unfillable_share;`window;`time`bid`ask`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`size`book_side!(1e6;`both);1;0f;`share);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`size_at_cost;`state;`time`mid`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`bps`direction!(2f;`buy);1;0.5;`size);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`obi_l1;`state;`time`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;()!();1;0.5;`ratio);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`obi;`state;`time`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;enlist[`levels]!enlist 5;1;0.5;`ratio);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`obi_decay;`state;`time`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`levels`decay!(10;0.5);1;0.5;`ratio);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`obi_within_bps;`state;`time`mid`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;enlist[`bps]!enlist 10f;1;0.5;`ratio);

\d .
