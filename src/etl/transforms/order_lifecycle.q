/ order_lifecycle.q - the child-order state machine (.qpipe.transform.order_lifecycle, #3092),
/ shared by the live job order_lifecycle and its HDB twin hdb_order_lifecycle_backfill, so the
/ two are the same code and can only differ in what they are fed.
/ .
/ ONE ORDER IS A CHAIN OF CLORDIDS. A replace gives an order a new ClOrdID and names the old
/ one in OrigClOrdID, so the machine keeps an ALIAS from every ClOrdID an order has had to the
/ order's first, and a report is applied to the order its ClOrdID (or, for a replace, its
/ OrigClOrdID) leads to. An id is scoped by venue: two venues may reuse one.
/ .
/ THE STATES. pending_new, new, partially_filled, pending_cancel are WORKING; filled, canceled,
/ rejected, expired are TERMINAL. A report moves an order like this:
/ .
/   pending_new     creates the order (working)
/   new             acknowledges it; creates the order if nothing came before it
/   partial_fill, fill, trade   add a fill; fill, an OrdStatus of filled, or fills reaching the order's quantity end it -
/                   the last, because FIX's OrdStatus precedence reports a completing fill as pending_cancel; never while
/                   the report says pending_replace, as the replace may raise the quantity the fills are measured against
/   replaced, restated   the quantity and limit are the report's, and a replace's new ClOrdID joins the chain; one that cuts
/                   the quantity to what has filled (or says filled) ends the order filled
/   trade_cancel, trade_correct   a bust removes a fill, a correction changes one: the order's filled quantity and
/                   average price become the report's CumQty and AvgPx, as FIX restates them. Of a WORKING order only:
/                   an ended order's row is published once, so a bust or correction after its end is fill_after_terminal
/   done_for_day, stopped, suspended, calculated   change no state
/   order_status    changes no state, except that one saying filled of an order whose fills already reach its quantity ends it
/                   (the report that stands in for a replace refused after the order filled)
/   pending_cancel  working, waiting for the venue; pending_replace too, without changing its state - both name the
/                   order in OrigClOrdID (41) and their own request in ClOrdID (11)
/   canceled, expired, rejected   end it; a reject is an order's own only before its ack
/ .
/ ILLEGAL TRANSITIONS ARE FLAGGED, NEVER FIXED. The machine applies what a report says when applying
/ it keeps the totals true (a fill is a fill, even before an ack), and REFUSES to apply what cannot
/ be applied (a second report of an ExecID, a fill after the order ended). Either way the violation
/ is named, returned and counted on the order's row. The names:
/ .
/   duplicate_exec_id    the same ExecID reported twice (the second is ignored)
/   fill_without_qty     a fill with no last_qty or last_px, or one not positive and finite, price or quantity (ignored)
/   bad_correction       a bust or correction of an order with no fill, or with no finite CumQty and AvgPx (ignored)
/   fill_before_ack      a fill while the order had not been acknowledged (applied); the ack that follows is still its first
/   cum_qty_decreased    CumQty lower than the last report's (applied)
/   fill_qty_mismatch    CumQty is not the sum of the fills' last_qty (applied)
/   overfill             more filled than the order's quantity, when a report stated one (applied)
/   duplicate_ack        a second `new`, or a `pending_new` for an order already held (ignored)
/   duplicate_replace    a replace to a ClOrdID the order already has: the same replace again (ignored)
/   reject_after_ack     a reject of an order already acknowledged (ignored)
/   bad_replace          a replace whose OrigClOrdID is on no order the machine holds (ignored)
/   replace_to_known_id  a replace to a ClOrdID another order already holds, which one id cannot name twice (ignored)
/   unknown_order        a report, other than one that creates an order, for an order it does not hold (ignored)
/   fill_after_terminal, event_after_terminal   a report for an order that already ended (ignored)
/ .
/ An ended order stays in the machine's state, so a report arriving after it is recognized for
/ what it is; the job drops the ended orders at each end of day, and its snapshot carries none (#3429).
/ .
/ CHAINS AND FILL IDS ARE TEXT. `chain` (every ClOrdID) and `fill_ids` (every ExecID) are comma-joined strings, the
/ columns order_open and order_lifecycle persist; an id is joined percent-encoded (a comma as %2C, a percent as %25), so
/ a comma inside a FIX tag 11 or 17 - a free string - splits back to the id it was, whatever the batch boundaries (#3429).
/ An id with neither is joined as it is, so a state written before reads the same.
/ .
/ REPORTS ARE APPLIED IN THE ORDER GIVEN. The orders' own reports must arrive in order; reports
/ of different orders may interleave. An order's chain alias is rebuilt from the state's `chain`
/ column on each call, so the state alone is what a restart needs.

\d .

/ The tolerance a quantity comparison allows: the quantities are floats built by arithmetic.
.qpipe.transform.order_lifecycle.tol:1e-9

/ The states an order ends in.
.qpipe.transform.order_lifecycle.terminal:`filled`canceled`rejected`expired

/ The columns of a published row: order_lifecycle's, without the plant's stamp.
.qpipe.transform.order_lifecycle.published:(cols .qetl.plant.published `order_lifecycle)

/ The columns the machine keeps for each order: order_open's, without the plant's stamp and the carry's high-water mark.
.qpipe.transform.order_lifecycle.kept:(cols .qetl.plant.published `order_open) except `carried_to

/ The machine's state with no orders, keyed by `okey.
/ @return an empty keyed table
/ @eg count .qpipe.transform.order_lifecycle.fresh[]  ->  0
.qpipe.transform.order_lifecycle.fresh:{[] `okey xkey .qetl.plant.columns[`order_open;.qpipe.transform.order_lifecycle.kept]}

/ The key of an order: its venue and ClOrdID as one symbol.
/ @param venue the venue
/ @param cl the ClOrdID, a string
/ @return a symbol
/ @eg .qpipe.transform.order_lifecycle.okey[`xsim;"C1"]  ->  `$"xsim|C1"
.qpipe.transform.order_lifecycle.okey:{[venue;cl] `$string[venue],"|",cl}

/ An id as a chain or fill_ids holds it: a comma (the separator) and a percent (the escape) percent-encoded (#3429).
/ @param id an id, a string
/ @return a string
/ @eg .qpipe.transform.order_lifecycle.encode_id "C2,X"  ->  "C2%2CX"
.qpipe.transform.order_lifecycle.encode_id:{[id] ssr[ssr[(),id;"%";"%25"];",";"%2C"]}

/ The ids a chain or fill_ids holds, decoded (#3429): none for an empty string.
/ @param s a comma-joined string of encoded ids
/ @return a list of strings
/ @eg .qpipe.transform.order_lifecycle.ids "C1,C2%2CX"  ->  ("C1";"C2,X")
.qpipe.transform.order_lifecycle.ids:{[s] $[count s; {[x] ssr[ssr[x;"%2C";","];"%25";"%"]} each "," vs s; ()]}

/ Private: a chain or fill_ids with one more id joined on.
/ @private
.qpipe.transform.order_lifecycle.join_id:{[s;id] e:.qpipe.transform.order_lifecycle.encode_id id; $[count s; s,",",e; e]}

/ Private: whether a chain or fill_ids holds an id.
/ @private
/ Compared encoded, so no id is decoded: an encoded id holds no comma, and the split is the ids' own.
.qpipe.transform.order_lifecycle.holds_id:{[s;id] $[count s; any (.qpipe.transform.order_lifecycle.encode_id id)~/:"," vs s; 0b]}

/ Every ClOrdID the state's orders have had, each mapped to its order's key.
/ @param state the machine's state
/ @return a dict of symbol -> symbol
/ @eg .qpipe.transform.order_lifecycle.aliases .qpipe.transform.order_lifecycle.fresh[]
.qpipe.transform.order_lifecycle.aliases:{[state]
    if[0=count state; :(`symbol$())!`symbol$()];
    t:0!state;
    / a chain of one id with nothing encoded names its own key: only the others are split (the cost of every batch, #3092)
    m:any each t[`chain] in\: ",%";
    c:t where m;
    ks:{[v;c] .qpipe.transform.order_lifecycle.okey[v] each .qpipe.transform.order_lifecycle.ids c}'[c`venue;c`chain];
    ((t[`okey] where not m),(,/) ks)!(t[`okey] where not m),(,/) (count each ks)#'c`okey}

/ A new order's row from the report that created it.
/ @param e the report, a dict of order_events' columns
/ @param status the order's state once created
/ @return a dict of the machine's columns
/ @private
.qpipe.transform.order_lifecycle.create:{[e;status]
    k:.qpipe.transform.order_lifecycle.okey[e`venue;e`cl_ord_id];
    `okey`venue`sym`order_id`cl_ord_id`parent_id`side`order_qty`price`created_time`ack_time`first_fill_time`last_fill_time`done_time`status`filled_qty`avg_px`n_fills`n_replaces`reject_reason`fill_ids`violations`chain`cum_qty!(
        k;e`venue;e`sym;e`order_id;e`cl_ord_id;e`parent_id;e`side;e`order_qty;e`price;e`source_time;0Np;0Np;0Np;0Np;status;0f;0f;0;0;"";"";0;.qpipe.transform.order_lifecycle.encode_id e`cl_ord_id;0f)}

/ Private: whether the order has filled what it was for (an order no report stated a quantity for never has).
/ @private
.qpipe.transform.order_lifecycle.complete:{[o] (0<o`filled_qty) and (not null o`order_qty) and (o`filled_qty)>=(o`order_qty)-.qpipe.transform.order_lifecycle.tol}

/ Private: the order's row after a report ended it.
/ @private
.qpipe.transform.order_lifecycle.ended:{[o;e;status] o,`status`done_time!(status;e`source_time)}

/ Private: what one report does to the order it belongs to, and the violations it shows - before they are counted.
/ @param o the order's row, a dict
/ @param e the report, a dict
/ @return a list of the order's new row and the violations the report showed, a symbol list
/ @private
.qpipe.transform.order_lifecycle.apply_report:{[o;e]
    tol:.qpipe.transform.order_lifecycle.tol;
    x:e`exec_type;
    v:`symbol$();
    fix:x in `trade_cancel`trade_correct;
    if[(o`status) in .qpipe.transform.order_lifecycle.terminal;
        :(o;enlist $[x in `partial_fill`fill`trade`trade_cancel`trade_correct; `fill_after_terminal; `event_after_terminal])];
    if[x in `partial_fill`fill`trade;
        if[(count e`exec_id) and .qpipe.transform.order_lifecycle.holds_id[o`fill_ids;e`exec_id]; :(o;enlist `duplicate_exec_id)];
        if[(null e`last_qty) or (null e`last_px) or (0>=e`last_qty) or (0w=e`last_qty) or (0w=e`last_px) or 0>=e`last_px; :(o;enlist `fill_without_qty)];
        / not acknowledged yet: the ack is what stamps ack_time, so a fill that overtook it is seen however many fills came first
        if[null o`ack_time; v,:`fill_before_ack];
        n:(o`filled_qty)+e`last_qty;
        mean_px:(((o`filled_qty)*o`avg_px)+((e`last_qty)*e`last_px))%n;
        o:o,`filled_qty`avg_px`n_fills`last_fill_time`status!(n;mean_px;1+o`n_fills;e`source_time;`partially_filled);
        if[null o`first_fill_time; o[`first_fill_time]:e`source_time];
        o[`fill_ids]:.qpipe.transform.order_lifecycle.join_id[o`fill_ids;e`exec_id];
        / an order whose quantity no report has stated cannot be overfilled: there is nothing to exceed
        if[(not null o`order_qty) and n>(o`order_qty)+tol; v,:`overfill];
        if[(x=`fill) or ((e`ord_status)=`filled) or (.qpipe.transform.order_lifecycle.complete o) and not (e`ord_status)=`pending_replace;
            o:.qpipe.transform.order_lifecycle.ended[o;e;`filled]]];
    if[fix;
        q:e`cum_qty; p:e`avg_px;
        if[(0=o`n_fills) or (null q) or (null p) or (0>q) or (0w=q) or (0>p) or 0w=p; :(o;enlist `bad_correction)];
        o:o,`filled_qty`avg_px`n_fills!(q;p;(o`n_fills)-x=`trade_cancel);
        if[((o`status)=`partially_filled) and not .qpipe.transform.order_lifecycle.complete o;
            o:o,`status`done_time!($[0<q; `partially_filled; null o`ack_time; `pending_new; `new];0Np)];
        if[(not (o`status) in .qpipe.transform.order_lifecycle.terminal) and .qpipe.transform.order_lifecycle.complete o;
            o:.qpipe.transform.order_lifecycle.ended[o;e;`filled]]];
    if[x=`new;
        / a second ack is one after an ack_time; the first ack after a fill that overtook it is still the first
        if[not null o`ack_time; :(o;enlist `duplicate_ack)];
        o[`ack_time]:e`source_time;
        if[(o`status)=`pending_new; o[`status]:`new];
        / an ack that does not restate the quantity (38) or the limit (44) leaves the order's as they were
        if[not null e`order_qty; o[`order_qty]:e`order_qty];
        if[not null e`price; o[`price]:e`price]];
    if[x=`pending_new; :(o;enlist `duplicate_ack)];
    if[x=`pending_cancel; o[`status]:`pending_cancel];
    if[x=`replaced;
        / a replace to a ClOrdID the order already has is a report of that replace again
        if[.qpipe.transform.order_lifecycle.holds_id[o`chain;e`cl_ord_id]; :(o;enlist `duplicate_replace)];
        o:o,`n_replaces`chain!(1+o`n_replaces;.qpipe.transform.order_lifecycle.join_id[o`chain;e`cl_ord_id])];
    if[x in `replaced`restated;
        if[not null e`order_qty; o[`order_qty]:e`order_qty];
        if[not null e`price; o[`price]:e`price];
        if[((e`ord_status)=`filled) or .qpipe.transform.order_lifecycle.complete o; o:.qpipe.transform.order_lifecycle.ended[o;e;`filled]]];
    / a replace refused is no report here (an OrderCancelReject is no execution report), so an order that filled while it was pending
    / ends on a status report that says filled and finds it complete: a status that says anything else, or says filled
    / of an order whose fills are still to come, ends nothing
    if[(x=`order_status) and ((e`ord_status)=`filled) and .qpipe.transform.order_lifecycle.complete o;
        o:.qpipe.transform.order_lifecycle.ended[o;e;`filled]];
    if[x=`canceled; o:.qpipe.transform.order_lifecycle.ended[o;e;`canceled]];
    if[x=`expired; o:.qpipe.transform.order_lifecycle.ended[o;e;`expired]];
    if[x=`rejected;
        if[not (o`status)=`pending_new; :(o;enlist `reject_after_ack)];
        o:.qpipe.transform.order_lifecycle.ended[o;e;`rejected];
        o[`reject_reason]:e`text];
    / the checks every report is held to
    if[not null e`cum_qty;
        / a bust lowers CumQty by design
        if[(not fix) and (e`cum_qty)<(o`cum_qty)-tol; v,:`cum_qty_decreased];
        if[tol<abs[(o`filled_qty)-e`cum_qty]; v,:`fill_qty_mismatch];
        o[`cum_qty]:e`cum_qty];
    (o;v)}

/ Apply one report to the order it belongs to, and count what it showed on the order's row.
/ .
/ Every violation is counted, the ones of a report refused as much as the ones of a report applied - except on an
/ order that had already ended, whose row was published when it ended and is not published again.
/ @param o the order's row, a dict
/ @param e the report, a dict
/ @return a list of the order's new row and the violations the report showed, a symbol list
/ @private
.qpipe.transform.order_lifecycle.apply_one:{[o;e]
    r:.qpipe.transform.order_lifecycle.apply_report[o;e];
    n:r 0;
    if[not (o`status) in .qpipe.transform.order_lifecycle.terminal; n[`violations]:(n`violations)+count r 1];
    (n;r 1)}

/ The batch being applied, amended in place by step: a dict carried through `over` was copied whole by every
/ report, which made a batch's cost grow with the square of the orders it held. apply sets and clears them.
/ @private
.qpipe.transform.order_lifecycle.w_state:()
.qpipe.transform.order_lifecycle.w_alias:()
.qpipe.transform.order_lifecycle.w_done:()
.qpipe.transform.order_lifecycle.w_viol:()

/ Private: note a violation a report showed.
/ @private
.qpipe.transform.order_lifecycle.note:{[e;name] .qpipe.transform.order_lifecycle.w_viol,:enlist `exec_id`cl_ord_id`name!(e`exec_id;e`cl_ord_id;name);}

/ One report applied to the batch being applied: find or create its order, apply it, note what it showed.
/ @param e the report
/ @return nothing: the w_ globals hold the result
/ @private
.qpipe.transform.order_lifecycle.step:{[e]
    k:.qpipe.transform.order_lifecycle.okey[e`venue;e`cl_ord_id];
    x:e`exec_type;
    replace:(x=`replaced) and 0<count e`orig_cl_ord_id;
    root:.qpipe.transform.order_lifecycle.w_alias $[replace; .qpipe.transform.order_lifecycle.okey[e`venue;e`orig_cl_ord_id]; k];
    / a cancel request carries its own ClOrdID (11) and the order in OrigClOrdID (41) - #3537 ETL-5
    if[(null root) and (x in `pending_cancel`pending_replace`canceled) and 0<count e`orig_cl_ord_id; root:.qpipe.transform.order_lifecycle.w_alias .qpipe.transform.order_lifecycle.okey[e`venue;e`orig_cl_ord_id]];
    note:.qpipe.transform.order_lifecycle.note[e];
    if[null root;
        if[replace; :note `bad_replace];
        if[not x in `pending_new`new`rejected; :note `unknown_order];
        o:.qpipe.transform.order_lifecycle.create[e;$[x=`pending_new; `pending_new; x=`new; `new; `rejected]];
        o:o,`order_qty`price!(e`order_qty;e`price);
        if[x=`new; o[`ack_time]:e`source_time];
        if[x=`rejected; o:.qpipe.transform.order_lifecycle.ended[o;e;`rejected]; o[`reject_reason]:e`text];
        `.qpipe.transform.order_lifecycle.w_state upsert o;
        .qpipe.transform.order_lifecycle.w_alias[k]:o`okey;
        if[x=`rejected; .qpipe.transform.order_lifecycle.w_done,:enlist .qpipe.transform.order_lifecycle.row o];
        :()];
    o:((enlist `okey)!enlist root),.qpipe.transform.order_lifecycle.w_state root;
    was:o`status;
    held:.qpipe.transform.order_lifecycle.w_alias k;
    / an id names one order: the map rebuilt from the state's chains cannot say which of two held it
    if[replace and (not null held) and not root=held;
        if[not was in .qpipe.transform.order_lifecycle.terminal; o[`violations]:1+o`violations; `.qpipe.transform.order_lifecycle.w_state upsert o];
        :note `replace_to_known_id];
    r:.qpipe.transform.order_lifecycle.apply_one[o;e];
    o:first r;
    note each r 1;
    / the id joins the map only when the replace was applied, as the map rebuilt from the state's chains has it
    if[replace and .qpipe.transform.order_lifecycle.holds_id[o`chain;e`cl_ord_id]; .qpipe.transform.order_lifecycle.w_alias[k]:root];
    `.qpipe.transform.order_lifecycle.w_state upsert o;
    if[(not was in .qpipe.transform.order_lifecycle.terminal) and (o`status) in .qpipe.transform.order_lifecycle.terminal; .qpipe.transform.order_lifecycle.w_done,:enlist .qpipe.transform.order_lifecycle.row o];
    }

/ A machine row as a published order_lifecycle row.
/ @param o the machine's row, a dict
/ @return a dict of order_lifecycle's columns without `time`
/ @private
.qpipe.transform.order_lifecycle.row:{[o]
    (.qpipe.transform.order_lifecycle.published)!(o`venue;o`sym;o`order_id;o`cl_ord_id;o`parent_id;o`side;o`order_qty;o`price;o`created_time;o`ack_time;o`first_fill_time;o`last_fill_time;o`done_time;o`status;o`filled_qty;o`avg_px;o`n_fills;o`n_replaces;o`reject_reason;o`fill_ids;o`violations)}

/ A list of published-row dicts as an order_lifecycle table.
/ @private
.qpipe.transform.order_lifecycle.rows:{[ds]
    if[0=count ds; :.qetl.plant.published `order_lifecycle];
    (.qetl.plant.published `order_lifecycle) upsert (,/) enlist each ds}

/ Apply a batch of order_events to the machine.
/ @param state the machine's state, as fresh gives it or a previous call returned
/ @param events order_events rows in the order they arrived: source_time, venue, sym, order_id, cl_ord_id, orig_cl_ord_id, parent_id, exec_id, exec_type, ord_status, side, order_qty, price, last_qty, last_px, cum_qty, avg_px, text
/ @return a dict of `state` (the new state), `done` (an order_lifecycle table of the orders that ended in this batch) and `violations` (a table of exec_id, cl_ord_id and name, one row per illegal transition)
/ @eg count .qpipe.transform.order_lifecycle.apply[.qpipe.transform.order_lifecycle.fresh[];.qetl.plant.published `order_events]`done  ->  0
.qpipe.transform.order_lifecycle.apply:{[state;events]
    `.qpipe.transform.order_lifecycle.w_state set state;
    `.qpipe.transform.order_lifecycle.w_alias set .qpipe.transform.order_lifecycle.aliases state;
    `.qpipe.transform.order_lifecycle.w_done`.qpipe.transform.order_lifecycle.w_viol set\: ();
    / the caller's state is shared, so the first amend copies it once: the caller's own is never changed
    .qpipe.transform.order_lifecycle.step each events;
    st:.qpipe.transform.order_lifecycle.w_state; done:.qpipe.transform.order_lifecycle.w_done; seen:.qpipe.transform.order_lifecycle.w_viol;
    `.qpipe.transform.order_lifecycle.w_state`.qpipe.transform.order_lifecycle.w_alias`.qpipe.transform.order_lifecycle.w_done`.qpipe.transform.order_lifecycle.w_viol set\: ();
    v:$[count seen; (,/) enlist each seen; ([] exec_id:(); cl_ord_id:(); name:`symbol$())];
    `state`done`violations!(st;.qpipe.transform.order_lifecycle.rows done;v)}

/ The orders still working, published as open: the end-of-day snapshot.
/ @param state the machine's state
/ @return an order_lifecycle table, final_status open, done_time null
/ @eg count .qpipe.transform.order_lifecycle.open_rows .qpipe.transform.order_lifecycle.fresh[]  ->  0
.qpipe.transform.order_lifecycle.open_rows:{[state]
    t:0!state;
    w:t where not (t`status) in .qpipe.transform.order_lifecycle.terminal;
    r:.qpipe.transform.order_lifecycle.rows .qpipe.transform.order_lifecycle.row each w;
    update final_status:`open from r}

/ The state with the orders that have ended removed: what end of day leaves for the next day.
/ @param state the machine's state
/ @return the state's working orders
/ @eg count .qpipe.transform.order_lifecycle.drop_ended .qpipe.transform.order_lifecycle.fresh[]  ->  0
.qpipe.transform.order_lifecycle.drop_ended:{[state]
    select from state where not status in .qpipe.transform.order_lifecycle.terminal}

/ Log the violations a batch showed, one WARNING each, naming the order and the report.
/ @param v violations as apply returns them: exec_id, cl_ord_id, name
/ @return nothing
/ @eg .qpipe.transform.order_lifecycle.log_violations[([] exec_id:(); cl_ord_id:(); name:`symbol$())]
.qpipe.transform.order_lifecycle.log_violations:{[v]
    if[0=count v; :()];
    {[r] .qetl.log.ch.warn[`lifecycle;"illegal order transition";`violation`cl_ord_id`exec_id!(r`name;r`cl_ord_id;r`exec_id)]} each v;
    }

/ One day of the replay: publish the open snapshot the day before ended with, apply the day's reports, keep what the
/ day published, drop what ended.
/ .
/ The day is the plant's: a report belongs to the day its `time` falls in, as it reached the live job before or after
/ that day's end, and the day ends at the plant's ROLL - the instant the stack's own calendar names (.qetl.io.plant_day_start;
/ UTC midnight with none), never UTC midnight, which is the live job's day end only for a plant that rolls there. An ended
/ row is stamped its done_time, held inside the day - a report the venue stamped before the roll that reached the plant
/ after it ends its order on the plant's next day, as it does live.
/ .
/ THE OPEN ROWS OF A DAY ARE THE NEXT DAY'S (#3208). The live job publishes a day's open rows after the plant's roll,
/ so the plant stamps them into the next day's partition. The replay puts them there too: day d publishes the orders
/ still working when the day before it ended, stamped d's first nanosecond. A twin that stamped them inside their own
/ day left a second open row for an order open at the end of D and ended on D+1, once both days were rebuilt: its own
/ in D, and the live job's in D+1, which no key of D+1's rows replaced.
/ @param first_day the first date whose rows are kept; earlier days only build the state
/ @param ev every report, sorted
/ @param pd the plant's date of each report
/ @param acc dict of `state`, `out` (a list of tables) and `ended` (the orders that ended, a list of tables)
/ @param d the date
/ @return acc after the day
/ @private
.qpipe.transform.order_lifecycle.day:{[first_day;ev;pd;acc;d]
    keep:d>=first_day;
    start:.qetl.io.plant_day_start d;
    snap:$[keep; update time:start from .qpipe.transform.order_lifecycle.open_rows acc`state; ()];
    r:.qpipe.transform.order_lifecycle.apply[acc`state;delete time from ev[where pd=d]];
    .qpipe.transform.order_lifecycle.log_violations r`violations;
    last_ns:(.qetl.io.plant_day_start d+1)-0D00:00:00.000000001;
    kept:$[keep; update time:start|last_ns&done_time from r`done; ()];
    `state`out`ended!(.qpipe.transform.order_lifecycle.drop_ended r`state;(acc`out),$[keep;(snap;kept);()];(acc`ended),enlist select venue, cl_ord_id, created_time from r`done where violations=0)}

/ The orders the last replay saw both created and ended, on any day it read, with no report that does not fit the others: venue, cl_ord_id,
/ created_time. What the twin's write may judge a stored row stale by (its `settled`): of any other order a report may be missing, and an
/ illegal transition - fills that do not add up to CumQty, a second ack - is the sign of one.
.qpipe.transform.order_lifecycle.ended_seen:select venue, cl_ord_id, created_time from .qetl.plant.shape `order_lifecycle

/ The lifecycle rows a run of reports over whole days publishes: what the live job publishes, from the same rules.
/ .
/ Reports are applied in the order the plant received them (its `time`, then their coordinates), a day of the
/ plant's at a time: the live job applies them as they arrive, and ends its day when the plant does, not when the
/ venue's clock passes midnight. Each day ends as the live job's does: the orders that ended are dropped, and the
/ orders still working are published as open in the NEXT day, where the live job's land - stamped its first
/ nanosecond, by the next day's replay (#3208). Days before the span only build the state the first day starts
/ from, and the first day publishes the open rows the day before it ended with. The last day's open rows are the
/ next window's. A window with no report at all publishes nothing: the twin is told its window by its rows, as a rolling
/ twin is, so a window must hold a report. A window with one publishes the open rows of every plant day that rolls inside it.
/ .
/ A window is a UTC day and the plant's day is cut at its roll, so a window holds the end of one plant day and the start
/ of the next: the rows published are those stamped inside [from; to), and the next window publishes the rest.
/ @param events order_events rows: time (the plant's stamp), source_time, topic, partition, offset and the machine's columns
/ @param span (from; to), the window's UTC instants: the rows whose `time` is inside it are published
/ @return order_lifecycle's columns with `time` first: an ended order's at its done_time (held inside its day), an open one's at the first nanosecond of the day after the day it was working at the end of
/ @throws error naming `time` when the events do not carry it
/ @eg count .qpipe.transform.order_lifecycle.replay[.qetl.plant.shape `order_events;2026.10.09D00:00 2026.10.10D00:00]  ->  0
.qpipe.transform.order_lifecycle.replay:{[events;span]
    shape:.qetl.plant.shape `order_lifecycle;
    if[not `time in cols events;
        '"order_lifecycle.replay: the events carry no `time` - the plant's stamp the days are cut on, as the live job's are"];
    `.qpipe.transform.order_lifecycle.ended_seen set select venue, cl_ord_id, created_time from shape;
    if[0=count events; :shape];
    ev:`time`topic`partition`offset xasc events;
    pd:.qetl.io.scoped_day_of ev`time;
    first_day:.qetl.io.scoped_day_of first span;
    / the span's own plant days too: a day whose roll falls in it publishes its open rows there even with no report in the window
    days:asc distinct pd,first_day+til 1+(.qetl.io.scoped_day_of (last span)-0D00:00:00.000000001)-first_day;
    acc:.qpipe.transform.order_lifecycle.day[first_day;ev;pd]/[`state`out`ended!(.qpipe.transform.order_lifecycle.fresh[];();());days];
    `.qpipe.transform.order_lifecycle.ended_seen set distinct (,/) acc`ended;
    / a day may publish nothing at all: its open rows are the next day's (#3208)
    parts:{x where 0<count each x} acc`out;
    if[0=count parts; :shape];
    out:`time xasc (cols shape) xcols (,/) parts;
    select from out where time>=first span, time<last span}

\d .
