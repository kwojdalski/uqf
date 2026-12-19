// test_limits.q - tests for src/portfolio/limits.q. Load
// src/portfolio/limits.q, tests/lib/qunit.q and tests/lib/support.q before
// this file - and, for the section policing other modules' tables,
// src/portfolio/positions.q and src/execution/execution.q.


/ A book keyed on two dimensions, and limits written at that same scope.
.qt.qf.port.limits.mk_book:{[]
    `sym`book xkey ([] sym:`EURUSD`GBPUSD`USDJPY; book:`london`london`newyork;
        base_qty:2000000 500000 -9000000f; quote_qty:-2170000 632500 1345500000f;
        fill_count:3 1 2)}

.qt.qf.port.limits.mk_limits:{[]
    ([] sym:`EURUSD`GBPUSD`USDJPY; book:`london`london`newyork;
        metric:3#`base_qty; cap:1000000 1000000 5000000f; severity:`hard`hard`warn)}

/ ------------------------------------------------------------- VALIDATION

.qt.qf.port.limits.test_a_well_formed_limits_table_is_accepted:{[t]
    .qunit.assertTrue[.qf.port.require_limits .qt.qf.port.limits.mk_limits[];"a limits table with a scope, a metric and a cap is one"]};

.qt.qf.port.limits.test_a_malformed_limits_table_is_refused_at_load:{[t]
    / At LOAD rather than at the first breach, because a limits table that
    / polices nothing is indistinguishable from a quiet day.
    .qunit.assertThrows[.qf.port.require_limits;([] sym:enlist `EURUSD; cap:enlist 1f);
        "*missing required column(s) metric*";"a limit has to say what it caps"];
    .qunit.assertThrows[.qf.port.require_limits;([] sym:enlist `EURUSD; metric:enlist `base_qty);
        "*missing required column(s) cap*";"and how much"];
    .qunit.assertThrows[.qf.port.require_limits;`notatable;
        "*must be a table*";"limits are data, so they arrive as a table"]};

.qt.qf.port.limits.test_a_cap_that_can_never_be_met_is_refused:{[t]
    .qunit.assertThrows[.qf.port.require_limits;
        ([] sym:enlist `EURUSD; metric:enlist `base_qty; cap:enlist -1f);
        "*must be positive*";
        "a cap is on the absolute value, so a negative one is breached by every position including a flat one"];
    .qunit.assertThrows[.qf.port.require_limits;
        ([] sym:enlist `EURUSD; metric:enlist `base_qty; cap:enlist 0f);
        "*must be positive*";"and a zero cap forbids trading rather than limiting it"];
    .qunit.assertThrows[.qf.port.require_limits;
        ([] sym:enlist `EURUSD; metric:enlist `base_qty; cap:enlist 0n);
        "*null cap*";"a null cap polices nothing, which is a row that should not be there"]};

.qt.qf.port.limits.test_two_limits_on_one_scope_and_metric_are_refused:{[t]
    .qunit.assertThrows[.qf.port.require_limits;
        ([] sym:2#`EURUSD; metric:2#`base_qty; cap:1000000 2000000f);
        "*same scope and metric*";
        "which one binds would depend on row order, and a desk that wrote two meant one of them"]};

.qt.qf.port.limits.test_the_same_scope_may_carry_different_metrics:{[t]
    .qunit.assertTrue[.qf.port.require_limits
        ([] sym:2#`EURUSD; metric:`base_qty`quote_qty; cap:1000000 2000000f);
        "two metrics on one pair is two limits, not a duplicate"]};

.qt.qf.port.limits.test_the_scope_is_whatever_is_not_a_metric_a_cap_or_a_severity:{[t]
    .qunit.assertEquals[.qf.port.scope_cols .qt.qf.port.limits.mk_limits[];`sym`book;
        "so a desk that adds a column to its limits file widens the scope without this module knowing"]};

/ -------------------------------------------------------------- MEASURING

.qt.qf.port.limits.test_measure_melts_a_book_into_metric_and_observed:{[t]
    m:.qf.port.measure[.qt.qf.port.limits.mk_book[];`base_qty`quote_qty];
    .qunit.assertEquals[count m;6;"three positions times two metrics"];
    .qunit.assertEquals[asc distinct exec metric from m;`s#`base_qty`quote_qty;"one row per metric"];
    .qt.support.assertApprox[first exec observed from m where sym=`EURUSD, metric=`base_qty;2000000f;1e-9;
        "carrying the book's own number"]};

.qt.qf.port.limits.test_the_scope_is_the_books_key_not_its_other_columns:{[t]
    / The bug this guards: if the scope were "every column that is not a
    / metric", fill_count and the un-melted metrics would join it, and
    / from there the breach identity - so a breached position that MOVED
    / would read as a new breach and alert again on every single tick.
    m:.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];
    .qunit.assertEquals[cols m;`sym`book`metric`observed;
        "the scope is exactly the book's key, so quote_qty and fill_count are not part of a measurement's identity"]};

.qt.qf.port.limits.test_measuring_needs_a_keyed_book:{[t]
    .qunit.assertThrows[.qf.port.measure[;enlist `base_qty];
        ([] sym:enlist `EURUSD; base_qty:enlist 1f);
        "*must be keyed*";
        "an unkeyed table does not say which of its columns a limit would be written against"]};

.qt.qf.port.limits.test_a_key_column_cannot_also_be_a_metric:{[t]
    .qunit.assertThrows[.qf.port.measure[.qt.qf.port.limits.mk_book[];];`sym;
        "*identifies a position rather than measuring one*";
        "policing a dimension is a category error, and it would produce a scope column colliding with itself"]};

.qt.qf.port.limits.test_measuring_names_a_column_the_book_does_not_have:{[t]
    .qunit.assertThrows[.qf.port.measure[.qt.qf.port.limits.mk_book[];];enlist `delta;
        "*book is missing required column(s) delta*";"a metric that is not there is a typo, not an empty result"]};

/ ------------------------------------------------------------- EVALUATION

.qt.qf.port.limits.test_a_position_over_its_cap_breaches:{[t]
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];.qt.qf.port.limits.mk_limits[]];
    .qunit.assertEquals[count b;2;"EURUSD at 2mm over 1mm, and USDJPY at 9mm over 5mm"];
    .qunit.assertEquals[first exec sym from b;`EURUSD;"worst first, by utilisation"];
    .qt.support.assertApprox[first exec utilisation from b;2f;1e-9;"2mm against a 1mm cap is twice the limit"]};

.qt.qf.port.limits.test_a_null_observed_on_a_limited_scope_is_refused_not_dropped:{[t]
    m:.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];
    m:update observed:0n from m where sym=`GBPUSD;
    .qunit.assertThrows[.qf.port.evaluate[;.qt.qf.port.limits.mk_limits[]];m;
        "*evaluate: 1 limited scope(s) have a null observed value*";"an unmeasured limited scope must not read as within limit"];
    / no limit on the null scope: unpoliced, harmless
    lim:select from .qt.qf.port.limits.mk_limits[] where sym<>`GBPUSD;
    .qunit.assertEquals[2;count .qf.port.evaluate[m;lim];"an unlimited null scope is not an error"]};

.qt.qf.port.limits.test_a_short_position_breaches_the_same_cap:{[t]
    / A cap is on |value|: a desk 9mm short is as far over a 5mm limit as
    / one 9mm long, and a signed comparison would police one direction.
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];.qt.qf.port.limits.mk_limits[]];
    .qt.support.assertApprox[first exec observed from b where sym=`USDJPY;-9000000f;1e-9;
        "the breach reports the signed position"];
    .qt.support.assertApprox[first exec utilisation from b where sym=`USDJPY;1.8;1e-9;
        "while the utilisation is measured on its size"]};

.qt.qf.port.limits.test_a_position_inside_its_cap_does_not_breach:{[t]
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];.qt.qf.port.limits.mk_limits[]];
    .qunit.assertEquals[count b where b[`sym]=`GBPUSD;0;"500k against a 1mm cap is not a breach"]};

.qt.qf.port.limits.test_severity_is_carried_through_untouched:{[t]
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];.qt.qf.port.limits.mk_limits[]];
    .qunit.assertEquals[first exec severity from b where sym=`USDJPY;`warn;
        "so a desk can route warnings and hard breaches differently without this module knowing what they mean"]};

.qt.qf.port.limits.test_a_limits_table_without_severity_gets_a_default:{[t]
    lim:![.qt.qf.port.limits.mk_limits[];();0b;enlist `severity];
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];lim];
    .qunit.assertEquals[distinct exec severity from b;enlist `hard;
        "severity is optional, and its absence means the strict reading rather than a null"]};

.qt.qf.port.limits.test_an_unpoliced_position_is_not_an_error:{[t]
    lim:select from .qt.qf.port.limits.mk_limits[] where sym=`EURUSD;
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];lim];
    .qunit.assertEquals[count b;1;
        "a desk does not write a limit for every pair it might ever touch, so an unlimited position is simply unpoliced"]};

.qt.qf.port.limits.test_a_limit_that_matches_nothing_is_reported:{[t]
    / Not a breach and not an error, but the only way to tell a misspelled
    / scope from a limit that is never approached.
    lim:.qt.qf.port.limits.mk_limits[],([] sym:enlist `EURCHF; book:enlist `zurich; metric:enlist `base_qty;
        cap:enlist 1000000f; severity:enlist `hard);
    u:.qf.port.unmatched_limits[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];lim];
    .qunit.assertEquals[count u;1;"the limit on a pair nobody measured"];
    .qunit.assertEquals[first exec sym from u;`EURCHF;"named, so a typo is visible"]};

.qt.qf.port.limits.test_limits_scoped_on_something_the_book_lacks_are_refused:{[t]
    .qunit.assertThrows[.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];];
        ([] venue:enlist `EBS; metric:enlist `base_qty; cap:enlist 1f);
        "*roll the book up to the level the limits are written at*";
        "a limit scoped on a column the measurements do not carry would silently match nothing"]};

.qt.qf.port.limits.test_a_desk_wide_limit_is_the_same_mechanism_at_a_coarser_scope:{[t]
    / The reason this module has no notion of hierarchy: rolling the book
    / up IS the way to police a coarser level.
    rolled:`book xkey ?[0!.qt.qf.port.limits.mk_book[];();{x!x} enlist `book;
        enlist[`base_qty]!enlist (sum;`base_qty)];
    b:.qf.port.evaluate[.qf.port.measure[rolled;enlist `base_qty];
        ([] book:enlist `london; metric:enlist `base_qty; cap:enlist 1000000f)];
    .qunit.assertEquals[count b;1;"london's 2.5mm across two pairs breaches a 1mm desk limit"];
    .qunit.assertEquals[first exec book from b;`london;"at book scope, with no pair named"]};

/ ----------------------------------------------- OTHER MODULES' TABLES

/ The business limits .qf.mkt used to check with an engine of its own (#412):
/ position notional, currency exposure and reject ratio. Each is a keyed
/ table .qf.port measures like any book - these hold that it can, on the
/ exact shape each source module produces.

/ reject_ratio_by's own output, rather than a hand-built table - a fixture
/ would pass even if the two shapes had diverged.
.qt.qf.port.limits.mk_reject_ratios:{[]
    reqs:([] time:2026.09.15D10:00:00.000000000 2026.09.15D10:30:00.000000000 2026.09.15D11:00:00.000000000 2026.09.15D11:30:00.000000000;
            sym:`EURUSD`EURUSD`GBPUSD`GBPUSD;
            reject:1001b;
            size:4#1000000f);
    .qf.exec.reject_ratio_by[reqs;2026.09.15D00:00:00.000000000;2026.09.16D00:00:00.000000000;0Nn;enlist `sym;`count]}

.qt.qf.port.limits.test_a_qpos_book_is_policed_as_it_stands:{[t]
    / .qf.port keys its book on sym, so it needs no reshaping to be measured.
    pos:.qf.port.apply_fill[.qf.port.empty_book[];`EURUSD;1500000;1.1000;-1];
    b:.qf.port.evaluate[.qf.port.measure[pos;enlist `qty];
        ([] sym:enlist `EURUSD; metric:enlist `qty; cap:enlist 1000000f)];
    .qunit.assertEquals[count b;1;"1.5mm short is over a 1mm cap on its size"];
    .qt.support.assertApprox[first b`observed;-1500000f;1e-9;"the breach reports the signed position"]};

.qt.qf.port.limits.test_a_currency_exposure_breaches_on_its_magnitude:{[t]
    / ccy_exposure_in's shape, keyed on the currency it reports.
    exposure:([] ccy:`EUR`USD; amount:1000000 -1412500f; reporting_ccy:`USD`USD; reporting_amount:1085000 -1412500f);
    b:.qf.port.evaluate[.qf.port.measure[`ccy xkey exposure;enlist `reporting_amount];
        ([] ccy:enlist `USD; metric:enlist `reporting_amount; cap:enlist 1000000f)];
    .qunit.assertEquals[b`ccy;enlist `USD;
        "USD is 1,412,500 short against a 1mm cap; EUR has no limit and is unpoliced"]};

.qt.qf.port.limits.test_a_reject_ratio_is_a_limit_like_any_other:{[t]
    / reject_ratio_by's output keyed on what it was grouped by. The cap is a
    / ratio in [0,1], matching reject_ratio's own units.
    b:.qf.port.evaluate[.qf.port.measure[`sym xkey .qt.qf.port.limits.mk_reject_ratios[];enlist `reject_ratio];
        ([] sym:`EURUSD`GBPUSD; metric:2#`reject_ratio; cap:0.20 0.90)];
    .qunit.assertEquals[b`sym;enlist `EURUSD;
        "0.5 over EURUSD's 0.20 cap breaches; the same 0.5 under GBPUSD's 0.90 does not"]};

/ ------------------------------------------------------------- THROTTLING

.qt.qf.port.limits.test_the_first_breach_alerts:{[t]
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];.qt.qf.port.limits.mk_limits[]];
    r:.qf.port.throttle[.qf.port.no_alerts[];b;2026.01.01D09:00:00;0D00:05];
    .qunit.assertEquals[count r`alerts;2;"nothing has been alerted yet, so both go out"]};

.qt.qf.port.limits.test_the_same_breach_does_not_alert_again_inside_the_period:{[t]
    / Why this exists: a breach is a STATE, not an event. Without
    / throttling the desk gets one alert per timer tick until someone
    / trades out of the position, and stops reading them.
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];.qt.qf.port.limits.mk_limits[]];
    r:.qf.port.throttle[.qf.port.no_alerts[];b;2026.01.01D09:00:00;0D00:05];
    r2:.qf.port.throttle[r`state;b;2026.01.01D09:01:00;0D00:05];
    .qunit.assertEmpty[r2`alerts;"a minute later, the same two breaches are still quiet"]};

.qt.qf.port.limits.test_a_breach_alerts_again_once_the_period_has_passed:{[t]
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];.qt.qf.port.limits.mk_limits[]];
    r:.qf.port.throttle[.qf.port.no_alerts[];b;2026.01.01D09:00:00;0D00:05];
    r2:.qf.port.throttle[r`state;b;2026.01.01D09:06:00;0D00:05];
    .qunit.assertEquals[count r2`alerts;2;"six minutes on, a standing breach is worth saying again"]};

.qt.qf.port.limits.test_a_breach_that_moves_is_still_the_same_breach:{[t]
    / The identity is the scope and the metric, never the observed value -
    / otherwise every tick that moved a breached position would look like
    / a new breach and defeat the throttle entirely.
    m:.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];
    b:.qf.port.evaluate[m;.qt.qf.port.limits.mk_limits[]];
    r:.qf.port.throttle[.qf.port.no_alerts[];b;2026.01.01D09:00:00;0D00:05];
    worse:.qf.port.evaluate[update observed:observed*1.5 from m;.qt.qf.port.limits.mk_limits[]];
    r2:.qf.port.throttle[r`state;worse;2026.01.01D09:01:00;0D00:05];
    .qunit.assertEmpty[r2`alerts;
        "the position got worse, but it is the same limit on the same scope and was alerted a minute ago"]};

.qt.qf.port.limits.test_one_breach_does_not_silence_another:{[t]
    b:.qf.port.evaluate[.qf.port.measure[.qt.qf.port.limits.mk_book[];enlist `base_qty];.qt.qf.port.limits.mk_limits[]];
    first_only:1#b;
    r:.qf.port.throttle[.qf.port.no_alerts[];first_only;2026.01.01D09:00:00;0D00:05];
    r2:.qf.port.throttle[r`state;b;2026.01.01D09:01:00;0D00:05];
    .qunit.assertEquals[count r2`alerts;1;"the other pair had not been alerted, so it goes out on its own"];
    .qunit.assertEquals[first exec sym from r2`alerts;`USDJPY;"and it is the one that had not been seen"]};

.qt.qf.port.limits.test_no_breaches_is_not_an_alert:{[t]
    r:.qf.port.throttle[.qf.port.no_alerts[];0#.qt.qf.port.limits.mk_limits[];2026.01.01D09:00:00;0D00:05];
    .qunit.assertEmpty[r`alerts;"nothing breached, nothing to say"];
    .qunit.assertEquals[r`state;.qf.port.no_alerts[];"and no state to carry"]};

/ #3201: identity rendered each value with .Q.s1, which cuts at the console
/ width - two books sharing their first 80 characters had one identity, and
/ the first one's alert silenced the second's.
.qt.qf.port.limits.test_long_scope_names_keep_distinct_identities:{[t]
    s:`$(90#"x"),/:("_desk_A";"_desk_B");
    br:([] book:s; metric:2#`base_qty; observed:2#2e6; cap:2#1e6);
    .qunit.assertEquals[count distinct .qf.port.identity select book, metric from br;2;"two books, two identities"];
    r1:.qf.port.throttle[.qf.port.no_alerts[];1#br;2026.01.01D09:00;0D00:05];
    r2:.qf.port.throttle[r1`state;1_br;2026.01.01D09:01;0D00:05];
    .qunit.assertEquals[count r2`alerts;1;"desk B's first breach alerts although desk A's has just alerted"]};

/ #3266: limits scoped on a column the measurements lack were a bare column
/ error from unmatched_limits, where evaluate names the scope.
.qt.qf.port.limits.test_unmatched_limits_names_a_scope_the_measurements_lack:{[t]
    m:.qf.port.measure[.qf.port.rollup[.qt.qf.port.limits.mk_book[];`sym];`base_qty];
    .qunit.assertThrows[.qf.port.unmatched_limits[m;];.qt.qf.port.limits.mk_limits[];
        "unmatched_limits: limits are scoped on book, which the measurements do not carry*";"as evaluate says it"];
    .qunit.assertThrows[.qf.port.evaluate[m;];.qt.qf.port.limits.mk_limits[];
        "evaluate: limits are scoped on book, which the measurements do not carry*";"evaluate keeps its words"]};

/ #3401 QUANT3-9: #3201 moved symbols off .Q.s1, but a string scope still went
/ through it and was cut at the console width, so two long book names shared
/ one identity.
.qt.qf.port.limits.test_long_string_scope_names_keep_distinct_identities:{[t]
    s:(100#"x"),/:("_desk_A";"_desk_B");
    br:([] book:s; metric:2#`base_qty; observed:2#2e6; cap:2#1e6);
    .qunit.assertEquals[count distinct .qf.port.identity select book, metric from br;2;"two books, two identities"];
    r1:.qf.port.throttle[.qf.port.no_alerts[];1#br;2026.01.01D09:00;0D00:05];
    r2:.qf.port.throttle[r1`state;1_br;2026.01.01D09:01;0D00:05];
    .qunit.assertEquals[count r2`alerts;1;"desk B's first breach alerts although desk A's has just alerted"]};

/ #3538 QL-2: an extra measured column (time) joined the breach identity, so the same breach alerted on every tick.
.qt.qf.port.limits.test_an_extra_measured_column_does_not_defeat_the_throttle:{[t]
    lim:([] sym:enlist `EURUSD; metric:enlist `base_qty; cap:enlist 1e6);
    m:{([] time:enlist x; sym:enlist `EURUSD; metric:enlist `base_qty; observed:enlist 2e6)};
    b1:.qf.port.evaluate[m 2026.01.01D09:00:00;lim];
    .qunit.assertEquals[cols b1;`sym`metric`observed`cap`severity`utilisation;"evaluate returns its documented columns only"];
    r1:.qf.port.throttle[.qf.port.no_alerts[];b1;2026.01.01D09:00:00;0D00:05];
    r2:.qf.port.throttle[r1`state;.qf.port.evaluate[m 2026.01.01D09:00:01;lim];2026.01.01D09:00:01;0D00:05];
    .qunit.assertEquals[(count r1`alerts;count r2`alerts;count r2`state);1 0 1;"one alert, the next tick quiet, state does not grow"]};

/ #3538 QL-7: two breaches with one identity in a batch both alerted and duplicated the state key.
.qt.qf.port.limits.test_one_identity_twice_in_a_batch_alerts_once:{[t]
    br:([] sym:2#`EURUSD; metric:2#`base_qty; observed:2e6 3e6; cap:2#1e6);
    r:.qf.port.throttle[.qf.port.no_alerts[];br;2026.01.01D09:00:00;0D00:05];
    .qunit.assertEquals[(count r`alerts;count key r`state);1 1;"one alert, one state key"];
    .qunit.assertEquals[first exec observed from r`alerts;2e6;"the first row"]};

/ Q1: a limit written coarser than the measurement was applied to each finer row, so a desk over its cap in total passed.
.qt.qf.port.limits.test_a_limit_coarser_than_the_measurement_is_refused:{[t]
    m:([] desk:`A`A; sym:`EURUSD`USDJPY; metric:`delta`delta; observed:60 60f);
    l:([] desk:enlist `A; metric:enlist `delta; cap:enlist 100f);
    .qunit.assertThrows[.qf.port.evaluate[;l];m;"*roll the book up*";"measured rows finer than the limit are refused, not compared one by one"]};

.qt.qf.port.limits.test_throttle_reads_a_keyed_breach_table_as_its_rows:{[t]
    b:`sym xkey ([] sym:enlist `EURUSD; metric:enlist `base_qty; observed:enlist 2e6; cap:enlist 1e6);
    .qunit.assertEquals[count (.qf.port.throttle[.qf.port.no_alerts[];b;2026.01.01D09:00:00.000000000;0D00:05])`alerts;1;"a keyed breach table alerts once"]};
