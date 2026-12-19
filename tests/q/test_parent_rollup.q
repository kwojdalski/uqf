/ test_parent_rollup.q - a parent's children rolled up (.qt.qf.exec.parent_rollup, #3092).
/ .
/ The answers come from the SOURCE of the flow, not from the lifecycle table under test: the quantity filled
/ and the VWAP of a parent are what the fills crypto_trades would hold for its children sum to, which the
/ synthetic source wrote before any lifecycle existed.

/ The lifecycle rows of n parents' reports, as the state machine ends them.
.qt.qf.exec.parent_rollup.lifecycle:{[n]
    ev:.qt.fixture.dropcopy.events n;
    (.qpipe.transform.order_lifecycle.apply[.qpipe.transform.order_lifecycle.fresh[];ev])`done}

.qt.qf.exec.parent_rollup.test_a_parent_is_its_children_counted_and_summed:{[t]
    lc:.qt.qf.exec.parent_rollup.lifecycle 1;
    r:.qf.exec.parent_rollup lc;
    ev:.qt.fixture.dropcopy.events 1;
    trades:.qpipe.job.dropcopy_synth.fills ev;
    .qunit.assertEquals[count r;1;"one parent"];
    .qunit.assertEquals[cols r;.qf.exec.parent_rollup_cols;"the declared columns, in order"];
    .qunit.assertEquals[(r`n_orders;r`n_filled;r`n_canceled;r`n_rejected;r`n_expired;r`n_open;r`n_fills);(enlist 4;enlist 2;enlist 1;enlist 1;enlist 0;enlist 0;enlist 4);"how the four children ended"];
    .qunit.assertTrue[.qt.support.approx[1e-12;first r`filled_qty;sum trades`size];"what they filled is what crypto_trades holds"];
    .qunit.assertTrue[.qt.support.approx[1e-9;first r`vwap;(trades`size) wavg trades`price];"at the volume-weighted price of those fills"];
    .qunit.assertTrue[.qt.support.approx[1e-12;first r`order_qty;0.4];"out of the 0.4 the parent asked for, the rejected child's slice included"]};

.qt.qf.exec.parent_rollup.test_each_parent_is_its_own_row:{[t]
    lc:.qt.qf.exec.parent_rollup.lifecycle 2;
    r:.qf.exec.parent_rollup lc;
    .qunit.assertEquals[asc r`parent_id;((.qt.fixture.dropcopy.id "P00000000");(.qt.fixture.dropcopy.id "P00000001"));"two parents"];
    .qunit.assertEquals[r`n_orders;2#4;"four children each"];
    .qunit.assertTrue[.qt.support.approx[1e-12;sum r`order_qty;0.4+0.5];"the quantities are each parent's own"]};

.qt.qf.exec.parent_rollup.test_an_open_row_is_replaced_by_the_orders_end:{[t]
    lc:.qt.qf.exec.parent_rollup.lifecycle 1;
    opened:update final_status:`open, done_time:0Np, filled_qty:0f, n_fills:0 from lc where cl_ord_id~\:(.qt.fixture.dropcopy.id "C0-0");
    mixed:opened,lc;
    r:.qf.exec.parent_rollup mixed;
    .qunit.assertEquals[(r`n_orders;r`n_open;r`n_filled);(enlist 4;enlist 0;enlist 2);"the order that was open and then filled is one order, filled"];
    still:.qf.exec.parent_rollup lc,opened;
    .qunit.assertEquals[(still`n_orders;still`n_open);(enlist 4;enlist 1);"read in the other order, the open row is the latest: still open"]};

.qt.qf.exec.parent_rollup.test_a_child_with_no_parent_belongs_to_none:{[t]
    lc:.qt.qf.exec.parent_rollup.lifecycle 1;
    orphan:update parent_id:enlist "", cl_ord_id:enlist "ORPHAN" from 1#lc;
    .qunit.assertEquals[.qf.exec.parent_rollup lc,orphan;.qf.exec.parent_rollup lc;"an empty parent_id is not a parent"]};

.qt.qf.exec.parent_rollup.test_a_parent_that_filled_nothing_has_no_vwap:{[t]
    lc:select from .qt.qf.exec.parent_rollup.lifecycle 1 where final_status=`rejected;
    r:.qf.exec.parent_rollup lc;
    .qunit.assertEquals[(r`n_orders;r`n_rejected;r`filled_qty);(enlist 1;enlist 1;enlist 0f);"one rejected child"];
    .qunit.assertTrue[null first r`vwap;"a price needs a fill"]};

.qt.qf.exec.parent_rollup.test_no_lifecycle_rows_give_an_empty_rollup_of_the_same_shape:{[t]
    r:.qf.exec.parent_rollup 0#.qt.qf.exec.parent_rollup.lifecycle 1;
    .qunit.assertEquals[(count r;cols r);(0;.qf.exec.parent_rollup_cols);"empty, with its columns"]};

.qt.qf.exec.parent_rollup.test_last_done_is_null_while_every_child_is_still_open:{[t]
    / #3200: q's max of no done_time is -0Wp, which is not null - a parent with only open children read as done in 1707
    lc:([] venue:`a`a; cl_ord_id:("c1";"c2"); parent_id:("P";"P"); order_qty:1 1f; filled_qty:0 0f; avg_px:0n 0n; n_fills:0 0;
        final_status:`open`open; created_time:2#2026.10.09D10:00:00.000000000; done_time:2#0Np);
    r:.qf.exec.parent_rollup lc;
    .qunit.assertTrue[null first r`last_done;"no child ended: no last done time"];
    .qunit.assertEquals[type r`last_done;12h;"still a timestamp column"];
    ended:update final_status:`canceled`open, done_time:(2026.10.09D10:01:00.000000000;0Np) from lc;
    .qunit.assertEquals[first (.qf.exec.parent_rollup ended)`last_done;2026.10.09D10:01:00.000000000;"the latest of the children that ended"]};

.qt.qf.exec.parent_rollup.test_a_parent_whose_children_have_no_created_time_has_a_null_first_created:{[t]
    lc:([] venue:2#`a; cl_ord_id:("1";"2"); parent_id:2#enlist "p"; final_status:`open`filled; n_fills:0 1; order_qty:1 1f; filled_qty:0 1f; avg_px:0n 1.1; created_time:2#0Np; done_time:0Np,2026.09.17D10:00);
    r:.qf.exec.parent_rollup lc;
    .qunit.assertEquals[r`first_created;enlist 0Np;"a missing time is null, not 0Wp"];
    .qunit.assertEquals[r`last_done;enlist 2026.09.17D10:00:00.000000000;"the done time is read"];
    stamped:.qf.exec.parent_rollup update created_time:2026.09.17D09:00:00.000000000 2026.09.17D09:30 from lc;
    .qunit.assertEquals[stamped`first_created;enlist 2026.09.17D09:00:00.000000000;"a created time still counts"]};

/ Q5: a filled child with no average price was dropped from the vwap, so the other child's price stood for both fills.
.qt.qf.exec.parent_rollup.test_a_filled_child_without_a_price_makes_the_vwap_null:{[t]
    lc:([] venue:`a`a; cl_ord_id:("c1";"c2"); parent_id:("P";"P"); order_qty:1 1f; filled_qty:1 1f; avg_px:10 0n; n_fills:1 1; final_status:`filled`filled; created_time:2#2026.10.09D10:00:00; done_time:2#2026.10.09D10:01:00);
    .qunit.assertEquals[(.qf.exec.parent_rollup lc)`vwap;enlist 0n;"an unpriced fill leaves the vwap unknown"]};

/ Int quantities summed past 2^31 wrapped (#3634 r3b).
.qt.qf.exec.parent_rollup.test_int_quantities_do_not_overflow:{[t]
    lc:([] venue:`a`a; cl_ord_id:("c1";"c2"); parent_id:("P";"P"); order_qty:2#1500000000i; filled_qty:2#1500000000i; avg_px:10 20f; n_fills:1 1; final_status:`filled`filled; created_time:2#2026.10.09D10:00:00; done_time:2#2026.10.09D10:01:00);
    r:.qf.exec.parent_rollup lc;
    .qunit.assertEquals[(r`order_qty;r`filled_qty);(enlist 3e9;enlist 3e9);"sums are exact"]};
