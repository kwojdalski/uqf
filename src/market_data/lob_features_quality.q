/ lob_features_quality.q - the order-book features of book quality (.qf.mkt, #3125). The contract is
/ lob.q's.
/ .
/ SHARES OF THE WINDOW. Every share here is of [start, end], each book weighing its time in force
/ (lob.q's lob_durations), so they partition the window: crossed, locked, one-sided and the rest of the
/ fresh time, the stale time, and the time before the first book. A quality feature is never nulled for
/ thin cover - a window that is mostly one-sided or stale is exactly what they report - only for a window
/ with no length or no bounds.

\d .

/ Private: the share of the window a flag per book holds for, each book weighing
/ its fresh time in force.
/ @param w the window
/ @param q merged params
/ @param flag a boolean per book
/ @return a float, null for a window of no length
/ @private
.qf.mkt.lob_share:{[w;q;flag]
    len:.qf.mkt.lob_length q;
    if[not len>0f; :0n];
    (sum (.qf.mkt.lob_durations[w;q]) where flag)%len};

/ Private: the front of every quality feature: the params, then null for a thin window.
/ @param name the feature
/ @param w the window
/ @param p the params
/ @return the merged params, or (::) when the feature is null
/ @private
.qf.mkt.lob_quality_params:{[name;w;p]
    q:.qf.mkt.lob_params[name;w;p];
    $[.qf.mkt.lob_thin[name;w;q]; (::); q]};

/ The share of the window the book in force is crossed: its best bid strictly above
/ its best ask (book.q's crossed_top; a locked book is not crossed). A data error or a
/ broken feed.
/ @param w the window
/ @param p start, end, max_age
/ @return one float (share)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_crossed_share[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 0f
.qf.mkt.lob_crossed_share:{[w;p]
    q:.qf.mkt.lob_quality_params[`crossed_share;w;p];
    if[(::)~q; :0n];
    .qf.mkt.lob_finish[`crossed_share;.qf.mkt.lob_share[w;q;.qf.mkt.crossed_top w]]};

/ The share of the window the book in force is locked: both best levels usable and at
/ one price. Legitimate but telling.
/ @param w the window
/ @param p start, end, max_age
/ @return one float (share)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_locked_share[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 0.2
.qf.mkt.lob_locked_share:{[w;p]
    q:.qf.mkt.lob_quality_params[`locked_share;w;p];
    if[(::)~q; :0n];
    bid:"f"$w`bid;
    ask:"f"$w`ask;
    .qf.mkt.lob_finish[`locked_share;.qf.mkt.lob_share[w;q;(not null bid) and (not null ask) and bid=ask]]};

/ The share of the window the book in force has no usable level on a side: book_side
/ bid or ask names the missing side, either counts a book missing one or both.
/ @param w the window
/ @param p book_side (bid, ask or either, either), start, end, max_age
/ @return one float (share)
/ @throws error when book_side is not bid, ask or either, or as lob_params
/ @eg .qf.mkt.lob_one_sided_share[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 0.2
.qf.mkt.lob_one_sided_share:{[w;p]
    q:.qf.mkt.lob_params[`one_sided_share;w;p];
    book_side:.qf.util.param_choice[`lob;`one_sided_share;q;`book_side;`bid`ask`either];
    if[.qf.mkt.lob_thin[`one_sided_share;w;q]; :0n];
    missing:`bid`ask!(null w`bid;null w`ask);
    flag:$[book_side=`either; (missing`bid)|missing`ask; missing book_side];
    .qf.mkt.lob_finish[`one_sided_share;.qf.mkt.lob_share[w;q;flag]]};

/ Support: the share of the window covered by a two-sided book no older than max_age
/ (lob.q's lob_cover, the measure every other feature's min_cover reads).
/ @param w the window
/ @param p start, end, max_age
/ @return one float (share)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_two_sided_coverage[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 0.8
.qf.mkt.lob_two_sided_coverage:{[w;p]
    q:.qf.mkt.lob_quality_params[`two_sided_coverage;w;p];
    if[(::)~q; :0n];
    .qf.mkt.lob_finish[`two_sided_coverage;.qf.mkt.lob_cover[w;q]]};

/ A dead or frozen feed: the share of the window in which the book in force was older
/ than max_age.
/ @param w the window
/ @param p start, end, max_age
/ @return one float (share)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_stale_share[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`max_age]!enlist 0D00:00:02]  -> 0.4
.qf.mkt.lob_stale_share:{[w;p]
    q:.qf.mkt.lob_quality_params[`stale_share;w;p];
    if[(::)~q; :0n];
    len:.qf.mkt.lob_length q;
    if[not len>0f; :0n];
    fresh:sum .qf.mkt.lob_durations[w;q];
    t:w`time;
    / no book is older than the whole window plus a day: its time in force, never capped
    held:$[count t; sum .qf.mkt.lob_durations[w;@[q;`max_age;:;1D+(q`end)-first t]]; 0f];
    .qf.mkt.lob_finish[`stale_share;(held-fresh)%len]};

/ An outage in the window: the longest time in [start, end] with no book arriving -
/ from start to the first book inside, between consecutive books, and from the last
/ to end. A window no book arrived in is one gap, its whole length.
/ @param w the window
/ @param p start, end, max_age
/ @return one float (seconds)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_max_gap_s[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 3f
.qf.mkt.lob_max_gap_s:{[w;p]
    q:.qf.mkt.lob_quality_params[`max_gap_s;w;p];
    if[(::)~q; :0n];
    / a window of no length has no gap to measure, as every other quality share is null there
    if[not (.qf.mkt.lob_length q)>0f; :0n];
    t:w`time;
    marks:(q`start),(t where (t>q`start) and t<=q`end),q`end;
    .qf.mkt.lob_finish[`max_gap_s;max 1e-9*"f"$((1_marks)-(neg 1)_marks)]};

/ ---- the registry rows ----

.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`crossed_share;`window;`time`bid_prices`bid_sizes`ask_prices`ask_sizes;()!();0;0f;`share);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`locked_share;`window;`time`bid`ask;()!();0;0f;`share);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`one_sided_share;`window;`time`bid`ask;enlist[`book_side]!enlist `either;0;0f;`share);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`two_sided_coverage;`window;`time`bid`ask;()!();0;0f;`share);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`stale_share;`window;enlist `time;()!();0;0f;`share);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`max_gap_s;`window;enlist `time;()!();0;0f;`seconds);

\d .
