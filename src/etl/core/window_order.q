/ window_order.q - the order a bounded run does its windows in (.qetl.window_order, #3456).
/ .
/ Oldest first unless the run says newest_first. Coverage decides WHICH windows are left (#1648),
/ so either order completes a range, and one may finish what the other began. What the order does
/ decide is here, so that no caller reasons about direction for itself:
/ .
/   arrange     the plan, newest window first
/   cursor      how far a run has got: the end of the last window done going forward, its START
/               going back - everything from the cursor to the range's end has been attempted
/   advances    whether a cursor moved the way the run goes
/   flush_upto  what may be finished after a window. Going forward, the days before its end: the
/               run never returns to them. Going back, EVERYTHING written so far: the run is about
/               to return to this very day, so waiting until it is whole would hide the newest
/               hours - the reason to go back at all - until the oldest are in
/   stamped     the run specification a checkpoint is saved under, naming a run that goes back
/ .
/ THE COST of newest_first with windows shorter than a day: a day is sorted again after each of
/ its windows, and is queryable while it holds only its newest hours. Coverage says which.

\d .

/ The orders, and the one a run has when it names none.
.qetl.window_order.known:`oldest_first`newest_first
.qetl.window_order.default:`oldest_first

/ Refuse what is not an order, naming the ones that are.
/ @param o the candidate, a symbol
/ @return the order
/ @throws error naming the orders
/ @eg .qetl.window_order.require `newest_first  ->  `newest_first
.qetl.window_order.require:{[o]
    if[not o in .qetl.window_order.known;
        '"window_order must be one of ",(", " sv string .qetl.window_order.known)," - not ",string o];
    o}

/ The order in force: window_order in config, UQF_WINDOW_ORDER, or `uqs job backfill --window-order`.
/ @return the order, a symbol
/ @throws error when the setting is not an order
/ @eg .qetl.window_order.current[]  ->  `oldest_first
.qetl.window_order.current:{[]
    v:.qetl.cfg.raw `window_order;
    $[count v; .qetl.window_order.require `$lower v; .qetl.window_order.default]}

/ Does this run go from its newest window to its oldest?
/ @return a boolean
/ @eg .qetl.window_order.is_newest_first[]  ->  0b
.qetl.window_order.is_newest_first:{[] `newest_first~.qetl.window_order.current[]}

/ The planned windows in the order the run does them. The windows themselves are the same either way.
/ @param windows the windows, oldest first
/ @return the same windows, in this run's order
/ @eg count .qetl.window_order.arrange ([] range_from:2026.09.01D00:00 2026.09.02D00:00; range_to:2026.09.02D00:00 2026.09.03D00:00)  ->  2
.qetl.window_order.arrange:{[windows] $[.qetl.window_order.is_newest_first[]; reverse windows; windows]}

/ How far a run has got once it has done a window.
/ @param from_ts the window's start
/ @param to_ts the window's end, exclusive
/ @return the cursor
/ @eg .qetl.window_order.cursor[2026.09.01D00:00:00.000000000;2026.09.02D00:00:00.000000000]  ->  2026.09.02D00:00:00.000000000
.qetl.window_order.cursor:{[from_ts;to_ts] $[.qetl.window_order.is_newest_first[]; from_ts; to_ts]}

/ Did the cursor move the way this run goes? Strictly: standing still is no move.
/ @param current the cursor, null before the run's first window
/ @param next_cursor the cursor after the window just done
/ @return a boolean
/ @eg .qetl.window_order.advances[2026.09.01D00:00;2026.09.02D00:00]  ->  1b
.qetl.window_order.advances:{[current;next_cursor]
    $[null current; 1b; .qetl.window_order.is_newest_first[]; next_cursor<current; next_cursor>current]}

/ The time before which a store may finish its partitions after a window; 0Wp for all it has written.
/ @param to_ts the window's end, exclusive
/ @return a timestamp
/ @eg .qetl.window_order.flush_upto 2026.09.02D00:00:00.000000000  ->  2026.09.02D00:00:00.000000000
.qetl.window_order.flush_upto:{[to_ts] $[.qetl.window_order.is_newest_first[]; 0Wp; to_ts]}

/ A run specification as a checkpoint is saved and matched under: with window_order when the run goes
/ back, unchanged when it goes forward - so a checkpoint from before this setting is a forward run's.
/ @param spec source_version, range_from and range_to
/ @return the specification
/ @eg .qetl.window_order.stamped enlist[`source_version]!enlist `v1  ->  enlist[`source_version]!enlist `v1
.qetl.window_order.stamped:{[spec] $[.qetl.window_order.is_newest_first[]; spec,enlist[`window_order]!enlist `newest_first; spec]}

/ The facts a run records about its order: a newest-first run's, so `uqs job runs show`'s re-run
/ line goes the same way and resumes its newest-first checkpoint (#3461). An oldest-first run
/ records none: it is the default a re-run takes anyway. Returned, not recorded here: the run
/ ledger is the worker's to write, and this module stays out of its dependency cycle.
/ @return a dict of symbol labels to values, empty for oldest first
/ @eg .qetl.window_order.run_facts[]  ->  ()!()
.qetl.window_order.run_facts:{[] $[.qetl.window_order.is_newest_first[]; enlist[`window_order]!enlist `newest_first; ()!()]}
