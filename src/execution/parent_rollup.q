/ parent_rollup.q - a parent order's children rolled up (.qf.exec, #3092): how many, how much filled, at what
/ average price, and how they ended.
/ .
/ The input is the child-order lifecycle table (order_lifecycle: one row per child, linked to its parent by
/ parent_id). The parent's own record is not read here: this is what the CHILDREN did, so it holds whether or
/ not the parent is known to anyone else. The benchmarks of a parent (benchmarks_parent.q) take the fills
/ and the parent's own table; this takes the lifecycle.

\d .

/ The columns of a parent rollup, in order: the parent, its children by how they ended, the quantities and the price.
.qf.exec.parent_rollup_cols:`parent_id`n_orders`n_filled`n_canceled`n_rejected`n_expired`n_open`n_fills`order_qty`filled_qty`vwap`first_created`last_done

/ One row per parent: its child orders counted by how they ended, the quantity asked and filled, and the volume-weighted average fill price.
/ .
/ An order appears in the lifecycle table once when it ends and, if it was working at the end of a day,
/ also as an open row for each such day. Only an order's LATEST row counts, so a row that ended replaces
/ the open ones before it: rows are read in the order given, which is time order for a table as published.
/ A child with no parent_id (empty) belongs to no parent and is not counted. `order_qty` is what the children asked
/ of the venue, rejected ones included, and `vwap` weights each child's average price by what it filled, so it is
/ null for a parent that filled nothing. `last_done` is the latest done_time of the children that ended, null when
/ none has (q's max of no times is -0Wp, which is not null and passed for a time, #3200); `first_created` likewise null when no child has a
/ created_time (q's min of no times is 0Wp).
/ @param lc the lifecycle table: venue, cl_ord_id, parent_id, order_qty, filled_qty, avg_px, n_fills, final_status, created_time, done_time
/ @return a table of .qf.exec.parent_rollup_cols, one row per parent
/ @eg exec n_orders from .qf.exec.parent_rollup[([] venue:`a`a; cl_ord_id:("c1";"c2"); parent_id:("P";"P"); order_qty:1 1f; filled_qty:1 0.5; avg_px:10 20f; n_fills:1 1; final_status:`filled`canceled; created_time:2#2026.10.09D10:00:00; done_time:2#2026.10.09D10:01:00)]  ->  enlist 2
/ @eg exec vwap from .qf.exec.parent_rollup[([] venue:`a`a; cl_ord_id:("c1";"c2"); parent_id:("P";"P"); order_qty:1 1f; filled_qty:1 0.5; avg_px:10 20f; n_fills:1 1; final_status:`filled`canceled; created_time:2#2026.10.09D10:00:00; done_time:2#2026.10.09D10:01:00)]  ->  enlist 40%3
.qf.exec.parent_rollup:{[lc]
    latest:0!select by venue,cl_ord_id from lc;
    kids:select from latest where 0<count each parent_id;
    if[0=count kids;
        :flip .qf.exec.parent_rollup_cols!(();`long$();`long$();`long$();`long$();`long$();`long$();`long$();`float$();`float$();`float$();`timestamp$();`timestamp$())];
    kids:update pid:`$parent_id, order_qty:"f"$order_qty, filled_qty:"f"$filled_qty from kids;  / float: int quantities overflow their sums
    r:0!select parent_id:first parent_id, n_orders:count i, n_filled:sum `long$final_status=`filled, n_canceled:sum `long$final_status=`canceled,
        n_rejected:sum `long$final_status=`rejected, n_expired:sum `long$final_status=`expired, n_open:sum `long$final_status=`open, n_fills:sum n_fills,
        order_qty:sum order_qty, filled_qty:sum filled_qty, vwap:(filled_qty wavg avg_px;0n) any (filled_qty>0)&null avg_px, first_created:min created_time, last_done:max done_time by pid from kids;
    r:update first_created:?[first_created=0Wp;0Np;first_created], last_done:?[last_done=-0Wp;0Np;last_done] from r;
    .qf.exec.parent_rollup_cols#r}

\d .
