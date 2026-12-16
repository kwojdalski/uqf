/ test_metrics.q - .qetl.metrics: declared counters and gauges, flushed as deltas (#3597).

/ A fresh state, one gauge declared for the test, and the sink forgotten.
.qt.qetl.metrics.setUp_fresh:{[]
    .qt.qetl.metrics.saved:(.qetl.metrics.declared;.qetl.metrics.state);
    `.qetl.metrics.declared set .qetl.metrics.declared,enlist[`depth]!enlist `gauge;
    delete from `.qetl.metrics.state;
    `.qetl.metrics.sink set (::);
    .qt.qetl.metrics.got:();}

.qt.qetl.metrics.tearDown_fresh:{[]
    `.qetl.metrics.declared set first .qt.qetl.metrics.saved;
    `.qetl.metrics.state set last .qt.qetl.metrics.saved;
    `.qetl.metrics.sink set (::);}

/ A sink that keeps what it was sent.
.qt.qetl.metrics.sink:{[rows] .qt.qetl.metrics.got,:enlist rows;}

.qt.qetl.metrics.test_an_undeclared_name_is_refused_naming_the_declared_ones:{[t]
    .qunit.assertThrows[{.qetl.metrics.inc[`j;`witheld_rows;1]};();"metrics: `witheld_rows is not declared - declared: withheld_batches, withheld_rows*";"a typo"];
    .qunit.assertThrows[{.qetl.metrics.gauge[`j;`withheld_rows;1]};();"*`withheld_rows is a counter, not a gauge";"the wrong kind"];
    .qunit.assertThrows[{.qetl.metrics.inc[`j;`depth;1]};();"*`depth is a gauge, not a counter";"the other wrong kind"];
    .qunit.assertThrows[{.qetl.metrics.inc[`j;`withheld_rows;-1]};();"metrics: a counter only goes up*";"a counter cannot go down"]};

.qt.qetl.metrics.test_a_flush_sends_the_delta_and_resets_it:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc[`j;`withheld_rows;3]; .qetl.metrics.inc[`j;`withheld_rows;4];
    .qunit.assertEquals[.qetl.metrics.flush[];1;"one series moved"];
    .qetl.metrics.inc[`j;`withheld_rows;5];
    .qetl.metrics.flush[];
    .qunit.assertEquals[.qetl.metrics.flush[];0;"nothing moved since: no row"];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[(r`delta;r`current);(7 5f;7 12f);"deltas 7 then 5, which sum to the total 12"];
    .qunit.assertEquals[.qetl.metrics.total`withheld_rows;12;"a flush leaves the total, which a seam reads"]};

.qt.qetl.metrics.test_a_gauge_sends_its_value_and_only_when_it_changed:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.gauge[`j;`depth;0];
    .qetl.metrics.flush[];
    .qetl.metrics.gauge[`j;`depth;0];
    .qunit.assertEquals[.qetl.metrics.flush[];0;"set again to the same value: no row"];
    .qetl.metrics.gauge[`j;`depth;9];
    .qetl.metrics.flush[];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[(r`current;all null r`delta);(0 9f;1b);"a first zero is sent, then the current value, never a delta"]};

.qt.qetl.metrics.test_a_flush_publishes_the_plants_columns_per_job_and_run:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc[`jb;`reordered_rows;2]; .qetl.metrics.inc[`ja;`withheld_batches;1];
    .qetl.metrics.flush[];
    r:first .qt.qetl.metrics.got;
    .qunit.assertEquals[cols r;`sym`job`run_id`name`item`delta`current;"the plant's columns after time, which the plant stamps"];
    .qunit.assertEquals[cols .qetl.plant.job_metrics;`time,cols r;"and job_metrics is exactly that"];
    .qunit.assertEquals[(`ja`jb~asc r`job;distinct r`run_id);(1b;enlist .qetl.metrics.run_id);"a row per job, all of this run"]};

.qt.qetl.metrics.test_a_failed_publish_is_sent_again_not_lost_or_doubled:{[t]
    `.qetl.metrics.sink set {[rows] '"plant down"};
    .qetl.metrics.inc[`j;`withheld_rows;3];
    .qunit.assertThrows[{.qetl.metrics.flush[]};();"plant down";"the failure reaches the timer wrapper"];
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.flush[];
    .qunit.assertEquals[(raze .qt.qetl.metrics.got)`delta;enlist 3f;"the next flush sends the whole delta, once"]};

.qt.qetl.metrics.test_a_restart_starts_its_deltas_from_zero:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc[`j;`withheld_rows;10];
    .qetl.metrics.flush[];
    delete from `.qetl.metrics.state;
    .qetl.metrics.inc[`j;`withheld_rows;2];
    .qetl.metrics.flush[];
    .qunit.assertEquals[(raze .qt.qetl.metrics.got)`delta;10 2f;"the new process counts its own 2, not 12"]};

.qt.qetl.metrics.test_outside_torq_a_flush_sends_nothing_and_keeps_nothing:{[t]
    .qetl.metrics.inc[`j;`withheld_rows;3];
    .qetl.metrics.gauge[`j;`depth;1];
    .qunit.assertEquals[.qetl.metrics.flush[];0;"no sink: nothing sent"];
    .qunit.assertEquals[count select from .qetl.metrics.state where total<>sent;0;"and nothing left pending"];
    .qunit.assertEquals[count .qetl.metrics.state;2;"the state does not grow with flushes"]};

.qt.qetl.metrics.test_the_publish_seam_counts_what_it_withholds_by_reason:{[t]
    w0:.qetl.metrics.total`withheld_batches; r0:.qetl.metrics.total`withheld_rows; c0:.qetl.metrics.total`withheld_contract;
    .qetl.job.stream.withhold[`mj;`tbl;([] a:1 2 3);"plant contract refused: x";();3];
    .qunit.assertEquals[((.qetl.metrics.total`withheld_batches)-w0;(.qetl.metrics.total`withheld_rows)-r0;(.qetl.metrics.total`withheld_contract)-c0);1 3 1;
        "one batch, three rows, counted as a contract refusal"]};

.qt.qetl.metrics.test_an_item_splits_a_counter_and_the_plain_counter_is_the_null_item:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.inc_item[`j;`markout_excluded;`no_route;2]; .qetl.metrics.inc_item[`j;`markout_excluded;`bad_side;1]; .qetl.metrics.inc_item[`j;`markout_excluded;`no_route;3];
    .qetl.metrics.inc[`j;`withheld_rows;4];
    .qetl.metrics.flush[];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[exec item!delta from r where name=`markout_excluded;`no_route`bad_side!5 1f;"deltas per item"];
    .qunit.assertEquals[exec item from r where name=`withheld_rows;enlist `;"a plain counter has the null item"];
    .qunit.assertThrows[{.qetl.metrics.inc_item[`j;`depth;`a;1]};();"*is a gauge, not a counter";"an item does not change the kind"]};

.qt.qetl.metrics.test_a_gauge_keeps_a_value_per_item:{[t]
    `.qetl.metrics.sink set .qt.qetl.metrics.sink;
    .qetl.metrics.gauge_item[`j;`depth;`a;1]; .qetl.metrics.gauge_item[`j;`depth;`b;2];
    .qetl.metrics.flush[];
    r:raze .qt.qetl.metrics.got;
    .qunit.assertEquals[exec item!current from r;`a`b!1 2f;"one series each"]};
