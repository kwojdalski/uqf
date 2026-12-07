/ order_lifecycle.q - one row per child order, from its creation to its end (.qpipe.job.order_lifecycle, #3092).
/ .
/ Reads `order_events` (the FIX ExecutionReports dropcopy_decoder1 decodes) and keeps each order's
/ story: when it was created and acknowledged, when it first and last filled, how much and at
/ what price, how many times it was replaced, how it ended and why. The state machine is
/ src/etl/transforms/order_lifecycle.q, which the HDB twin (hdb_order_lifecycle_backfill)
/ applies too: the two are one set of rules and differ only in what they are fed.
/ .
/ WHEN A ROW IS PUBLISHED. When the order reaches a terminal state (filled, canceled, rejected,
/ expired), once; and at end of day, one row for each order still working, with `final_status`
/ open. An order that outlives a day has an open row for each day and a terminal row at the end.
/ .
/ STATE ACROSS DAYS AND RESTARTS IS DECLARED, not hand-built (carry, #963): the orders the job
/ holds are published onto `order_open` at end of day and restored from it on a replay, with the
/ batches logged ahead of the snapshot applied again. An order that ended stays in the state
/ until the next end of day, so a report that arrives after the end is recognized for what it is;
/ end of day drops it, and the snapshot carries only the working orders (the carry's `keep`), so a
/ restarted job holds what the running one does and a late report is an unknown_order in both (#3429).
/ .
/ ILLEGAL TRANSITIONS are never repaired. A report the machine cannot apply, or applies and
/ doubts, is a violation: it is logged with the order and the report, counted by name in
/ `violations` here, and counted on the order's own row if the order has not yet ended. A fill
/ after a cancel, CumQty going down, fills that do not add up to CumQty: each is on record, and
/ the order's quantities are what the reports said, not what they should have said.
/ .
/ A CONTINUOUS JOB NEVER MARKS A WINDOW COMPLETE. A streaming job has no path to the coverage
/ ledger (.qetl.coverage.stage_completion): "I have seen up to here" is not "everything up to
/ here is published and complete". Gaps in what it published are found by `uqs job gaps` and
/ refilled by the twin.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant (the runner) or a recorder (a test).
.qpipe.job.order_lifecycle.publish:.qetl.job.stream.unwired `order_lifecycle;

/ The orders the job holds, keyed by `okey: what a restart needs, and what end of day publishes onto order_open.
.qpipe.job.order_lifecycle.open:.qpipe.transform.order_lifecycle.fresh[]

/ How many times each illegal transition has been seen since the process (or the replay) started.
.qpipe.job.order_lifecycle.violations:(`symbol$())!`long$()

/ Log and count the violations a batch showed. Silent during a replay, which re-reads what was logged before.
/ @param v violations as the machine returns them: exec_id, cl_ord_id, name
/ @return nothing
/ @eg .qpipe.job.order_lifecycle.note_violations[([] exec_id:(); cl_ord_id:(); name:`symbol$())]
.qpipe.job.order_lifecycle.note_violations:{[v]
    if[0=count v; :()];
    {[n] .qpipe.job.order_lifecycle.violations[n]:1+0^.qpipe.job.order_lifecycle.violations n} each v`name;
    if[not .qetl.job.stream.replaying; .qpipe.transform.order_lifecycle.log_violations v];
    }

/ Apply a batch of order_events: publish the orders that ended in it, keep the rest.
/ .
/ Moves the state BEFORE it publishes, as posbook and fx_positions do (#3263): a batch is not
/ delivered again, so a publish that threw used to leave the state without the batch's reports,
/ and the next batch was applied to orders that had missed them - every later report of those
/ orders an unknown_order or out of step. A failed publish now loses only the rows of that one
/ publish; the orders it ended are still held, and still end-of-day's to drop.
/ @param t the table the batch arrived on (order_events)
/ @param x the order_events rows, in arrival order
/ @return nothing
.qpipe.job.order_lifecycle.on_batch:{[t;x]
    if[(0=count x) or not t=`order_events; :()];
    r:.qpipe.transform.order_lifecycle.apply[.qpipe.job.order_lifecycle.open;x];
    .qpipe.job.order_lifecycle.open:r`state;
    .qpipe.job.order_lifecycle.note_violations r`violations;
    if[count r`done; .qpipe.job.order_lifecycle.publish[`order_lifecycle;r`done]];
    }

/ End of day: publish each order still working as open, then drop the orders that ended.
/ .
/ The shell has already published the working orders onto order_open (the carry keeps only those,
/ and drops an ended one from an older snapshot it restores), so a restart holds what this leaves (#3429).
/ @param dt the date that ended
/ @return nothing
.qpipe.job.order_lifecycle.on_endofday:{[dt]
    rows:.qpipe.transform.order_lifecycle.open_rows .qpipe.job.order_lifecycle.open;
    if[count rows; .qpipe.job.order_lifecycle.publish[`order_lifecycle;rows]];
    .qpipe.job.order_lifecycle.open:.qpipe.transform.order_lifecycle.drop_ended .qpipe.job.order_lifecycle.open;
    }

\d .

.qetl.job.stream.define[`order_lifecycle;`procname`subscribe_to`outputs`on_batch`on_endofday`replay`carry`transform`note`state!(
    `order_lifecycle1;
    enlist `order_events;
    `order_lifecycle`order_open;
    .qpipe.job.order_lifecycle.on_batch;
    .qpipe.job.order_lifecycle.on_endofday;
    1b;
    `state`table`keep!(`open;`order_open;.qpipe.transform.order_lifecycle.drop_ended);
    `hdb_order_lifecycle_rebuild;
    "one row per child order, from order_events: created, acknowledged, filled, replaced and ended, linked to its parent and its fills' ExecIDs. Published when an order ends and, at end of day, once for each still working (open); illegal transitions are logged and counted, never fixed. Carries its working orders across days (order_open). Not started with the stack: it needs the drop-copy decoder beside it, which needs a producer";
    `open`violations)];
