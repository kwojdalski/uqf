/ hdb_order_lifecycle_backfill.q - rebuild order_lifecycle from the HDB's order_events (.qpipe.job.hdb_order_lifecycle_backfill, #3092).
/ .
/ The bounded twin of the live order_lifecycle job. For each window, the hdb_order_events source reads
/ the window's reports and the reports of the days before it, and this worker's transform runs them
/ through the live job's own state machine (src/etl/transforms/order_lifecycle.q), a day at a time,
/ into the SAME `order_lifecycle` table. The target key is (venue; cl_ord_id; final_status; time): an order's
/ ended row, and its open row of each day (stamped the day's last nanosecond), are one row each, so writing a window the live job also published replaces those
/ rows rather than adding to them.
/ .
/ WHAT IT SHARES, AND SO CANNOT DRIFT FROM: the state machine, its violations, the end-of-day rule. tests/q/
/ test_hdb_order_lifecycle_backfill.q runs the live job and this worker over the same reports and requires the same rows.
/ .
/ A WINDOW IS ONE ALIGNED DAY (align = width). The days are derived from the reports - the window's first day is the day
/ of its first report - because a bounded transform is not told its window; an unaligned run is refused, so the
/ derivation holds.
/ .
/ WHERE IT DIFFERS FROM THE LIVE JOB, on purpose.
/ .  A window with NO report publishes nothing (a bounded worker's rule: an empty primary input runs no transform), where
/    the live job publishes the day's open snapshot of any order still working. The twin is complete for days that have a report.
/ .  An order working for longer than the source's reach before the window is not known: its reports are violations.
/ .  `time` is the order's done_time, or the last nanosecond of the day for an open row; the live job's is the plant's stamp.

\d .

/ The rows a window of reports publishes.
/ @param window the window's reports, as the source reads them
/ @param before the reports of the days before
/ @return order_lifecycle's columns, `time` first
/ @eg count .qpipe.job.hdb_order_lifecycle_backfill.rebuild[.qpipe.source.hdb_order_events.fixture[]`order_events;.qpipe.source.hdb_order_events.fixture[]`order_events_before]  ->  6
.qpipe.job.hdb_order_lifecycle_backfill.rebuild:{[window;before]
    if[0=count window; :.qetl.plant.shape `order_lifecycle];
    day:`date$min window`source_time;
    ctx:select from before where source_time<`timestamp$day;
    .qpipe.transform.order_lifecycle.replay[ctx,window;day]}

/ A row has an order that ended or is open, and an ended order's quantities are consistent: what filled is no more than
/ was ordered, a filled order ended with a fill, an order has a done_time exactly when it ended.
/ @param batch the transformed rows
/ @return no failures, or the offending rows
.qpipe.job.hdb_order_lifecycle_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    ended:not (batch`final_status)=`open;
    bad:(ended<>not null batch`done_time) or (batch[`filled_qty]>batch[`order_qty]+1e-9) or (batch[`final_status]=`filled) and 0=batch`n_fills;
    $[not any bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `lifecycle_shape; status:enlist `fail;
          detail:enlist string[sum bad]," row(s) with a done_time that disagrees with their status, more filled than ordered, or filled with no fill")]}

\d .

/ The live job's rules over the fixture: A fills, B part-fills and is canceled, C is replaced then fills under the new id, D is rejected,
/ and E and F are open when the day ends - E carried over from the day before.
.qetl.transform.define[`hdb_order_lifecycle_rebuild;`inputs`output`fn`examples!(
    (`order_events`order_events_before)!(.qpipe.source.hdb_order_events.supporting`order_events_before;.qpipe.source.hdb_order_events.supporting`order_events_before);
    .qetl.plant.shape `order_lifecycle;
    .qpipe.job.hdb_order_lifecycle_backfill.rebuild;
    enlist `inputs`expected!(
        (`order_events`order_events_before)!(.qpipe.source.hdb_order_events.fixture[]`order_events;.qpipe.source.hdb_order_events.fixture[]`order_events_before);
        ([] time:2026.10.09D09:00:00.090000000 2026.10.09D09:10:00.200000000 2026.10.09D09:20:00.090000000 2026.10.09D09:30:00.000000000 2026.10.09D23:59:59.999999999 2026.10.09D23:59:59.999999999;
            venue:6#`xsim; sym:`BTC`BTC`BTC`ETH`ETH`ETH;
            order_id:("VA";"VB";"VC";"VD";"VE";"VF"); cl_ord_id:("CA";"CB";"C1";"CD";"CE";"CF"); parent_id:("P1";"P1";"P1";"P2";"P2";"P2");
            side:1 1 1 -1 -1 -1j; order_qty:1 1 1 2 2 2f; price:62000 62000 62000 3000 3000 3000f;
            created_time:2026.10.09D09:00:00.000000000 2026.10.09D09:10:00.000000000 2026.10.09D09:20:00.000000000 2026.10.09D09:30:00.000000000 2026.10.08D23:00:00.000000000 2026.10.09D09:50:00.000000000;
            ack_time:(2026.10.09D09:00:00.000000000;2026.10.09D09:10:00.000000000;2026.10.09D09:20:00.000000000;0Np;2026.10.08D23:00:00.000000000;2026.10.09D09:50:00.000000000);
            first_fill_time:(2026.10.09D09:00:00.040000000;2026.10.09D09:10:00.050000000;2026.10.09D09:20:00.090000000;0Np;2026.10.09D09:40:00.000000000;0Np);
            last_fill_time:(2026.10.09D09:00:00.090000000;2026.10.09D09:10:00.050000000;2026.10.09D09:20:00.090000000;0Np;2026.10.09D09:40:00.000000000;0Np);
            done_time:(2026.10.09D09:00:00.090000000;2026.10.09D09:10:00.200000000;2026.10.09D09:20:00.090000000;2026.10.09D09:30:00.000000000;0Np;0Np);
            final_status:`filled`canceled`filled`rejected`open`open;
            filled_qty:1 0.5 1 0 0.5 0f; avg_px:62000 62000 62000.5 0 3000 0f; n_fills:2 1 1 0 1 0j; n_replaces:0 0 1 0 0 0j;
            reject_reason:("";"";"";"price outside the band";"";""); fill_ids:("A2,A3";"B2";"C3x";"";"E2";""); violations:6#0j)))];

.qetl.job.bounded.define[`hdb_order_lifecycle_backfill;
    `source`outputs`width`transform`check`twin_of`procname`note`target_key`align!
        (`hdb_order_events;enlist `order_lifecycle;1D;`hdb_order_lifecycle_rebuild;.qpipe.job.hdb_order_lifecycle_backfill.quality_check;`order_lifecycle;
         `hdb_order_lifecycle_backfill1;
         "bounded: rebuilds order_lifecycle from the HDB's order_events with the state machine order_lifecycle1 applies live, a day at a time";
         `venue`cl_ord_id`final_status`time;1D)];
