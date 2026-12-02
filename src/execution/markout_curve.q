/ markout_curve.q - the shape of a markout curve, and the name a shape earns (#3014).
/ .
/ A markout curve is the move of the price after a trade, at each horizon: one number per horizon, in whatever unit the
/ caller measured it (the segmentation framework uses bps divided by a volatility estimate, so a calm period and a
/ volatile one compare). Three behaviours are worth telling apart, and they differ in SHAPE, not level:
/ .
/   informed         the move keeps growing - it is still there at the last horizon (retain near 1), and it favours the trade
/   uninformed       the same persistence, against the trade
/   fast_reverting   a move that appears and is given back: the curve peaks, then falls toward zero (a spike and a revert)
/   noise            no horizon moves more than the floor
/   mixed            none of the above: partly given back
/ .
/ Pure functions of one curve. Placement: these read a markout - an execution-quality notion - and touch no ETL concept, so
/ they are `.qf.exec`; the rule's thresholds are the caller's to declare (the segmentation's LABEL), never constants here.

\d .

/ The shape of one curve.
/ @param horizons the horizons, ascending, as timespans or numbers
/ @param curve the markout at each horizon, floats, the same length
/ @return a dictionary: peak (the move furthest from zero), peak_at (the horizon it occurs at), end (the move at the
/   last horizon) and retain (end divided by peak: 1 when the move is all still there, 0 when it is all given back,
/   negative when it overshot to the other side; null when the curve is flat)
/ @throws error when the curve and the horizons differ in length or there are none, or its last value is null
/ @eg (.qf.exec.curve_shape[1 5 30;1 2 3f])`retain  ->  1f
.qf.exec.curve_shape:{[horizons;curve]
    if[(0=count curve) or not (count horizons)=count curve; '"curve_shape: need one value per horizon, and at least one"];
    if[null last curve; '"curve_shape: the markout at the last horizon is null (unavailable), so the curve has no end to keep a share of its peak at"];
    i:first where (abs curve)=max abs curve;
    pk:curve i;
    `peak`peak_at`end`retain!(pk;horizons i;last curve;$[0f=pk; 0n; (last curve)%pk])}

/ The name a curve's shape earns under a rule: noise below noise_below, fast_reverting where more than 1 - revert_max of the
/ peak has been given back, informed or uninformed (by the sign of the end) where at least retain_min of it remains, and
/ mixed in between.
/ @param noise_below a curve whose peak is smaller in size than this is noise
/ @param retain_min the share of the peak that must remain at the last horizon to be informed or uninformed
/ @param revert_max a curve that retains less than this of its peak is fast_reverting; at most retain_min
/ @param horizons the horizons, ascending
/ @param curve the markout at each horizon
/ @return one of `noise`fast_reverting`informed`uninformed`mixed
/ @throws error when revert_max exceeds retain_min, or the curve is refused by curve_shape
/ @eg .qf.exec.curve_label[0.5;0.8;0.5;1 5 30;1 2 3f]  ->  `informed
.qf.exec.curve_label:{[noise_below;retain_min;revert_max;horizons;curve]
    if[revert_max>retain_min; '"curve_label: revert_max ",string[revert_max]," exceeds retain_min ",string retain_min];
    s:.qf.exec.curve_shape[horizons;curve];
    $[(abs s`peak)<noise_below; `noise;
      (s`retain)<revert_max; `fast_reverting;
      (s`retain)>=retain_min; $[(s`end)>0; `informed; `uninformed];
      `mixed]}

\d .
