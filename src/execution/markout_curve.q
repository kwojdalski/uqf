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
/ @param horizons the horizons, strictly ascending, as timespans or numbers; a negative one is before the trade
/ @param curve the markout at each horizon, floats, the same length
/ @return a dictionary: peak (the move furthest from zero after the trade - over the horizons at or after it, so a
/   pre-trade horizon never sets it), peak_at (the horizon it occurs at), end (the move at the last horizon) and
/   retain (end divided by peak: 1 when the move is all still there, 0 when it is all given back, negative when it
/   overshot to the other side; null when the curve is flat)
/ @throws error when the curve and the horizons differ in length or there are none, the horizons are not strictly
/   ascending, none is at or after the trade, or the last value is null
/ @eg (.qf.exec.curve_shape[1 5 30;1 2 3f])`retain  ->  1f
.qf.exec.curve_shape:{[horizons;curve]
    if[(0=count curve) or not (count horizons)=count curve; '"curve_shape: need one value per horizon, and at least one"];
    if[not all (1_ horizons)>-1_ horizons; '"curve_shape: horizons must be strictly ascending, got ",.Q.s1 horizons];
    if[null last curve; '"curve_shape: the markout at the last horizon is null (unavailable), so the curve has no end to keep a share of its peak at"];
    / the peak is the move AFTER the trade: a pre-trade horizon (negative) is the market before it, not a
    / move the trade earned or gave back (#3145). The horizons ascend, so those at or after it are a suffix.
    post:where not horizons<0*horizons;
    if[0=count post; '"curve_shape: no horizon is at or after the trade, so the curve has no post-trade move to peak at"];
    i:post first where (abs curve post)=max abs curve post;
    pk:curve i;
    `peak`peak_at`end`retain!(pk;horizons i;last curve;$[0f=pk; 0n; (last curve)%pk])}

/ The name a curve's shape earns under a rule: noise where no horizon moves more than noise_below (a flat curve - a peak
/ of zero - is always noise), fast_reverting where more than 1 - revert_max of the peak has been given back, informed or
/ uninformed (by the sign of the end) where at least retain_min of it remains, and mixed in between.
/ @param noise_below a curve whose peak is no larger in size than this is noise
/ @param retain_min the share of the peak that must remain at the last horizon to be informed or uninformed
/ @param revert_max a curve that retains less than this of its peak is fast_reverting; at most retain_min
/ @param horizons the horizons, ascending
/ @param curve the markout at each horizon
/ @return one of `noise`fast_reverting`informed`uninformed`mixed
/ @throws error when a threshold is null, revert_max exceeds retain_min, or the curve is refused by curve_shape
/ @eg .qf.exec.curve_label[0.5;0.8;0.5;1 5 30;1 2 3f]  ->  `informed
.qf.exec.curve_label:{[noise_below;retain_min;revert_max;horizons;curve]
    / a null threshold compares false against everything, so a null revert_max could never be fast_reverting and a null
    / noise_below never noise: the rule would be silently off
    if[any null (noise_below;retain_min;revert_max); '"curve_label: noise_below, retain_min and revert_max must not be null"];
    if[revert_max>retain_min; '"curve_label: revert_max ",string[revert_max]," exceeds retain_min ",string retain_min];
    s:.qf.exec.curve_shape[horizons;curve];
    / a flat curve has a null retain, which compares below every threshold: noise, not fast_reverting (#3145)
    $[((abs s`peak)<=noise_below) or null s`retain; `noise;
      (s`retain)<revert_max; `fast_reverting;
      (s`retain)>=retain_min; $[(s`end)>0; `informed; `uninformed];
      `mixed]}

\d .
