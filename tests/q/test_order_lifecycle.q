/ test_order_lifecycle.q - the child-order lifecycle job (.qt.qpipe.job.order_lifecycle, #3092).
/ .
/ The fixtures are the five courses the synthetic source writes, and the answers are NOT read off the machine:
/ every expected value is computed from the order_events the job was given, by qSQL that knows nothing of the
/ state machine - the sum of the fills' last_qty, the first and last fill by time, the exec ids that were fills.
/ Then the illegal transitions, each of which the job must COUNT and LOG and leave unrepaired, and the
/ restart, which must hold what a process left running holds.

.qt.qpipe.job.order_lifecycle.afterNamespace_restore:{[] .qt.fixture.dropcopy.restore[]; `.qetl.job.stream.replaying set 0b;}

/ One parent's ten reports as the plant holds them: child 0 fills, 1 part-fills then is canceled, 2 is replaced then fills, 3 is rejected.
.qt.qpipe.job.order_lifecycle.events:{[] .qt.fixture.dropcopy.events 1}

/ Drive the job with batches of order_events; the published order_lifecycle rows, or () when none.
.qt.qpipe.job.order_lifecycle.run:{[batches]
    .qt.fixture.dropcopy.ready `order_lifecycle;
    {.qpipe.job.order_lifecycle.on_batch[`order_events;x]} each batches;
    .qt.fixture.dropcopy.rows_of `order_lifecycle}

/ One order's row, by its first ClOrdID.
.qt.qpipe.job.order_lifecycle.row:{[rows;cl] first select from rows where cl_ord_id~\:cl}

/ The reports of one order of the fixture, by its venue order id.
.qt.qpipe.job.order_lifecycle.of:{[ev;oid] select from ev where order_id~\:oid}

/ A report to add to a run: the fixture's report at position i, with changes.
.qt.qpipe.job.order_lifecycle.copy:{[ev;i;changes] enlist @[ev i;key changes;:;value changes]}

/ How many violations of each name the job has counted.
.qt.qpipe.job.order_lifecycle.counted:{[] .qpipe.job.order_lifecycle.violations}

/ The twin's input renaming for tests/q/test_twins.q: none, and where live equals batch is held (the twin reads the stored reports, so its
/ transform is not the stream's to feed examples to).
.qt.qpipe.job.order_lifecycle.twin_renames:()!()
.qt.qpipe.job.order_lifecycle.twin_test:"tests/q/test_hdb_order_lifecycle_backfill.q: the live job and the worker over the same reports, row for row"

/ Not scripted in tests/q/test_replay_equivalence.q: its restart is held by test_a_restart_holds_what_a_process_left_running_holds below.
.qt.qpipe.job.order_lifecycle.replay_excluded:"its replay restores a carried snapshot and re-applies logged batches; held by test_a_restart_holds_what_a_process_left_running_holds, with no tick-based rule to script"

/ --- the five courses ------------------------------------------------------

.qt.qpipe.job.order_lifecycle.test_a_full_fill_is_one_filled_row_that_matches_its_reports:{[t]
    ev:.qt.qpipe.job.order_lifecycle.events[];
    rows:.qt.qpipe.job.order_lifecycle.run enlist ev;
    r:.qt.qpipe.job.order_lifecycle.row[rows;(.qt.fixture.dropcopy.id "C0-0")];
    mine:.qt.qpipe.job.order_lifecycle.of[ev;(.qt.fixture.dropcopy.id "V0-0")];
    done:select from mine where exec_type in `partial_fill`fill;
    .qunit.assertEquals[r`final_status;`filled;"it ended filled"];
    .qunit.assertEquals[(r`order_id;r`parent_id;r`side;r`venue;r`sym);((.qt.fixture.dropcopy.id "V0-0");(.qt.fixture.dropcopy.id "P00000000");1j;`xsim;`BTC);"identity and the link to the parent"];
    .qunit.assertTrue[.qt.support.approx[1e-12;r`filled_qty;sum done`last_qty];"it filled what its fills sum to"];
    .qunit.assertTrue[.qt.support.approx[1e-9;r`avg_px;(done`last_qty) wavg done`last_px];"at their weighted price"];
    .qunit.assertEquals[(r`n_fills;r`n_replaces;r`violations);(2;0;0);"two fills, no replace, no violation"];
    .qunit.assertEquals[r`fill_ids;"," sv done`exec_id;"the fill ids are the ExecIDs of the fills, in order"];
    .qunit.assertEquals[(r`created_time;r`ack_time);2#min mine`source_time;"created and acknowledged by the first report"];
    .qunit.assertEquals[(r`first_fill_time;r`last_fill_time;r`done_time);(min done`source_time;max done`source_time;max mine`source_time);"first fill, last fill and the end"]};

.qt.qpipe.job.order_lifecycle.test_a_partial_fill_then_a_cancel_ends_canceled_with_what_it_filled:{[t]
    ev:.qt.qpipe.job.order_lifecycle.events[];
    r:.qt.qpipe.job.order_lifecycle.row[.qt.qpipe.job.order_lifecycle.run enlist ev;(.qt.fixture.dropcopy.id "C0-1")];
    mine:.qt.qpipe.job.order_lifecycle.of[ev;(.qt.fixture.dropcopy.id "V0-1")];
    .qunit.assertEquals[r`final_status;`canceled;"canceled"];
    .qunit.assertTrue[.qt.support.approx[1e-12;r`filled_qty;sum mine`last_qty];"keeping the half it filled"];
    .qunit.assertEquals[(r`n_fills;r`violations);(1;0);"one fill"];
    .qunit.assertEquals[r`done_time;(first select source_time from mine where exec_type=`canceled)`source_time;"ended at the cancel"]};

.qt.qpipe.job.order_lifecycle.test_a_replace_chain_is_one_order_under_its_first_clordid:{[t]
    ev:.qt.qpipe.job.order_lifecycle.events[];
    rows:.qt.qpipe.job.order_lifecycle.run enlist ev;
    mine:.qt.qpipe.job.order_lifecycle.of[ev;(.qt.fixture.dropcopy.id "V0-2")];
    r:.qt.qpipe.job.order_lifecycle.row[rows;(.qt.fixture.dropcopy.id "C0-2")];
    .qunit.assertEquals[count select from rows where order_id~\:(.qt.fixture.dropcopy.id "V0-2");1;"one row for the order, not one per ClOrdID"];
    .qunit.assertEquals[(r`cl_ord_id;r`order_id;r`n_replaces;r`final_status);((.qt.fixture.dropcopy.id "C0-2");(.qt.fixture.dropcopy.id "V0-2");1;`filled);"the first ClOrdID, one replace, filled"];
    .qunit.assertEquals[r`price;(last select price from mine)`price;"the limit is the replaced one"];
    .qunit.assertEquals[r`fill_ids;first exec exec_id from mine where exec_type=`fill;"the fill under the new ClOrdID counts"]};

.qt.qpipe.job.order_lifecycle.test_a_reject_is_a_terminal_row_with_its_reason:{[t]
    ev:.qt.qpipe.job.order_lifecycle.events[];
    r:.qt.qpipe.job.order_lifecycle.row[.qt.qpipe.job.order_lifecycle.run enlist ev;(.qt.fixture.dropcopy.id "C0-3")];
    .qunit.assertEquals[(r`final_status;r`reject_reason;r`n_fills;r`filled_qty);(`rejected;"price outside the band";0;0f);"rejected, with the venue's reason, filling nothing"];
    .qunit.assertTrue[null r`ack_time;"it was never acknowledged"];
    .qunit.assertEquals[r`created_time;r`done_time;"created and ended by the one report"]};

.qt.qpipe.job.order_lifecycle.test_every_order_ends_once_however_the_reports_are_batched:{[t]
    ev:.qt.qpipe.job.order_lifecycle.events[];
    whole:.qt.qpipe.job.order_lifecycle.run enlist ev;
    split:.qt.qpipe.job.order_lifecycle.run enlist each ev;
    .qunit.assertEquals[count whole;4;"four orders, four rows"];
    .qunit.assertEquals[`cl_ord_id xasc split;`cl_ord_id xasc whole;"one report at a time gives the same rows as all at once"]};

.qt.qpipe.job.order_lifecycle.test_the_totals_reconcile_with_the_reports_and_with_crypto_trades:{[t]
    ev:.qt.qpipe.job.order_lifecycle.events[];
    rows:.qt.qpipe.job.order_lifecycle.run enlist ev;
    trades:.qpipe.job.dropcopy_synth.fills ev;
    .qunit.assertEquals[sum rows`violations;0;"a clean run shows no violation"];
    ids:raze {"," vs x} each (rows`fill_ids) where 0<count each rows`fill_ids;
    .qunit.assertEquals[asc ids;asc trades`fill_id;"every fill id on a row is a crypto_trades fill, and every fill is on a row"];
    one:{[trades;r]
        mine:select from trades where fill_id in "," vs r`fill_ids;
        (count mine;sum mine`size;$[count mine;(mine`size) wavg mine`price;0n])}[trades] each rows;
    .qunit.assertEquals[one[;0];rows`n_fills;"the fills of each row are its fill count"];
    .qunit.assertTrue[.qt.support.approx[1e-12;one[;1];rows`filled_qty];"their sizes sum to its filled quantity"];
    .qunit.assertTrue[.qt.support.approx[1e-9;one[;2];?[rows[`n_fills]>0;rows`avg_px;0n]];"and their price to its average"]};

/ --- the end of the day ----------------------------------------------------

/ The day's first part: child 0 acknowledged and part filled, and nothing else.
.qt.qpipe.job.order_lifecycle.day_one:{[] select from .qt.qpipe.job.order_lifecycle.events[] where order_id~\:(.qt.fixture.dropcopy.id "V0-0"), exec_type in `new`partial_fill}

/ What follows: child 0's last fill.
.qt.qpipe.job.order_lifecycle.day_two:{[] select from .qt.qpipe.job.order_lifecycle.events[] where order_id~\:(.qt.fixture.dropcopy.id "V0-0"), exec_type=`fill}

.qt.qpipe.job.order_lifecycle.test_an_order_open_across_end_of_day_is_published_open_and_then_ended:{[t]
    d1:.qt.qpipe.job.order_lifecycle.day_one[];
    d2:.qt.qpipe.job.order_lifecycle.day_two[];
    rows:.qt.qpipe.job.order_lifecycle.run enlist d1;
    .qunit.assertEquals[count rows;0;"a working order publishes nothing yet"];
    .qpipe.job.order_lifecycle.on_endofday 2026.10.09;
    o:.qt.fixture.dropcopy.rows_of `order_lifecycle;
    .qunit.assertEquals[(count o;first o`final_status);(1;`open);"end of day publishes it, open"];
    .qunit.assertTrue[null first o`done_time;"with no end"];
    .qunit.assertEquals[(first o`n_fills;first o`cl_ord_id);(1;(.qt.fixture.dropcopy.id "C0-0"));"and what it had done so far"];
    .qpipe.job.order_lifecycle.on_batch[`order_events;d2];
    all_:.qt.fixture.dropcopy.rows_of `order_lifecycle;
    .qunit.assertEquals[all_`final_status;`open`filled;"the next day it ends, and its terminal row follows the open one"];
    .qunit.assertEquals[last all_`n_fills;2;"with both fills"]};

.qt.qpipe.job.order_lifecycle.test_end_of_day_drops_the_orders_that_ended_and_keeps_those_working:{[t]
    .qt.qpipe.job.order_lifecycle.run enlist .qt.qpipe.job.order_lifecycle.events[];
    .qunit.assertEquals[count .qpipe.job.order_lifecycle.open;4;"an ended order stays in the state, so a late report can be recognized"];
    .qt.qpipe.job.order_lifecycle.run enlist .qt.qpipe.job.order_lifecycle.day_one[];
    .qpipe.job.order_lifecycle.on_endofday 2026.10.09;
    .qunit.assertEquals[count .qpipe.job.order_lifecycle.open;1;"the working order is kept across the day"];
    .qt.qpipe.job.order_lifecycle.run enlist .qt.qpipe.job.order_lifecycle.events[];
    .qpipe.job.order_lifecycle.on_endofday 2026.10.09;
    .qunit.assertEquals[(count .qpipe.job.order_lifecycle.open;count .qt.fixture.dropcopy.rows_of `order_lifecycle);(0;4);"after the day, only the four terminal rows: nothing was working, so nothing is open"]};

.qt.qpipe.job.order_lifecycle.test_a_restart_holds_what_a_process_left_running_holds:{[t]
    d1:.qt.fixture.dropcopy.arrived update broker_time:broker_time from .qt.qpipe.job.order_lifecycle.day_one[];
    ev:.qt.qpipe.job.order_lifecycle.events[];
    d2:select from ev where not (order_id~\:(.qt.fixture.dropcopy.id "V0-0")) and exec_type in `new`partial_fill;
    d2:d2,select from ev where not exec_type in `new`partial_fill;
    d2:`time xasc d2;
    / left running: day one, the shell's snapshot, end of day, day two
    .qt.fixture.dropcopy.ready `order_lifecycle;
    h:.qetl.job.stream.handler `order_lifecycle;
    h[`order_events;d1];
    .qunit.assertEquals[.qetl.job.stream.snapshot `order_lifecycle;1;"the snapshot is the one working order"];
    snap:update time:2026.10.10D00:00:01 from .qt.fixture.dropcopy.rows_of `order_open;
    .qpipe.job.order_lifecycle.on_endofday 2026.10.09;
    h[`order_events;d2];
    left:.qpipe.job.order_lifecycle.open;
    / restarted on day two: its log opens with the snapshot, then day two's reports
    .qetl.job.stream.reset `order_lifecycle;
    `.qetl.job.stream.replaying set 1b;
    h[`order_open;snap];
    h[`order_events;d2];
    `.qetl.job.stream.replaying set 0b;
    .qetl.job.stream.replayed `order_lifecycle;
    .qunit.assertEquals[.qpipe.job.order_lifecycle.open;left;"the restarted state is the running state"]};

/ --- illegal transitions are counted and logged, never repaired -----------

.qt.qpipe.job.order_lifecycle.test_a_fill_after_a_cancel_is_flagged_and_changes_nothing:{[t]
    ev:.qt.qpipe.job.order_lifecycle.events[];
    mine:.qt.qpipe.job.order_lifecycle.of[ev;(.qt.fixture.dropcopy.id "V0-1")];
    extra:update exec_id:enlist "LATE-1", source_time:source_time+0D00:00:01 from 1#select from mine where exec_type=`partial_fill;
    .qt.fixture.dropcopy.ready `order_lifecycle;
    `.qt.qpipe.job.order_lifecycle.fed set mine,extra;
    lines:.qt.support.captured_log[0b;{.qpipe.job.order_lifecycle.on_batch[`order_events;.qt.qpipe.job.order_lifecycle.fed]}];
    r:first .qt.fixture.dropcopy.rows_of `order_lifecycle;
    .qunit.assertEquals[(r`final_status;r`n_fills);(`canceled;1);"the order ended as it ended, the late fill not applied"];
    .qunit.assertTrue[.qt.support.approx[1e-12;r`filled_qty;sum mine`last_qty];"its quantity is the reports' before the cancel"];
    .qunit.assertEquals[.qt.qpipe.job.order_lifecycle.counted[];(enlist `fill_after_terminal)!enlist 1j;"counted by name"];
    warned:lines where `WARNING=lines[;0];
    .qunit.assertEquals[count warned;1;"logged once"];
    .qunit.assertEquals[(last first warned)`violation`cl_ord_id`exec_id;(`fill_after_terminal;(.qt.fixture.dropcopy.id "C0-1");"LATE-1");"naming the order and the report"]};

/ Feed reports and return the violations counted and the one row published, if any.
.qt.qpipe.job.order_lifecycle.fed:()
.qt.qpipe.job.order_lifecycle.try:{[reports]
    .qt.fixture.dropcopy.ready `order_lifecycle;
    `.qt.qpipe.job.order_lifecycle.fed set reports;
    .qt.support.captured_log[0b;{.qpipe.job.order_lifecycle.on_batch[`order_events;.qt.qpipe.job.order_lifecycle.fed]}];
    (.qt.qpipe.job.order_lifecycle.counted[];.qt.fixture.dropcopy.rows_of `order_lifecycle)}

.qt.qpipe.job.order_lifecycle.test_cum_qty_going_down_is_flagged_on_the_row:{[t]
    ev:.qt.qpipe.job.order_lifecycle.of[.qt.qpipe.job.order_lifecycle.events[];(.qt.fixture.dropcopy.id "V0-0")];
    bad:update cum_qty:0.01 from ev where exec_type=`fill;
    r:.qt.qpipe.job.order_lifecycle.try bad;
    .qunit.assertEquals[r 0;`cum_qty_decreased`fill_qty_mismatch!1 1j;"going down, and not the sum of the fills"];
    .qunit.assertEquals[(first r 1)`violations;2;"and both on the order's own row"];
    .qunit.assertEquals[(first r 1)`final_status;`filled;"the order is as reported, not repaired"]};

.qt.qpipe.job.order_lifecycle.test_a_report_of_an_exec_id_twice_counts_once:{[t]
    ev:.qt.qpipe.job.order_lifecycle.of[.qt.qpipe.job.order_lifecycle.events[];(.qt.fixture.dropcopy.id "V0-1")];
    again:update source_time:source_time+0D00:00:00.000000001 from select from ev where exec_type=`partial_fill;
    r:.qt.qpipe.job.order_lifecycle.try `source_time xasc ev,again;
    .qunit.assertEquals[r 0;(enlist `duplicate_exec_id)!enlist 1j;"the second report of the fill is flagged"];
    .qunit.assertTrue[.qt.support.approx[1e-12;(first r 1)`filled_qty;sum ev`last_qty];"and not applied twice"]};

.qt.qpipe.job.order_lifecycle.test_a_report_of_an_order_never_seen_is_flagged_and_publishes_nothing:{[t]
    ev:.qt.qpipe.job.order_lifecycle.of[.qt.qpipe.job.order_lifecycle.events[];(.qt.fixture.dropcopy.id "V0-0")];
    r:.qt.qpipe.job.order_lifecycle.try select from ev where exec_type=`fill;
    .qunit.assertEquals[(r 0;count r 1);((enlist `unknown_order)!enlist 1j;0);"flagged, and no order is invented for it"]};

.qt.qpipe.job.order_lifecycle.test_a_replace_of_an_unknown_order_is_flagged:{[t]
    ev:.qt.qpipe.job.order_lifecycle.of[.qt.qpipe.job.order_lifecycle.events[];(.qt.fixture.dropcopy.id "V0-2")];
    r:.qt.qpipe.job.order_lifecycle.try select from ev where exec_type=`replaced;
    .qunit.assertEquals[(r 0;count r 1);((enlist `bad_replace)!enlist 1j;0);"a replace names an order the job does not hold"]};

.qt.qpipe.job.order_lifecycle.test_a_second_ack_and_a_reject_after_an_ack_are_flagged:{[t]
    ev:.qt.qpipe.job.order_lifecycle.of[.qt.qpipe.job.order_lifecycle.events[];(.qt.fixture.dropcopy.id "V0-0")];
    ack:select from ev where exec_type=`new;
    rej:update exec_type:`rejected, ord_status:`rejected, exec_id:enlist "REJ-1", source_time:source_time+0D00:00:00.000000002 from ack;
    r:.qt.qpipe.job.order_lifecycle.try ack,(update exec_id:enlist "ACK-2", source_time:source_time+0D00:00:00.000000001 from ack),rej;
    .qunit.assertEquals[r 0;`duplicate_ack`reject_after_ack!1 1j;"both are flagged, neither applied"];
    .qunit.assertEquals[count r 1;0;"and the order is still working"]};

.qt.qpipe.job.order_lifecycle.test_a_fill_beyond_the_order_quantity_is_flagged_as_an_overfill:{[t]
    ev:.qt.qpipe.job.order_lifecycle.of[.qt.qpipe.job.order_lifecycle.events[];(.qt.fixture.dropcopy.id "V0-0")];
    big:update last_qty:5f, cum_qty:5f from ev where exec_type=`fill;
    r:.qt.qpipe.job.order_lifecycle.try big;
    .qunit.assertTrue[`overfill in key r 0;"an overfill is named"];
    .qunit.assertEquals[(first r 1)`filled_qty;5.04;"and applied as reported: more than was ordered"]};

.qt.qpipe.job.order_lifecycle.test_the_job_publishes_only_the_declared_tables:{[t]
    d:.qetl.job.stream.def `order_lifecycle;
    .qunit.assertEquals[d`outputs;`order_lifecycle`order_open;"the lifecycle and its carry"];
    .qunit.assertEquals[d`carry;`state`table`keep!(`open;`order_open;.qpipe.transform.order_lifecycle.drop_ended);"the carry is the working orders (#3429)"];
    .qunit.assertEquals[cols .qpipe.transform.order_lifecycle.fresh[];(cols .qetl.plant.published `order_open) except `carried_to;"the state is order_open without its stamp, key first"]};

/ What tests/q/test_job_output_contracts.q drives: a parent's reports, a part-filled order left working, end of day, and the shell's snapshot, so order_lifecycle (ended and open) and order_open are all published, held to the plant's shapes.
.qt.qpipe.job.order_lifecycle.contract_driver:{[]
    ev:.qt.fixture.dropcopy.events 1;
    .qetl.job.stream.reset `order_lifecycle;
    .qpipe.job.order_lifecycle.on_batch[`order_events;ev];
    working:update order_id:2#enlist "VO", cl_ord_id:2#enlist "CO", exec_id:("XO1";"XO2") from select from ev where order_id~\:(.qt.fixture.dropcopy.id "V0-0"), exec_type in `new`partial_fill;
    .qpipe.job.order_lifecycle.on_batch[`order_events;working];
    .qetl.job.stream.snapshot `order_lifecycle;
    .qpipe.job.order_lifecycle.on_endofday 2026.10.09;
    .qetl.job.stream.reset `order_lifecycle}

/ --- the machine, report by report (#3198) -----------------------------------

/ One order's report: an order of the venue xsim, ClOrdID C1, with the changes given.
/ @param d a dict of the order_events columns that differ from the base report
.qt.qpipe.job.order_lifecycle.report:{[d]
    base:`source_time`sending_time`venue`sym`order_id`cl_ord_id`orig_cl_ord_id`parent_id`exec_id`exec_type`ord_status`side`order_qty`price`last_qty`last_px`cum_qty`leaves_qty`avg_px`fee`fee_ccy`text`topic`partition`offset`broker_time!(
        0Np;0Np;`xsim;`BTC;"V1";"C1";"";"P1";"E";`new;`new;1j;0n;0n;0n;0n;0n;0n;0n;0n;`;"";`t;0j;0j;0Np);
    r:base,d;
    r[`sending_time]:r`source_time;
    r}

/ The machine, fresh, over reports given as dicts of their changes.
.qt.qpipe.job.order_lifecycle.machine:{[ds]
    ev:(.qetl.plant.published `order_events) upsert .qt.qpipe.job.order_lifecycle.report each ds;
    .qpipe.transform.order_lifecycle.apply[.qpipe.transform.order_lifecycle.fresh[];ev]}

.qt.qpipe.job.order_lifecycle.t0:2026.10.01D10:00:00

.qt.qpipe.job.order_lifecycle.test_an_ack_without_quantity_or_limit_keeps_the_orders:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E0";`pending_new;`pending_new;1f;100f);
        `source_time`exec_id`exec_type`ord_status!(t0+1;"E1";`new;`new);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+2;"E2";`partial_fill;`partially_filled;0.5;100f;0.5));
    o:first 0!r`state;
    .qunit.assertEquals[(o`order_qty;o`price);(1f;100f);"an ack with no 38 or 44 leaves what pending_new stated"];
    .qunit.assertEquals[count r`violations;0;"so half a fill of 1 is no overfill"]};

.qt.qpipe.job.order_lifecycle.test_the_first_ack_after_a_fill_that_overtook_it_is_its_ack:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E0";`pending_new;`pending_new;1f;100f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+10;"E1";`partial_fill;`partially_filled;0.5;100f;0.5);
        `source_time`exec_id`exec_type`ord_status`order_qty`price`cum_qty!(t0+12;"E2";`new;`partially_filled;1f;100f;0.5);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+20;"E3";`fill;`filled;0.5;100f;1f));
    .qunit.assertEquals[r[`violations]`name;enlist `fill_before_ack;"the fill before the ack is flagged, the ack is not a duplicate"];
    d:first r`done;
    .qunit.assertEquals[(d`ack_time;d`final_status);(t0+12;`filled);"the ack's time is kept"]};

.qt.qpipe.job.order_lifecycle.test_a_replace_reported_twice_is_applied_once_and_flagged:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    rp:`source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status`order_qty`price!(t0+1;"E1";"C2";"C1";`replaced;`replaced;2f;101f);
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E0";`new;`new;1f;100f); rp; rp;
        `source_time`exec_id`cl_ord_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+2;"E2";"C2";`fill;`filled;2f;101f;2f));
    .qunit.assertEquals[r[`violations]`name;enlist `duplicate_replace;"the second report of the replace is named"];
    d:first r`done;
    .qunit.assertEquals[(d`n_replaces;d`violations);1 1j;"applied once, and counted on the row"]};

.qt.qpipe.job.order_lifecycle.rows_of:{[ds]
    ev:(.qetl.plant.published `order_events) upsert .qt.qpipe.job.order_lifecycle.report each ds;
    ev}

/ The machine over the reports in one call and one call per report: the state and the violations, without the order of the keys.
.qt.qpipe.job.order_lifecycle.both_ways:{[ds]
    ev:.qt.qpipe.job.order_lifecycle.rows_of ds;
    one:.qpipe.transform.order_lifecycle.apply[.qpipe.transform.order_lifecycle.fresh[];ev];
    s:.qpipe.transform.order_lifecycle.fresh[]; v:();
    i:0; do[count ev; r:.qpipe.transform.order_lifecycle.apply[s;ev enlist i]; s:r`state; v,:enlist r`violations; i+:1];
    (`okey xasc 0!one`state;`okey xasc 0!s;one`violations;(,/) v)}

.qt.qpipe.job.order_lifecycle.test_a_refused_replace_leaves_no_alias_in_the_batch_either:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    / C1 is filled, then replaced to C2 (refused: the order ended), then a `new` for C2: its own order, however the reports are batched
    r:.qt.qpipe.job.order_lifecycle.both_ways (
        `source_time`exec_id`order_qty`price!(t0;"E0";1f;100f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;"E1";`fill;`filled;1f;100f;1f);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status!(t0+2;"E2";"C2";"C1";`replaced;`replaced);
        `source_time`exec_id`cl_ord_id`exec_type`ord_status`order_qty`price!(t0+3;"E3";"C2";`new;`new;1f;100f));
    .qunit.assertEquals[r 0;r 1;"one call and one call per report leave the same orders"];
    .qunit.assertEquals[r 2;r 3;"and name the same violations"];
    .qunit.assertEquals[count r 0;2;"C2 is an order of its own"]};

.qt.qpipe.job.order_lifecycle.test_a_replace_to_an_id_another_order_holds_is_refused_and_named:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    r:.qt.qpipe.job.order_lifecycle.both_ways (
        `source_time`exec_id`cl_ord_id`order_id`order_qty`price!(t0;"E0";"C1";"V1";1f;100f);
        `source_time`exec_id`cl_ord_id`order_id`order_qty`price!(t0+1;"E1";"C9";"V2";1f;100f);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status!(t0+2;"E2";"C9";"C1";`replaced;`replaced));
    .qunit.assertEquals[r 0;r 1;"the same orders however the reports are batched"];
    .qunit.assertEquals[r[2]`name;enlist `replace_to_known_id;"named"];
    .qunit.assertEquals[(r 0)`n_replaces;0 0;"C1 was not replaced"]};

.qt.qpipe.job.order_lifecycle.test_a_cancel_under_its_own_clordid_ends_the_order_it_names:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`cl_ord_id`exec_type`ord_status`order_qty`price!(t0;"E0";"C1";`new;`new;1f;100f);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status!(t0+1;"E1";"C2";"C1";`pending_cancel;`pending_cancel);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status!(t0+2;"E2";"C2";"C1";`canceled;`canceled));
    .qunit.assertEquals[count r[`violations]`name;0;"the cancel of C1 under C2 is no unknown_order"];
    .qunit.assertEquals[(first r`done)`final_status;`canceled;"and the order ends"]};

.qt.qpipe.job.order_lifecycle.test_a_fill_at_a_price_or_quantity_that_cannot_be_is_refused:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    f:{[t0;n;q;p] `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+n;"E",string n;`partial_fill;`partially_filled;q;p;q)};
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E0";`new;`new;1f;100f);
        f[t0;1;0.5;0f]; f[t0;2;0.5;-1f]; f[t0;3;0w;100f]; f[t0;4;0.5;0w]);
    .qunit.assertEquals[r[`violations]`name;4#`fill_without_qty;"a zero or negative price and an infinite quantity or price are refused, not averaged in"]};

.qt.qpipe.job.order_lifecycle.test_a_refused_report_is_counted_on_the_orders_row:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    f1:`source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;"E1";`partial_fill;`partially_filled;0.5;100f;0.5);
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E0";`new;`new;1f;100f); f1; f1;
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0+2;"E9";`new;`new;1f;100f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+3;"E2";`partial_fill;`partially_filled;0n;100f;0.5);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+4;"E3";`fill;`filled;0.5;100f;1f));
    .qunit.assertEquals[r[`violations]`name;`duplicate_exec_id`duplicate_ack`fill_without_qty;"three reports refused, each named"];
    .qunit.assertEquals[(first r`done)`violations;3j;"and each counted on the order's row"]};

/ #3263 ETLINST-3: the job published before it moved its state, so a publish that threw
/ left the state without the batch's reports - batches are not delivered again, and every
/ later report of those orders was an unknown_order. The state now moves first.
.qt.qpipe.job.order_lifecycle.test_a_failed_publish_does_not_lose_the_batch_from_the_state:{[t]
    ev:.qt.qpipe.job.order_lifecycle.events[];
    first_half:select from ev where i<5;
    .qt.fixture.dropcopy.ready `order_lifecycle;
    .qetl.job.stream.wire[`order_lifecycle;{[t;x] '"tickerplant down"}];
    r:@[.qpipe.job.order_lifecycle.on_batch[`order_events];first_half;{x}];
    .qunit.assertEquals[r;"tickerplant down";"the publish threw"];
    held:exec cl_ord_id from 0!.qpipe.job.order_lifecycle.open;
    .qunit.assertTrue[all (distinct exec cl_ord_id from first_half where exec_type in `new`pending_new`rejected) in held;
        "and the orders the batch created are held all the same"];
    .qt.fixture.dropcopy.ready `order_lifecycle;
    .qpipe.job.order_lifecycle.open:.qpipe.transform.order_lifecycle.fresh[];
    .qpipe.job.order_lifecycle.on_batch[`order_events;first_half];
    want:.qpipe.job.order_lifecycle.open;
    .qt.fixture.dropcopy.ready `order_lifecycle;
    .qetl.job.stream.wire[`order_lifecycle;{[t;x] '"tickerplant down"}];
    @[.qpipe.job.order_lifecycle.on_batch[`order_events];first_half;{x}];
    .qunit.assertEquals[.qpipe.job.order_lifecycle.open;want;"the state is the one a working publish leaves"]};

/ --- ids with a comma, and ended orders across a restart (#3429) -----------------

/ order_events rows from report dicts, stamped by the plant at their source_time.
.qt.qpipe.job.order_lifecycle.events_of:{[ds]
    ev:(.qetl.plant.published `order_events) upsert .qt.qpipe.job.order_lifecycle.report each ds;
    `time xcols update time:source_time from ev}

/ ETLINST3-4: a chain re-split on commas lost a replace to ClOrdID "C2,X" when its fill came in a later batch.
.qt.qpipe.job.order_lifecycle.test_a_clordid_with_a_comma_follows_its_chain_across_batches:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    ev:.qetl.plant.published[`order_events] upsert .qt.qpipe.job.order_lifecycle.report each (
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E1";`new;`new;1f;100f);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status!(t0+1;"E2";"C2,X";"C1";`replaced;`replaced);
        `source_time`exec_id`cl_ord_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+2;"E3";"C2,X";`fill;`filled;1f;100f;1f));
    one:.qpipe.transform.order_lifecycle.apply[.qpipe.transform.order_lifecycle.fresh[];ev];
    r1:.qpipe.transform.order_lifecycle.apply[.qpipe.transform.order_lifecycle.fresh[];2#ev];
    two:.qpipe.transform.order_lifecycle.apply[r1`state;2_ev];
    .qunit.assertEquals[(count one`done;count two`done);1 1;"the fill ends the order in one batch and in two"];
    .qunit.assertEquals[count two`violations;0;"and no report is an unknown_order"];
    .qunit.assertEquals[.qpipe.transform.order_lifecycle.ids first exec chain from 0!two`state;("C1";"C2,X");"the chain holds the ClOrdID whole"]};

/ ETLINST3-4: an ExecID with a comma split into two ids, so another ExecID that was one of the halves read as a duplicate.
.qt.qpipe.job.order_lifecycle.test_an_exec_id_with_a_comma_is_one_exec_id:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E0";`new;`new;2f;100f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;"E1,X";`partial_fill;`partially_filled;1f;100f;1f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+2;"E1,X";`partial_fill;`partially_filled;1f;100f;1f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+3;"E1";`fill;`filled;1f;100f;2f));
    .qunit.assertEquals[r[`violations]`name;enlist `duplicate_exec_id;"only the second report of E1,X is a duplicate - E1 is not"];
    d:first r`done;
    .qunit.assertEquals[(d`n_fills;d`filled_qty);(2;2f);"both fills are applied"];
    .qunit.assertEquals[.qpipe.transform.order_lifecycle.ids d`fill_ids;("E1,X";"E1");"and fill_ids gives each ExecID back whole"]};

/ ETLINST3-9: the snapshot carried the day's ended orders, which the running job drops at end of day, so a report of one
/ after the roll was an unknown_order live and a fill_after_terminal after a restart. The carry now keeps only the
/ working orders - and drops the ended ones from a snapshot written before it did.
.qt.qpipe.job.order_lifecycle.test_a_restart_holds_no_order_the_running_job_dropped_at_end_of_day:{[t]
    t0:2026.10.09D23:00:00;
    d1:.qt.qpipe.job.order_lifecycle.events_of (
        `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E1";`new;`new;1f;100f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;"E2";`fill;`filled;1f;100f;1f);
        `source_time`exec_id`cl_ord_id`exec_type`ord_status`order_qty`price!(t0+2;"E3";"C9";`new;`new;1f;100f));
    late:.qt.qpipe.job.order_lifecycle.events_of enlist `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(2026.10.10D00:00:05;"E4";`fill;`filled;1f;100f;1f);
    .qt.fixture.dropcopy.ready `order_lifecycle;
    h:.qetl.job.stream.handler `order_lifecycle;
    h[`order_events;d1];
    .qunit.assertEquals[.qetl.job.stream.snapshot `order_lifecycle;1;"the snapshot carries the working order only"];
    snap:update time:2026.10.10D00:00:01 from .qt.fixture.dropcopy.rows_of `order_open;
    .qpipe.job.order_lifecycle.on_endofday 2026.10.09;
    .qpipe.job.order_lifecycle.violations:(`symbol$())!`long$();
    h[`order_events;late];
    left:(.qpipe.job.order_lifecycle.open;.qpipe.job.order_lifecycle.violations);
    .qunit.assertEquals[last left;enlist[`unknown_order]!enlist 1;"live, the late report is of an order the job no longer holds"];
    / a snapshot written before the carry kept only working orders holds the ended one too
    old:update time:2026.10.10D00:00:01, carried_to:max d1`time from 0!.qpipe.transform.order_lifecycle.apply[.qpipe.transform.order_lifecycle.fresh[];delete time from d1]`state;
    .qunit.assertEquals[2;count old;"the old snapshot held the ended order"];
    .qunit.assertEquals[.qt.qpipe.job.order_lifecycle.restarted[h;late] each (snap;(cols snap)#old);(left;left);"restarted from either snapshot, the job holds and counts what the running one does"]};

/ The job restarted into a log that opens with snapshot s and then holds the reports late: its state and its counts.
.qt.qpipe.job.order_lifecycle.restarted:{[h;late;s]
    .qetl.job.stream.reset `order_lifecycle;
    `.qetl.job.stream.replaying set 1b;
    h[`order_open;s];
    h[`order_events;late];
    `.qetl.job.stream.replaying set 0b;
    .qetl.job.stream.replayed `order_lifecycle;
    (.qpipe.job.order_lifecycle.open;.qpipe.job.order_lifecycle.violations)}

/ a plant day that rolls inside a window publishes its open rows there, with no report between the roll and UTC midnight (#2)
.qt.qpipe.job.order_lifecycle.test_a_window_publishes_the_open_rows_of_a_day_rolling_inside_it:{[t]
    old:(.qetl.io.calendar;.qetl.io.native_day_fn);
    .qetl.io.calendar:"stub";
    .qetl.io.native_day_fn:{[x] `date$x+0D02};
    ev:.qetl.plant.shape `order_events;
    r:{[ev;tm;cl;st] x:first ev; x[`time`source_time`cl_ord_id`exec_type`ord_status`order_qty]:(tm;tm;cl;st;st;1e6); x}[ev]'[2026.10.09D10:00 2026.10.09D10:00:01;("A";"A");`pending_new`new];
    r:update offset:til count r from r;
    out:.[.qpipe.transform.order_lifecycle.replay;(r;2026.10.09D00:00 2026.10.10D00:00);{x}];
    .qetl.io.calendar:old 0; .qetl.io.native_day_fn:old 1;
    .qunit.assertEquals[(out`time;out`cl_ord_id;out`final_status);(enlist 2026.10.09D22:00;enlist "A";enlist `open);"the roll's snapshot lands in the window holding the roll"]}

/ --- FIX 4.4's other reports (hunt 1220 orders #1-#3) ----------------------------

.qt.qpipe.job.order_lifecycle.test_a_fill_that_completes_the_order_ends_it_whatever_its_ord_status:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    / FIX's OrdStatus precedence reports the completing fill as pending_cancel (6 outranks 2)
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`order_qty`price!(t0;"E0";10f;100f);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status!(t0+1;"E1";"C2";"C1";`pending_cancel;`pending_cancel);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+2;"E2";`trade;`pending_cancel;10f;100f;10f));
    .qunit.assertEquals[(first r`done)`final_status`filled_qty;(`filled;10f);"filled, and published once"];
    .qunit.assertEquals[count r`done;1;"one row"]};

.qt.qpipe.job.order_lifecycle.test_a_replace_that_cuts_the_quantity_to_what_filled_ends_the_order:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`order_qty`price!(t0;"E0";10f;100f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;"E1";`trade;`partially_filled;4f;100f;4f);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status`order_qty`cum_qty!(t0+2;"E2";"C2";"C1";`replaced;`filled;4f;4f));
    .qunit.assertEquals[(first r`done)`final_status`order_qty`n_replaces;(`filled;4f;1);"the replace to the cum qty ends it filled"]};

.qt.qpipe.job.order_lifecycle.test_a_bust_removes_its_fill_from_a_working_order:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    f:{[t0;n;q;p;c] `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+n;"E",string n;`trade;`partially_filled;q;p;c)};
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`order_qty`price!(t0;"E0";20f;100f); f[t0;1;4f;100f;4f]; f[t0;2;6f;101f;10f];
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty`avg_px!(t0+3;"E3";`trade_cancel;`partially_filled;6f;101f;4f;100f));
    o:first 0!r`state;
    .qunit.assertEquals[(o`status;o`filled_qty;o`avg_px;o`n_fills);(`partially_filled;4f;100f;1);"the bust takes the 6 at 101 back out"];
    .qunit.assertEquals[count r`violations;0;"a bust lowering CumQty is no cum_qty_decreased"]};

/ An ended order's row is published once (order_lifecycle's contract): a bust or correction after its end is named, and
/ changes neither the row nor what order_latency and parent_rollup read (review of hunt 1220 orders #3).
.qt.qpipe.job.order_lifecycle.test_a_bust_or_correction_after_the_end_is_flagged_and_publishes_nothing:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`order_qty`price!(t0;"E0";10f;100f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;"E1";`fill;`filled;10f;100f;10f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty`avg_px!(t0+2;"E2";`trade_correct;`filled;10f;99f;10f;99f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty`avg_px!(t0+3;"E3";`trade_cancel;`new;10f;99f;0f;0f));
    .qunit.assertEquals[r[`done]`avg_px;enlist 100f;"published once, at its end"];
    .qunit.assertEquals[r[`violations]`name;2#`fill_after_terminal;"both named"];
    .qunit.assertEquals[(first 0!r`state)`status`filled_qty;(`filled;10f);"and the order is as it ended"]};

/ A fill during a pending replace that reaches the order's current quantity does not end it: the replace raises it
/ (FIX 4.4, 39=E). The pending replace names the order in 41 and is no unknown_order (review of hunt 1220 orders #1).
.qt.qpipe.job.order_lifecycle.test_a_fill_during_a_pending_replace_does_not_end_the_order:{[t]
    t0:.qt.qpipe.job.order_lifecycle.t0;
    r:.qt.qpipe.job.order_lifecycle.machine (
        `source_time`exec_id`order_qty`price!(t0;"E0";10f;100f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;"E1";`trade;`partially_filled;6f;100f;6f);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status`cum_qty!(t0+2;"E2";"C2";"C1";`pending_replace;`pending_replace;6f);
        `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+3;"E3";`trade;`pending_replace;4f;100f;10f);
        `source_time`exec_id`cl_ord_id`orig_cl_ord_id`exec_type`ord_status`order_qty`cum_qty!(t0+4;"E4";"C2";"C1";`replaced;`partially_filled;20f;10f);
        `source_time`exec_id`cl_ord_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+5;"E5";"C2";`fill;`filled;10f;100f;20f));
    d:first r`done;
    .qunit.assertEquals[(count r`done;d`final_status;d`order_qty;d`filled_qty;d`n_fills;d`n_replaces);(1;`filled;20f;20f;3;1);"filled at the raised 20, three fills, one replace"];
    .qunit.assertEquals[count r`violations;0;"no violation"]};

/ A job down across end of day replays the missed days (catch_up) without the roll between them: the first day's
/ ended order stayed in its state, so the next day's order reusing the ClOrdID was refused as event_after_terminal.
/ The replay now runs the job's own end of day after each day, as the running job does at its roll.
.qt.qpipe.job.order_lifecycle.test_a_replayed_missed_day_ends_before_the_next_one_begins:{[t]
    new:{[tm;id] `source_time`exec_id`exec_type`ord_status`order_qty`price!(tm;id;`new;`new;1f;100f)};
    end:{[tm;id] `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(tm;id;`fill;`filled;1f;100f;1f)};
    d1:.qt.qpipe.job.order_lifecycle.events_of (new[2026.10.09D10:00:00;"E1"];end[2026.10.09D10:00:01;"E2"]);
    d2:.qt.qpipe.job.order_lifecycle.events_of enlist new[2026.10.10D10:00:00;"E3"];
    system "mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    .qt.fixture.dropcopy.ready `order_lifecycle;
    h:.qetl.job.stream.handler `order_lifecycle;
    p:.qetl.job.stream.carry_marker_path `order_lifecycle;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    .qetl.job.bounded.state.durable_set[p;([] last_end_of_day:enlist 2026.10.08)];
    logs:((2026.10.09;enlist (`order_events;d1));(2026.10.10;enlist (`order_events;d2)));
    tr:`plant_day`earlier_days!({[unused] 2026.10.11};{[l;tbls;a;b] raze l[;1] where l[;0] within (a;b)}[logs]);
    `.qetl.job.stream.replaying set 1b;
    .qetl.job.stream.catch_up[`order_lifecycle;tr;enlist `order_events;h];
    `.qetl.job.stream.replaying set 0b;
    system "rm -f ",p,"*";
    .qunit.assertEquals[(count .qpipe.job.order_lifecycle.open;.qpipe.job.order_lifecycle.violations);(1;(`symbol$())!`long$());"only the second day's order is held, and nothing was refused"]};

/ A resubscription across a roll replays the plant's day logs and ends each day for the job, so what it publishes is what an
/ uninterrupted run publishes: the open row of the order working at the roll, once, and the order that ended after it, found and
/ finished. (torq_pipeline.q's sub_replay_missed_days; the current day's replay is the plant's, here the rows through upd.)
.qt.qpipe.job.order_lifecycle.across_roll:{[interrupted;retry]
    t0:2026.10.09D23:00:00;
    d1a:.qt.qpipe.job.order_lifecycle.events_of enlist `source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;"E1";`new;`new;2f;100f);
    d1b:.qt.qpipe.job.order_lifecycle.events_of enlist `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;"E2";`partial_fill;`partially_filled;1f;100f;1f);
    d2:.qt.qpipe.job.order_lifecycle.events_of enlist `source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(2026.10.10D00:00:05;"E3";`fill;`filled;1f;100f;1f);
    .qt.fixture.dropcopy.ready `order_lifecycle;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[]; system "rm -f ",.qetl.job.stream.carry_marker_path[`order_lifecycle],"*";
    had:.qetl.job.stream.running; `.qetl.job.stream.running set enlist `order_lifecycle; `.qetl.job.stream.eod_seen set (`symbol$())!`date$();
    h:.qetl.job.stream.handler `order_lifecycle;
    `upd set .qtorq.sub_upd[`order_lifecycle;h];
    `.qtorq.sub_job set `order_lifecycle;
    .qtorq.sub_upd[`order_lifecycle;h][`order_events;d1a];
    if[interrupted;
        hooks:`earlier_days`plant_day`has_log!({[b;t;a;z] $[a=2026.10.09; enlist (`order_events;b); ()]}[d1a,d1b];{[u] 2026.10.10};{[d] 1b});
        `.qtorq.sub_since set .qtorq.sub_hwm;
        .qtorq.sub_replay_missed_days[`order_events;hooks];
        if[retry; `.qtorq.sub_since set .qtorq.sub_hwm; .qtorq.sub_replay_missed_days[`order_events;hooks]]];
    if[not interrupted; .qtorq.sub_upd[`order_lifecycle;h][`order_events;d1b]; .qetl.job.stream.end_of_day 2026.10.09];
    .qtorq.sub_upd[`order_lifecycle;h][`order_events;d2];
    r:.qt.fixture.dropcopy.rows_of `order_lifecycle;
    `.qetl.job.stream.running set had;
    ![`.;();0b;enlist `upd];
    `.qtorq.sub_since set (`symbol$())!`timestamp$();
    `.qtorq.sub_hwm set (`symbol$())!`timestamp$();
    `final_status`filled_qty xasc select cl_ord_id, final_status, filled_qty from r}

.qt.qpipe.job.order_lifecycle.test_a_resubscription_across_a_roll_publishes_what_an_uninterrupted_run_does:{[t]
    system "mkdir -p build/test-status"; setenv[`UQF_STATUS_DIR;"build/test-status"];
    live:.qt.qpipe.job.order_lifecycle.across_roll[0b;0b];
    gap:.qt.qpipe.job.order_lifecycle.across_roll[1b;0b];
    .qunit.assertEquals[gap;live;"the same rows: the open row of the roll once, and the order that ended after it"];
    .qunit.assertEquals[count select from live where final_status=`open;1;"and the roll did publish one open row"];
    again:.qt.qpipe.job.order_lifecycle.across_roll[1b;1b];
    .qunit.assertEquals[again;live;"a retried resubscription ends the day once: no double row"]};
