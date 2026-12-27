/ hdb_order_lifecycle_backfill.q - rebuild order_lifecycle from the HDB's order_events (.qpipe.job.hdb_order_lifecycle_backfill, #3092).
/ .
/ The bounded twin of the live order_lifecycle job. For each window, the hdb_order_events source reads
/ the window's reports and the reports of the days before it, and this worker's transform runs them
/ through the live job's own state machine (src/etl/transforms/order_lifecycle.q), a day at a time,
/ into the SAME `order_lifecycle` table. The window is a `replace: its rows go and the run's are written, so an order whose reports were corrected
/ keeps no row of how it ended before - under an upsert by final_status it was held as canceled AND filled, and as open the day after it filled.
/ Open rows too: the live job publishes a day's open rows after the plant's roll, so they sit in the next day's partition, and this worker's window
/ publishes the open rows the day before it ended with, stamped the window's first nanosecond, in the same partition (#3208).
/ .
/ WHAT A REPLACE LEAVES (spare_unread `created_time`done_time, settled). A rebuild deletes no row it cannot make again, and a missing report looks
/ like a corrected one. So a stored row the run has no row of the key for goes only when the run saw its order (venue, cl_ord_id, created_time)
/ created AND ended, by reports that fit together: the order ended otherwise, or before the day the row has it open. It stays, with a warning, when
/ a report of the order was not read - its creation, or its end, so a wrong end whose correction leaves the order working stays too - when the
/ order was created on a day of which nothing was read, and when it ended before the window, which the live job stamped just after the window
/ began: the window before owns that row. The key is (venue; cl_ord_id; final_status), without `time`: the live job's `time` is the plant's stamp
/ and this worker's is the order's done_time. A window with NO report clears nothing, so an open row on a day without one stays even when the
/ order's end was repaired into the day before.
/ .
/ WHAT IT SHARES, AND SO CANNOT DRIFT FROM: the state machine, its violations, the end-of-day rule. tests/q/
/ test_hdb_order_lifecycle_backfill.q runs the live job and this worker over the same reports and requires the same rows.
/ .
/ A WINDOW IS ONE ALIGNED UTC DAY (align = width) of the plant's `time`, the clock the live job's days end on, and the plant's
/ DAYS END AT ITS ROLL (.qetl.io.plant_day_start: the calendar of the stack the process writes, UTC midnight with none), so a
/ window holds the end of one plant day and the start of the next. The window is derived from the reports - the UTC day of
/ the first one - because a bounded transform is not told its window; an unaligned run is refused, so the derivation holds.
/ The plant days the window touches are replayed whole, from the reports of the days before it, and the rows stamped inside
/ the window are published: the next window publishes the rest, each row once, in the partition the stack files it in.
/ .
/ WHERE IT DIFFERS FROM THE LIVE JOB, on purpose.
/ .  A window with NO report publishes nothing (a bounded worker's rule: an empty primary input runs no transform), where
/    the live job publishes the open snapshot of any order still working when the day before ended. The twin is complete
/    for days that have a report.
/ .  An order working for longer than the source's reach before the window is not known: its reports are violations.
/ .  `time` is the order's done_time (held inside its plant day), or the window's first nanosecond for an open row; the
/    live job's is the plant's stamp.

\d .

/ The rows a window of reports publishes.
/ @param window the window's reports, as the source reads them
/ @param before the reports of the days before
/ @return order_lifecycle's columns, `time` first
/ @eg count .qpipe.job.hdb_order_lifecycle_backfill.rebuild[.qpipe.source.hdb_order_events.fixture[]`order_events;.qpipe.source.hdb_order_events.fixture[]`order_events_before]  ->  5
.qpipe.job.hdb_order_lifecycle_backfill.rebuild:{[window;before]
    if[0=count window; :.qetl.plant.shape `order_lifecycle];
    / the window is one aligned UTC day: its instants cut what is published, and the plant's days are cut on its roll
    ws:`timestamp$`date$min window`time;
    ctx:select from before where time<ws;
    .qpipe.transform.order_lifecycle.replay[ctx,window;(ws;ws+1D)]}

/ A row has an order that ended or is open, and an ended order's quantities are consistent: a filled order ended with a
/ fill, and an order has a done_time exactly when it ended. More filled than ordered is a row's fault only when its
/ violations do not count it: the machine applies an overfill the venue reported and flags it, and a day is not failed
/ for recording what was reported.
/ @param batch the transformed rows
/ @return no failures, or the offending rows
.qpipe.job.hdb_order_lifecycle_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    ended:not (batch`final_status)=`open;
    excess:(not null batch`order_qty) and (batch[`filled_qty]>batch[`order_qty]+1e-9) and 0=batch`violations;
    bad:(ended<>not null batch`done_time) or excess or (batch[`final_status]=`filled) and 0=batch`n_fills;
    $[not any bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `lifecycle_shape; status:enlist `fail;
          detail:enlist string[sum bad]," row(s) with a done_time that disagrees with their status, more filled than ordered with no violation counted, or filled with no fill")]}

\d .

/ The live job's rules over the fixture: A fills, B part-fills and is canceled, C is replaced then fills under the new id, D is rejected,
/ and E, carried over from the day before, opens the day as the open row of the day before's end. E and F, still working when the
/ day ends, are the next window's open rows (#3208).
.qetl.transform.define[`hdb_order_lifecycle_rebuild;`inputs`output`fn`examples!(
    (`order_events`order_events_before)!(.qpipe.source.hdb_order_events.supporting`order_events_before;.qpipe.source.hdb_order_events.supporting`order_events_before);
    .qetl.plant.shape `order_lifecycle;
    .qpipe.job.hdb_order_lifecycle_backfill.rebuild;
    enlist `inputs`expected!(
        (`order_events`order_events_before)!(.qpipe.source.hdb_order_events.fixture[]`order_events;.qpipe.source.hdb_order_events.fixture[]`order_events_before);
        ([] time:2026.10.09D00:00:00.000000000 2026.10.09D09:00:00.090000000 2026.10.09D09:10:00.200000000 2026.10.09D09:20:00.090000000 2026.10.09D09:30:00.000000000;
            venue:5#`xsim; sym:`ETH`BTC`BTC`BTC`ETH;
            order_id:("VE";"VA";"VB";"VC";"VD"); cl_ord_id:("CE";"CA";"CB";"C1";"CD"); parent_id:("P2";"P1";"P1";"P1";"P2");
            side:-1 1 1 1 -1j; order_qty:2 1 1 1 2f; price:3000 62000 62000 62000 3000f;
            created_time:2026.10.08D23:00:00.000000000 2026.10.09D09:00:00.000000000 2026.10.09D09:10:00.000000000 2026.10.09D09:20:00.000000000 2026.10.09D09:30:00.000000000;
            ack_time:(2026.10.08D23:00:00.000000000;2026.10.09D09:00:00.000000000;2026.10.09D09:10:00.000000000;2026.10.09D09:20:00.000000000;0Np);
            first_fill_time:(0Np;2026.10.09D09:00:00.040000000;2026.10.09D09:10:00.050000000;2026.10.09D09:20:00.090000000;0Np);
            last_fill_time:(0Np;2026.10.09D09:00:00.090000000;2026.10.09D09:10:00.050000000;2026.10.09D09:20:00.090000000;0Np);
            done_time:(0Np;2026.10.09D09:00:00.090000000;2026.10.09D09:10:00.200000000;2026.10.09D09:20:00.090000000;2026.10.09D09:30:00.000000000);
            final_status:`open`filled`canceled`filled`rejected;
            filled_qty:0 1 0.5 1 0f; avg_px:0 62000 62000 62000.5 0f; n_fills:0 2 1 1 0j; n_replaces:0 0 0 1 0j;
            reject_reason:("";"";"";"";"price outside the band"); fill_ids:("";"A2,A3";"B2";"C3x";""); violations:5#0j)))];

.qetl.job.bounded.define[`hdb_order_lifecycle_backfill;
    `source`outputs`width`transform`check`twin_of`procname`note`target_key`align`on_conflict`spare_unread`settled!
        (`hdb_order_events;enlist `order_lifecycle;1D;`hdb_order_lifecycle_rebuild;.qpipe.job.hdb_order_lifecycle_backfill.quality_check;`order_lifecycle;
         `hdb_order_lifecycle_backfill1;
         "bounded: rebuilds order_lifecycle from the HDB's order_events with the state machine order_lifecycle1 applies live, a day at a time";
         `venue`cl_ord_id`final_status;1D;`replace;`created_time`done_time;{[] .qpipe.transform.order_lifecycle.ended_seen})];
