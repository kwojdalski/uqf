/ segment_drift.q - how far live assignment has moved from the model's fit (.qetl.segment.drift, #3056).
/ .
/ A model is fitted once a day and used until the next fit. Between two fits the flow can change: the segments' shares of it move, or
/ trades come to sit further from every centroid, or less clearly in one. This file is the arithmetic of that comparison, with no state, so
/ the same functions are what a test works by hand and what the live job (src/etl/streaming/flow_segment_live.q) calls once an interval
/ has closed.
/ .
/ WHAT IS COMPARED, live against the model's own fit window:
/   shares      each segment's share of the notional of the interval's COMPLETE rows, against the model's `share` (notional shares of its
/               fit entities). Their distance is the total variation distance, half the sum of absolute differences: 0 for the same shares,
/               1 for shares that do not overlap, and the share of the flow that would have to change segment to make them equal.
/   distance    the 50th and 90th percentile (nearest rank) of the distance to the assigned centroid, against the same two over the fit
/               entities. Their ratio at the 90th is the flag; the median is there to read.
/   confidence  the mean confidence, against the fit's.
/ Only a COMPLETE row counts (its whole curve is in): the distance of a prefix is over fewer coordinates and not comparable (segment_live.q).
/ .
/ A model fitted before the fit's own distance and confidence were kept has no such statistics (`fit_distance_p50` and the rest are absent):
/ its fit values are null here, so only the shares can flag it, and a row says so by carrying nulls.
/ .
/ A FLAG is a signal to refit early, never an action: any of the three measures over its declared threshold.

\d .

/ The p-th quantile by nearest rank: the ceiling(p x n)-th smallest value. Nulls are left out.
/ @param p a fraction in (0, 1]
/ @param x the values
/ @return the quantile, null when there are no values
/ @eg .qetl.segment.drift.quantile[0.9;1 2 3 4 5 6 7 8 9 10f]  ->  9f
.qetl.segment.drift.quantile:{[p;x]
    v:asc x where not null x;
    if[0=count v; :0n];
    nth:ceiling p*count v;
    v (nth|1)-1}

/ What a fit's own assignment looked like, kept in the model so live assignment can be compared with it: the distance's median and 90th
/ percentile and the mean confidence over the fit entities. A rule-based model has no distance, and these are null.
/ @param a the fit's assignment: distance and confidence, one row per fit entity
/ @return a dictionary: fit_distance_p50, fit_distance_p90, fit_confidence
/ @eg (.qetl.segment.drift.fit_stats[([] distance:1 2 3 4f; confidence:0.5 0.5 0.7 0.7)])`fit_distance_p90  ->  4f
.qetl.segment.drift.fit_stats:{[a]
    fc:(a`confidence) where not null a`confidence;
    `fit_distance_p50`fit_distance_p90`fit_confidence!(.qetl.segment.drift.quantile[0.5;a`distance];.qetl.segment.drift.quantile[0.9;a`distance];$[count fc; avg fc; 0n])}

/ The total variation distance between two share vectors: half the sum of the absolute differences.
/ @param a one share vector
/ @param b another, as long
/ @return a float in [0, 1] when both sum to one, null when either holds a null (no notional: not measurable)
/ @eg .qetl.segment.drift.total_variation[0.5 0.3 0.2;0.25 0.5 0.25]  ->  0.25
.qetl.segment.drift.total_variation:{[a;b] $[any null a,b; 0n; 0.5*(sum abs a-b)]}

/ Each of k segments' share of the notional of some rows.
/ @param k how many segments the model has
/ @param segment the segment of each row
/ @param notional the notional of each row
/ @return k floats summing to one, or k nulls when the rows hold no notional
/ @eg .qetl.segment.drift.shares[3;0 1 1 2;1 1 1 1f]  ->  0.25 0.5 0.25
.qetl.segment.drift.shares:{[k;segment;notional]
    notional:`float$notional;
    tot:sum notional;
    $[tot>0f; {[segment;notional;tot;i] (sum notional where segment=i)%tot}[segment;notional;tot] each til k; k#0n]}

/ The comparison of an interval's complete rows with the model they were assigned by.
/ @param model a fitted model: share, and fit_distance_p50, fit_distance_p90 and fit_confidence where it has them
/ @param rows the interval's complete rows: segment, notional, distance and confidence
/ @param th the thresholds: share_tv (total variation distance above this flags), distance_ratio (live p90 over fit p90 above this flags) and confidence_drop (fit mean confidence less live mean above this flags)
/ @return a dictionary: trades, share_tv, distance_p50, distance_p90, fit_distance_p50, fit_distance_p90, confidence, fit_confidence and drifted
/ @throws error when the model has no share, or a row names no segment or one the model does not have
/ @eg (.qetl.segment.drift.measure[(enlist `share)!enlist 0.5 0.3 0.2;([] segment:0 1 1 2; notional:4#1f; distance:1 2 3 4f; confidence:0.9 0.8 0.7 0.6);`share_tv`distance_ratio`confidence_drop!0.2 1.5 0.1])`share_tv  ->  0.25
.qetl.segment.drift.measure:{[model;rows;th]
    if[not `share in key model; '"drift: the model has no fit-time shares"];
    fit:model`share;
    k:count fit;
    if[any null rows`segment; '"drift: a row names no segment"];
    if[any (rows`segment)>=k; '"drift: a row names a segment the model does not have"];
    tv:.qetl.segment.drift.total_variation[fit;.qetl.segment.drift.shares[k;rows`segment;rows`notional]];
    got:{[m;c] $[c in key m; m c; 0n]}[model];
    fp50:got`fit_distance_p50;
    fp90:got`fit_distance_p90;
    fconf:got`fit_confidence;
    p50:.qetl.segment.drift.quantile[0.5;rows`distance];
    p90:.qetl.segment.drift.quantile[0.9;rows`distance];
    conf:$[count c:rows[`confidence] where not null rows`confidence; avg c; 0n];
    by_share:(not null tv) and tv>th`share_tv;
    by_distance:(not null fp90) and (not null p90) and (fp90>0f) and (p90%fp90)>th`distance_ratio;
    by_confidence:(not null fconf) and (not null conf) and (fconf-conf)>th`confidence_drop;
    `trades`share_tv`distance_p50`distance_p90`fit_distance_p50`fit_distance_p90`confidence`fit_confidence`drifted!(
        count rows;tv;p50;p90;fp50;fp90;conf;fconf;by_share or by_distance or by_confidence)}

\d .
