/ test_clusters.q - the numerical primitives flow segmentation stands on (src/foundation/clusters.q, .qf.math, #3014) and the shape of a
/ markout curve (src/execution/markout_curve.q, .qf.exec).
/ .
/ Every assertion is a reference value worked by hand or an identity: a standardisation that inverts, a shrinkage whose weights add to one, a
/ confidence worked from two distances. The segmentation framework's own tests (test_flow_segment.q) build on these holding.

/ --- shrinkage ------------------------------------------------------------------------------------------------------------------------

.qt.qf.math.clusters.test_shrinkage_is_the_weighted_mean_of_the_sample_and_the_prior:{[t]
    / 3 observations averaging 10, against a prior of 2 worth 1 observation: (3x10 + 1x2) / 4
    .qunit.assertEquals[.qf.math.shrink[3;1;10f;2f];8f;"the weights are n and k"];
    .qunit.assertEquals[.qf.math.shrink[0;5;10f;2f];2f;"no sample is the prior"];
    .qunit.assertEquals[.qf.math.shrink[7;0;10f;2f];10f;"no prior is the sample"];
    .qunit.assertEquals[.qf.math.shrink[0;0;10f;2f];2f;"no sample and no prior strength is the prior, not a null"];
    / the weight on the sample is n/(n+k), so the shrunk value lies between the two, and moves toward the sample as n grows
    steps:.qf.math.shrink[1 4 16 64;4;10f;2f];
    .qunit.assertTrue[all (1_ steps)>-1_ steps;"more observations, closer to the sample"];
    .qunit.assertTrue[all (steps>2f) and steps<10f;"always between the prior and the sample"];
    .qunit.assertEquals[.qf.math.shrink[4;4;10f;2f];6f;"equal weights meet in the middle"]};

.qt.qf.math.clusters.test_a_null_estimate_is_the_prior:{[t]
    .qunit.assertEquals[.qf.math.shrink[5;2;0n;3f];3f;"no estimate, however many observations claim one"]};

.qt.qf.math.clusters.test_the_robust_standard_deviation_ignores_an_outlier:{[t]
    .qunit.assertEquals[.qf.math.robust_std 1 2 3 4 100f;1.4826;"1.4826 x the median absolute deviation, 1"];
    .qunit.assertEquals[.qf.math.robust_std 1 2 3 4 1000000f;.qf.math.robust_std 1 2 3 4 5f;"a wild value is the same as a tame one"];
    .qunit.assertTrue[null .qf.math.robust_std `float$();"no observations, no scale"]};

/ --- standardising ----------------------------------------------------------------------------------------------------------------------

.qt.qf.math.clusters.test_standardising_gives_zero_mean_and_inverts:{[t]
    x:(1 3 5 7f;10 30 50 90f;4 4 4 4f);
    fit:.qf.math.zscore_fit[x;`a`b`c];
    z:.qf.math.zscore_apply[fit;x];
    .qt.support.assertApprox[avg each z;0 0 0f;1e-12;"each feature has mean zero"];
    .qt.support.assertApprox[var each z 0 1;1 1f;1e-12;"an unpooled feature has unit variance"];
    .qunit.assertEquals[z 2;0 0 0 0f;"a feature with no spread is zero, not null"];
    .qunit.assertEquals[fit`scale;(sqrt var 1 3 5 7f;sqrt var 10 30 50 90f;1f);"its scale is 1: nothing to divide by"];
    .qt.support.assertApprox[raze .qf.math.zscore_invert[fit;z];raze x;1e-9;"inverting recovers what was standardised"]};

.qt.qf.math.clusters.test_features_in_a_pool_share_one_scale_so_their_shape_survives:{[t]
    / a curve: 1, 2, 3 at the first horizon's scale and 10, 20, 30 at the second's. Standardised apart, both become -1 0 1 and the
    / curve's shape (the second twice the first, ten times the first) is gone; pooled, the ratio stays.
    x:(1 2 3f;10 20 30f);
    apart:.qf.math.zscore_apply[.qf.math.zscore_fit[x;`a`b];x];
    pooled:.qf.math.zscore_fit[x;`curve`curve];
    z:.qf.math.zscore_apply[pooled;x];
    .qunit.assertEquals[apart 0;apart 1;"standardised apart, the two columns are the same"];
    .qunit.assertEquals[pooled`scale;2#sqrt avg (var 1 2 3f;var 10 20 30f);"one scale, the root of the mean variance"];
    .qt.support.assertApprox[z 1;10*z 0;1e-12;"standardised together, the second is still ten times the first"]};

.qt.qf.math.clusters.test_the_pool_must_name_every_feature:{[t]
    .qunit.assertThrows[.qf.math.zscore_fit[(1 2f;3 4f)];`a;"*zscore_fit: pool must name each of the 2 features*";"a pool of the wrong length"]};

/ --- nearest centroid -----------------------------------------------------------------------------------------------------------------

.qt.qf.math.clusters.test_a_point_is_assigned_to_its_nearest_centroid_with_a_margin_and_a_confidence:{[t]
    / centroids (0,0) and (10,0); points (1,0), (5,0) and (9,0)
    r:.qf.math.nearest[(0 0f;10 0f);(1 5 9f;0 0 0f)];
    .qunit.assertEquals[r`segment;0 0 1;"the point at 5 is a tie, and goes to the first"];
    .qunit.assertEquals[r`distance;1 5 1f;"the distance to the nearest"];
    .qunit.assertEquals[r`margin;8 0 8f;"how much nearer it is than the second: 9-1, 5-5, 9-1"];
    / 1 - nearest/second: 1 - 1/9, 1 - 5/5, 1 - 1/9
    .qt.support.assertApprox[r`confidence;(8%9;0f;8%9);1e-12;"a tie is no confidence at all"];
    .qunit.assertTrue[all (r[`confidence]>=0f) and r[`confidence]<=1f;"a confidence is a share"]};

.qt.qf.math.clusters.test_a_point_on_its_centroid_is_fully_confident_and_one_centroid_has_no_rival:{[t]
    r:.qf.math.nearest[(0 0f;10 0f);(0 10f;0 0f)];
    .qunit.assertEquals[r`confidence;1 1f;"on the centroid, however far the other is"];
    one:.qf.math.nearest[enlist 3 4f;(0 3f;0 4f)];
    .qunit.assertEquals[one`distance;5 0f;"the distance to the only centroid"];
    .qunit.assertTrue[all null one`margin;"with no second, the margin is null"];
    .qunit.assertEquals[one`confidence;1 1f;"and so is the confidence"]};

.qt.qf.math.clusters.test_nearest_refuses_no_centroids_and_a_width_that_is_not_the_points:{[t]
    .qunit.assertThrows[.qf.math.nearest[()];(1 2f;3 4f);"nearest: no centroids";"nothing to assign to"];
    .qunit.assertThrows[.qf.math.nearest[enlist 1 2 3f];(1 2f;3 4f);"*the points have 2 features and the centroids 3*";"a width mismatch"]};

/ --- burstiness -------------------------------------------------------------------------------------------------------------------------

.qt.qf.math.clusters.test_burstiness_is_minus_one_for_a_metronome_and_positive_for_bursts:{[t]
    .qunit.assertEquals[.qf.math.burstiness 5 5 5 5f;-1f;"equal gaps: no spread, (0-5)/(0+5)"];
    / gaps 1 1 1 1 1 1 1 1 1 91: mean 10, a standard deviation of 27 (sample, n-1 not used: dev is population) - worked below
    g:1 1 1 1 1 1 1 1 1 91f;
    s:sqrt avg (g-avg g)*g-avg g;
    .qt.support.assertApprox[.qf.math.burstiness g;(s-10f)%s+10f;1e-12;"(s-m)/(s+m), s the population deviation"];
    .qunit.assertTrue[.qf.math.burstiness[g]>0f;"clusters separated by a silence are bursty"];
    .qunit.assertTrue[null .qf.math.burstiness enlist 3f;"one gap says nothing"]};

/ --- markout curve shape and its names -----------------------------------------------------------------------------------------------

.qt.qf.exec.markout_curve.test_the_shape_of_a_curve_is_its_peak_its_end_and_what_is_left:{[t]
    h:0D00:00:01 0D00:00:05 0D00:00:30;
    s:.qf.exec.curve_shape[h;3 2 0.5];
    .qunit.assertEquals[s`peak;3f;"the move furthest from zero"];
    .qunit.assertEquals[s`peak_at;0D00:00:01;"and where it was"];
    .qunit.assertEquals[s`end;0.5;"the move at the last horizon"];
    .qt.support.assertApprox[s`retain;0.5%3;1e-12;"end over peak"];
    .qunit.assertEquals[(.qf.exec.curve_shape[h;1 2 3f])`retain;1f;"a curve that grows keeps all of its peak"];
    .qunit.assertTrue[0>(.qf.exec.curve_shape[h;1 3 -2f])`retain;"an overshoot to the other side is negative"];
    .qunit.assertTrue[null (.qf.exec.curve_shape[h;0 0 0f])`retain;"a flat curve has no peak to keep a share of"];
    .qunit.assertEquals[(.qf.exec.curve_shape[h;-1 -4 -2f])`peak;-4f;"the peak is the furthest from zero on either side"]};

.qt.qf.exec.markout_curve.test_a_curve_earns_its_name_from_the_declared_rule:{[t]
    h:1 5 30;
    label:{[h;c] .qf.exec.curve_label[0.5;0.8;0.5;h;c]}[h];
    .qunit.assertEquals[label 1 2 3f;`informed;"it keeps growing"];
    .qunit.assertEquals[label -1 -2 -3f;`uninformed;"it persists against the trade"];
    .qunit.assertEquals[label 3 2 0.5;`fast_reverting;"it is mostly given back: 0.5/3 retained"];
    .qunit.assertEquals[label 3 1 -1f;`fast_reverting;"given back and past"];
    .qunit.assertEquals[label 0.1 0.2 0.1;`noise;"it never moves half a unit"];
    .qunit.assertEquals[label 1 3 2f;`mixed;"2/3 kept: neither persistent nor reverted"];
    / the boundaries: 0.8 is kept to be informed, 0.5 is not yet fast_reverting
    .qunit.assertEquals[label 1 5 4f;`informed;"exactly 0.8 of the peak is informed"];
    .qunit.assertEquals[label 1 4 2f;`mixed;"exactly 0.5 is not fast_reverting"];
    / #3145: noise is "no horizon moves MORE than the floor", so a peak exactly at it is noise
    .qunit.assertEquals[label 0.5 0.4 0.3;`noise;"exactly the floor is noise"];
    .qunit.assertEquals[label 0.51 0.4 0.3;`mixed;"and above it is not"]};

.qt.qf.exec.markout_curve.test_a_flat_curve_is_noise_not_fast_reverting:{[t]
    / #3145: a flat zero curve has a null retain, which compared below revert_max and was called fast_reverting
    .qunit.assertEquals[.qf.exec.curve_label[0f;0.8;0.5;1 5 30;0 0 0f];`noise;"a curve that never moves is noise, even with a zero floor"];
    .qunit.assertTrue[null (.qf.exec.curve_shape[1 5 30;0 0 0f])`retain;"its retain is null"]};

.qt.qf.exec.markout_curve.test_a_pre_trade_horizon_does_not_set_the_peak:{[t]
    / #3145: the move before the trade is not one the trade earned or gave back
    s:.qf.exec.curve_shape[-0.5 1 5 30;3 1 1 1f];
    .qunit.assertEquals[s`peak;1f;"the peak is over the horizons at or after the trade"];
    .qunit.assertEquals[s`peak_at;1f;"and occurs at one of them"];
    .qunit.assertEquals[.qf.exec.curve_label[0.5;0.8;0.5;-0.5 1 5 30;3 1 1 1f];`informed;"labelled as the same curve without the pre-trade horizon"];
    .qunit.assertEquals[.qf.exec.curve_shape[(neg 0D00:00:01),0D00:00:01 0D00:00:05;3 1 1f]`peak;1f;"timespan horizons too"];
    .qunit.assertThrows[{[x] .qf.exec.curve_shape[x;3 1f]};-2 -1;"curve_shape: no horizon is at or after the trade*";"a curve entirely before the trade"]};

.qt.qf.exec.markout_curve.test_horizons_that_do_not_ascend_are_refused:{[t]
    .qunit.assertThrows[{[x] .qf.exec.curve_shape[x;1 2 3f]};30 5 1;"curve_shape: horizons must be strictly ascending*";"descending"];
    .qunit.assertThrows[{[x] .qf.exec.curve_shape[x;1 2 3f]};1 5 5;"curve_shape: horizons must be strictly ascending*";"a repeated horizon"];
    .qunit.assertEquals[(.qf.exec.curve_shape[enlist 5;enlist 2f])`retain;1f;"one horizon is ascending"]};

.qt.qf.exec.markout_curve.test_a_null_threshold_is_refused_not_read_as_a_rule_that_never_fires:{[t]
    msg:"curve_label: noise_below, retain_min and revert_max must not be null";
    .qunit.assertThrows[.qf.exec.curve_label[0.5;0.8;0n;1 5 30];3 1 0.1;msg;"a null revert_max could never be fast_reverting"];
    .qunit.assertThrows[.qf.exec.curve_label[0n;0.8;0.5;1 5 30];0.01 0.02 0.02;msg;"a null noise_below could never be noise"];
    .qunit.assertThrows[.qf.exec.curve_label[0.5;0n;0.5;1 5 30];1 2 3f;msg;"a null retain_min"]};

.qt.qf.exec.markout_curve.test_a_rule_that_would_overlap_is_refused:{[t]
    .qunit.assertThrows[.qf.exec.curve_label[0.5;0.4;0.6;1 5 30];1 2 3f;"curve_label: revert_max 0.6 exceeds retain_min 0.4";"a curve could be both"];
    .qunit.assertThrows[.qf.exec.curve_shape[1 5 30];1 2f;"*need one value per horizon*";"a curve and its horizons"];
    .qunit.assertThrows[.qf.exec.curve_shape[1 5 30];1 2 0n;"*last horizon is null*";"a curve whose last horizon is unavailable has no end"];
    / 0n<revert_max is 1b, so a null end used to be labelled fast_reverting
    .qunit.assertThrows[.qf.exec.curve_label[0.5;0.8;0.5;1 5 30];1 2 0n;"*last horizon is null*";"and so earns no label rather than fast_reverting"]};

/ #3154: med sorts nulls below every number, so a vector with nulls took one as
/ its centre and its scale. Nulls are not observations.
.qt.qf.math.clusters.test_robust_std_drops_nulls:{[t]
    .qunit.assertEquals[.qf.math.robust_std 1 2 3 4 100 0n 0n 0n;.qf.math.robust_std 1 2 3 4 100f;"nulls are not observations"];
    .qunit.assertTrue[null .qf.math.robust_std 3#0n;"all null is no observations"]};

/ #3201: a null feature was read as data - the point got centroid 0 with confidence 1 - and nulls among the gaps
/ passed the two-gap test and read as a metronome.
.qt.qf.math.clusters.test_a_point_with_a_null_feature_is_null_throughout:{[t]
    r:.qf.math.nearest[(0 0f;10 10f);(1 0n 9f;1 9 9f)];
    .qunit.assertEquals[r`segment;0 0N 1;"the null point has no segment"];
    .qunit.assertTrue[all null (r 1)`distance`margin`confidence;"nor a distance, margin or confidence"];
    .qunit.assertThrows[.qf.math.nearest[;enlist[1f],enlist 1f];(0 0f;0n 1f);"nearest: a centroid has a null coordinate";"a centroid is refused"]};

.qt.qf.math.clusters.test_burstiness_drops_null_gaps:{[t]
    .qunit.assertTrue[null .qf.math.burstiness 1 0n 0n 0n;"one gap is fewer than two"];
    .qunit.assertEquals[.qf.math.burstiness 5 0n 5 5f;-1f;"the gaps that are there still measure"]};

/ #3201: no points with two centroids 'typed in asc each.
.qt.qf.math.clusters.test_nearest_of_no_points_is_an_empty_table:{[t]
    r:.qf.math.nearest[(0 0f;1 1f);(`float$();`float$())];
    .qunit.assertEquals[r;([] segment:`long$(); distance:`float$(); margin:`float$(); confidence:`float$());"empty, typed"]};

/ #3266: a point on two coincident centroids is equally far from both, yet read confidence 1.
.qt.qf.math.clusters.test_a_tie_on_coincident_centroids_has_no_confidence:{[t]
    r:.qf.math.nearest[(0 0f;0 0f;5 5f);(0 1f;0 0f)];
    .qunit.assertEquals[r`margin;0 0f;"no margin over the second"];
    .qunit.assertEquals[r`confidence;0 0f;"so no confidence, on the centroids or off them"];
    .qunit.assertEquals[(.qf.math.nearest[(0 0f;10 10f);(enlist 0f;enlist 0f)])`confidence;enlist 1f;"on a centroid with a distinct second, still 1"]};

.qt.qf.math.clusters.test_no_prior_weight_needs_no_prior_value:{[t]
    .qunit.assertEquals[.qf.math.shrink[10;0;3f;0n];3f;"no prior needed at k=0"];
    .qunit.assertEquals[.qf.math.shrink[10 10 0;0 1 0;3f;0n];3 0n 0n;"missing prior matters if weighted or no sample"];
    .qunit.assertEquals[.qf.math.shrink[10;0;0n;3f];3f;"a null estimate still falls back to the prior"]};

.qt.qf.math.clusters.test_nearest_norm_survives_extreme_coordinate_scales:{[t]
    pts:(3e200 3e-200 0f;4e200 4e-200 0f);
    r:.qf.math.nearest[enlist 0 0f;pts];
    .qt.support.assertApprox[(2#r`distance)%1e200 1e-200;5 5f;1e-12;"3-4-5 distance on both scales"];
    .qunit.assertEquals[last r`distance;0f;"a zero displacement stays zero"]};

/ A constant feature's variance is float noise (5.6e-17 scale for 40#0.3), which sd>0 read as spread: it is scale 1, as a
/ feature with no spread is documented to be, and a feature with real spread keeps its own.
.qt.qf.math.clusters.test_a_constant_feature_has_scale_one_not_float_noise:{[t]
    fit:.qf.math.zscore_fit[(40#0.3;40#1 2f);`a`b];
    .qunit.assertEquals[fit`scale;1 0.5;"the constant is 1, the other is its own sd"];
    .qunit.assertTrue[1e-12>sum abs first .qf.math.zscore_apply[fit;(40#0.3;40#1 2f)];"and standardises to zero"];
    .qt.support.assertApprox[(.qf.math.zscore_fit[enlist 1e-6*40#1 2f;enlist `a])`scale;enlist 0.5e-6;1e-9;"a tiny real spread is measured"]};

/ A small real spread on a large level is a spread: EURUSD mids with sd ~4e-6 keep their own scale (is_flat called them flat).
.qt.qf.math.clusters.test_a_small_spread_on_a_large_level_keeps_its_scale:{[t]
    mid:1.1+1e-5*-1 1 0 1 -1 0 1 -1f;
    fit:.qf.math.zscore_fit[(mid;60000+0.5*-1 1 -1 1 -1 1 -1 1f);`a`b];
    .qunit.assertTrue[all fit[`scale]<1e-3 1f;"the sd of the feature, not 1"];
    .qt.support.assertApprox[fit`scale;(sqrt var mid;0.5);1e-9;"their own sd"];
    .qunit.assertEquals[(.qf.math.zscore_fit[(0#0f;3#0n;enlist 2f;3#0w);`a`b`c`d])`scale;1 1 1 1f;"empty, null, one value, infinite: scale 1"]};
