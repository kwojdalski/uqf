/ test_flow_segment_drift.q - how far live assignment has moved from a model's fit (src/etl/core/segment_drift.q, .qetl.segment.drift, #3056).
/ .
/ WHAT IS HELD HERE, each as a reference worked by hand:
/   the quantile, by nearest rank, nulls left out; the total variation distance of two share vectors; a segment's share of notional;
/   one interval measured against a model: shares 0.25 0.5 0.25 against 0.5 0.3 0.2 are 0.25 apart (half of 0.25+0.2+0.05), distances 1 2 3 4
/   have a median of 2 and a 90th percentile of 4, confidences 0.9 0.8 0.7 0.6 average 0.75;
/   each threshold flags on its own and only its own, and an interval inside every threshold is not flagged;
/   a model fitted before the fit's distance and confidence were kept (their keys absent): null fit values, and only the shares can flag it;
/   a fit keeps its own distance quantiles and mean confidence, computed from its own assignment - never a number written here.

.qt.qetl.segment.drift.dir:"build/test-status-flow-segment-drift"

.qt.qetl.segment.drift.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.segment.drift.dir];
    system"mkdir -p ",.qt.qetl.segment.drift.dir;
    }

.qt.qetl.segment.drift.setUp_fresh:{[] .qt.support.reset_snapshots[];}

/ The thresholds the hand cases use, and a model with all its fit statistics: shares 0.5 0.3 0.2, distance 1 and 2 at the median and 90th, confidence 0.8.
.qt.qetl.segment.drift.th:`share_tv`distance_ratio`confidence_drop!0.2 1.5 0.1

.qt.qetl.segment.drift.model:{[] `share`fit_distance_p50`fit_distance_p90`fit_confidence!(0.5 0.3 0.2;1f;2f;0.8)}

/ An interval's rows: segments 0 1 1 2 of equal notional, distances 1 2 3 4, confidences 0.9 0.8 0.7 0.6.
.qt.qetl.segment.drift.rows:{[] ([] segment:0 1 1 2; notional:4#1f; distance:1 2 3 4f; confidence:0.9 0.8 0.7 0.6)}

.qt.qetl.segment.drift.test_the_quantile_is_the_nearest_rank_and_leaves_nulls_out:{[t]
    v:1 2 3 4 5 6 7 8 9 10f;
    .qunit.assertEquals[.qetl.segment.drift.quantile[0.5;v];5f;"ceiling(0.5 x 10) = 5th smallest"];
    .qunit.assertEquals[.qetl.segment.drift.quantile[0.9;v];9f;"ceiling(0.9 x 10) = 9th"];
    .qunit.assertEquals[.qetl.segment.drift.quantile[1f;v];10f;"the whole is the largest"];
    .qunit.assertEquals[.qetl.segment.drift.quantile[0.5;reverse v];5f;"in any order"];
    .qunit.assertEquals[.qetl.segment.drift.quantile[0.5;0n,v,0n];5f;"nulls are not values"];
    .qunit.assertTrue[null .qetl.segment.drift.quantile[0.5;0#0f];"nothing, no quantile"]};

.qt.qetl.segment.drift.test_total_variation_is_half_the_absolute_differences:{[t]
    .qt.support.assertApprox[.qetl.segment.drift.total_variation[0.5 0.3 0.2;0.25 0.5 0.25];0.25;1e-12;"half of 0.25 + 0.2 + 0.05"];
    .qt.support.assertApprox[.qetl.segment.drift.total_variation[0.5 0.5;0.5 0.5];0f;1e-12;"the same shares"];
    .qt.support.assertApprox[.qetl.segment.drift.total_variation[1 0f;0 1f];1f;1e-12;"disjoint shares"];
    .qt.support.assertApprox[.qetl.segment.drift.total_variation[0.5 0.3 0.2;0.2 0.3 0.5];.qetl.segment.drift.total_variation[0.2 0.3 0.5;0.5 0.3 0.2];1e-12;"symmetric"]};

.qt.qetl.segment.drift.test_shares_are_of_notional_and_every_segment_has_one:{[t]
    .qt.support.assertApprox[.qetl.segment.drift.shares[3;0 1 1 2;1 1 1 1f];0.25 0.5 0.25;1e-12;"a share of rows of equal notional"];
    .qt.support.assertApprox[.qetl.segment.drift.shares[3;0 0;1 3f];1 0 0f;1e-12;"an empty segment is 0, not absent"];
    .qt.support.assertApprox[.qetl.segment.drift.shares[3;0 2;1 3f];0.25 0 0.75;1e-12;"weighted by notional"];
    .qunit.assertTrue[all null .qetl.segment.drift.shares[3;0 1;0 0f];"no notional, no share"]};

.qt.qetl.segment.drift.test_an_interval_is_measured_against_the_fit:{[t]
    m:.qetl.segment.drift.measure[.qt.qetl.segment.drift.model[];.qt.qetl.segment.drift.rows[];.qt.qetl.segment.drift.th];
    .qunit.assertEquals[m`trades;4;"the rows"];
    .qt.support.assertApprox[m`share_tv;0.25;1e-12;"hand: 0.25"];
    .qunit.assertEquals[(m`distance_p50;m`distance_p90);2 4f;"nearest rank of 1 2 3 4"];
    .qunit.assertEquals[(m`fit_distance_p50;m`fit_distance_p90;m`fit_confidence);1 2 0.8;"the fit's, as the model holds them"];
    .qt.support.assertApprox[m`confidence;0.75;1e-12;"the mean of 0.9 0.8 0.7 0.6"]};

.qt.qetl.segment.drift.test_each_threshold_flags_on_its_own:{[t]
    model:.qt.qetl.segment.drift.model[];
    rows:.qt.qetl.segment.drift.rows[];
    off:`share_tv`distance_ratio`confidence_drop!1 100 1f;
    flag:{[model;rows;th] (.qetl.segment.drift.measure[model;rows;th])`drifted}[model;rows];
    .qunit.assertEquals[flag off;0b;"inside every threshold"];
    .qunit.assertEquals[flag @[off;`share_tv;:;0.24];1b;"shares 0.25 apart pass 0.24"];
    .qunit.assertEquals[flag @[off;`share_tv;:;0.26];0b;"and do not pass 0.26"];
    .qunit.assertEquals[flag @[off;`distance_ratio;:;1.9];1b;"p90 4 over the fit's 2 is 2, past 1.9"];
    .qunit.assertEquals[flag @[off;`distance_ratio;:;2.1];0b;"and not past 2.1"];
    .qunit.assertEquals[flag @[off;`confidence_drop;:;0.04];1b;"0.8 less 0.75 is 0.05, which passes 0.04"];
    .qunit.assertEquals[flag @[off;`confidence_drop;:;0.06];0b;"and not 0.06"]};

.qt.qetl.segment.drift.test_a_model_without_fit_statistics_is_flagged_by_its_shares_alone:{[t]
    old:(enlist `share)!enlist 0.5 0.3 0.2;
    rows:.qt.qetl.segment.drift.rows[];
    m:.qetl.segment.drift.measure[old;rows;.qt.qetl.segment.drift.th];
    .qunit.assertTrue[all null m`fit_distance_p50`fit_distance_p90`fit_confidence;"the fit's distance and confidence are not known, and say so"];
    .qunit.assertEquals[m`drifted;1b;"the shares are 0.25 apart, past 0.2"];
    calm:@[.qt.qetl.segment.drift.th;`share_tv;:;0.3];
    m2:.qetl.segment.drift.measure[old;rows;calm];
    .qunit.assertEquals[m2`drifted;0b;"however far its distances and confidences are, they cannot flag it"];
    .qunit.assertEquals[(m2`distance_p90;m2`trades);(4f;4);"they are still measured for the row"]};

.qt.qetl.segment.drift.test_a_row_the_model_does_not_have_is_refused:{[t]
    .qunit.assertThrows[{.qetl.segment.drift.measure[.qt.qetl.segment.drift.model[];update segment:3 from .qt.qetl.segment.drift.rows[];.qt.qetl.segment.drift.th]};::;"drift: a row names a segment the model does not have";"a segment past the model's k"];
    .qunit.assertThrows[{.qetl.segment.drift.measure[(enlist `k)!enlist 3;.qt.qetl.segment.drift.rows[];.qt.qetl.segment.drift.th]};::;"drift: the model has no fit-time shares";"a model with no shares"]};

.qt.qetl.segment.drift.test_a_fit_keeps_its_own_distance_and_confidence:{[t]
    r:.qetl.segment.demo[];
    m:r`model;
    a:.qetl.segment.assign[m;r`fit_prep];
    / stored to 12 significant digits (#3063 CORE-19)
    .qt.support.assertApprox[m`fit_distance_p50;.qetl.segment.drift.quantile[0.5;a`distance];1e-10;"the median of the fit entities' distances"];
    / stored to 12 significant digits (#3063 CORE-19): 1e-10: the centroids are stored rounded, which moves a distance by about 1e-11 on some draws (#3531)
    .qt.support.assertApprox[m`fit_distance_p90;.qetl.segment.drift.quantile[0.9;a`distance];1e-10;"the 90th"];
    .qt.support.assertApprox[m`fit_confidence;avg a`confidence;1e-12;"the mean confidence"];
    .qunit.assertTrue[(m`fit_distance_p50)<=m`fit_distance_p90;"the quantiles ascend"];
    .qunit.assertEquals[r`model_id;.qetl.snapshot.id_of[.qetl.segment.model_kind;m];"and the model's id is the digest of all it holds, so these are in it"]};

/ #3404 CORED3-10: no notional is "not measurable" (null), not "identical to the fit" (0); a null segment is refused.
.qt.qetl.segment.drift.test_no_notional_is_not_measurable_and_a_null_segment_is_refused:{[t]
    m:`share`fit_distance_p50`fit_distance_p90`fit_confidence!(0.5 0.3 0.2;1f;2f;0.8);
    th:`share_tv`distance_ratio`confidence_drop!0.2 1.5 0.1;
    r:.qetl.segment.drift.measure[m;([] segment:0 1; notional:0 0f; distance:1 2f; confidence:0.9 0.9);th];
    .qunit.assertTrue[null r`share_tv;"no notional, no share distance"];
    .qunit.assertTrue[null .qetl.segment.drift.total_variation[0.5 0.5;0n 0n];"null shares, null distance"];
    .qunit.assertThrows[{.qetl.segment.drift.measure[x 0;([] segment:0 0N; notional:1 9f; distance:1 2f; confidence:0.9 0.9);x 1]};(m;th);
        "drift: a row names no segment";"a null segment"]};

.qt.qetl.segment.drift.test_shares_of_int_notional_do_not_wrap:{[t]
    s:.qetl.segment.drift.shares[2;0 0 1;1500000000 1500000000 1i];
    .qunit.assertTrue[(not any null s) and 0.999<first s;"int notional read as float, not wrapped"]};
