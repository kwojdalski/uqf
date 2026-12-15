/ test_window_order.q - a bounded run from its newest window to its oldest (src/etl/core/window_order.q, #3456).
/ .
/ One worker over two days in 6-hour windows, writing a real HDB. Its key is `id` alone, and id 7 is
/ published at 10:00 on the second day and corrected at 20:00: the case where the order of the writes
/ would decide what is stored.

.qt.qetl.window_order.src:"build/test-window-order-src"
.qt.qetl.window_order.out:"build/test-window-order-hdb"
.qt.qetl.window_order.d1:2026.10.09D00:00:00.000000000
.qt.qetl.window_order.d2:2026.10.10D00:00:00.000000000
.qt.qetl.window_order.d3:2026.10.11D00:00:00.000000000
.qt.qetl.window_order.shape:([] time:`timestamp$(); sym:`symbol$(); id:`long$(); px:`float$())

/ An event every 6 hours from 02:00, and id 7's two versions.
.qt.qetl.window_order.events:{[]
    ts:.qt.qetl.window_order.d1+0D02:00+0D06:00*til 8;
    `time xasc ([] time:ts; sym:8#`B`A; id:100+til 8; px:`float$til 8),
        ([] time:.qt.qetl.window_order.d2+0D10:00 0D20:00; sym:`A`A; id:7 7; px:100 105f)}

.qt.qetl.window_order.beforeNamespace_define:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    .qetl.source.define[`wo_src;
        `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport!
        (`wo_src;`trades;`time;`id;`time`sym`id`px;"psjf";
         {[h;range_from;range_to]
            .qetl.source.local[h;{[read;from_ts;to_ts]
                select time, sym:`$string sym, id, px from read[`trades;from_ts;to_ts] where time>=from_ts, time<to_ts
              };range_from;range_to]};
         {[] ([] time:enlist 2026.10.09D10:00; sym:enlist `A; id:enlist 99; px:enlist 0f)};
         `UTC;`local)];
    .qetl.transform.define[`wo_passthrough;`inputs`output`fn`examples!(
        enlist[`batch]!enlist .qt.qetl.window_order.shape;.qt.qetl.window_order.shape;{[batch] batch};
        enlist `inputs`expected!(
            enlist[`batch]!enlist ([] time:enlist 2026.10.09D10:00; sym:enlist `A; id:enlist 1; px:enlist 1f);
            ([] time:enlist 2026.10.09D10:00; sym:enlist `A; id:enlist 1; px:enlist 1f)))];
    .qetl.job.bounded.define[`wo_backfill;
        `source`outputs`width`transform!(`wo_src;enlist `wo_out;0D06:00;`wo_passthrough)];
    }

.qt.qetl.window_order.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_WINDOW_ORDER;""];
    .qetl.job.bounded.state.release_lock `wo_backfill;
    .qetl.job.bounded.state.clear_checkpoint `wo_backfill;
    {system"rm -rf ",x; system"mkdir -p ",x} each (.qt.qetl.window_order.src;.qt.qetl.window_order.out);
    e:.qt.qetl.window_order.events[];
    {[e;d] root:hsym `$.qt.qetl.window_order.src;
        (hsym `$.qt.qetl.window_order.src,"/",string[d],"/trades/") set .Q.en[root] select from e where d=`date$time}[e] each distinct `date$e`time;
    setenv[`UQF_SOURCE_CRED_WO_SRC;.qt.qetl.window_order.src];
    .qt.qetl.window_order.real_default:.qetl.io.default;
    .qt.qetl.window_order.seen:();
    .qetl.io.default:.qetl.io.hdb[hsym `$.qt.qetl.window_order.out;`time],enlist[`on_ready]!enlist .qt.qetl.window_order.on_ready;
    }

.qt.qetl.window_order.tearDown_restore:{[]
    .qpipe.job.wo_backfill.cleanup[];
    .qetl.io.default:.qt.qetl.window_order.real_default;
    .qetl.cfg.reset[];
    setenv[`UQF_WINDOW_ORDER;""]; setenv[`UQF_SOURCE_CRED_WO_SRC;""];
    }

/ A day's rows as they are on disk, the symbols plain; no rows for a day not there.
.qt.qetl.window_order.day:{[d]
    p:hsym `$.qt.qetl.window_order.out,"/",string[d],"/wo_out/";
    if[()~key p; :.qt.qetl.window_order.shape];
    `sym set get hsym `$.qt.qetl.window_order.out,"/sym";
    select time, sym:`$string sym, id, px from get p}

.qt.qetl.window_order.stored:{[] raze .qt.qetl.window_order.day each `date$(.qt.qetl.window_order.d1;.qt.qetl.window_order.d2)}

/ What a deployment would see each time it is told work is ready: parts still open, the rows of the
/ newest day, and whether that day is finished.
.qt.qetl.window_order.on_ready:{[status]
    d:`date$.qt.qetl.window_order.d2;
    .qt.qetl.window_order.seen,:enlist `pending`final`rows`sorted!(status`pending;status`final;count .qt.qetl.window_order.day d;
        .qetl.io.is_finished[hsym `$.qt.qetl.window_order.out;d;`wo_out]);}

.qt.qetl.window_order.spec:{[lo;hi] `source_version`range_from`range_to!(`v1;lo;hi)}
.qt.qetl.window_order.whole:{[] .qt.qetl.window_order.spec[.qt.qetl.window_order.d1;.qt.qetl.window_order.d3]}
.qt.qetl.window_order.go:{[o] .qetl.cfg.set_override[`window_order;o];}

.qt.qetl.window_order.run:{[]
    .qpipe.job.wo_backfill.init .qt.qetl.window_order.whole[];
    r:.qpipe.job.wo_backfill.run[];
    .qpipe.job.wo_backfill.cleanup[];
    r}

/ One window only, as --once runs it: an interrupted run, without a kill.
.qt.qetl.window_order.run_one:{[] .qetl.job.bounded.once.request `wo_backfill; .qt.qetl.window_order.run[]}

.qt.qetl.window_order.missing:{[]
    .qetl.coverage.missing[`wo_out;.qetl.job.bounded.partition_of `wo_backfill;`v1;.z.p;.qt.qetl.window_order.d1;.qt.qetl.window_order.d3]}

/ --- the same data, whichever way ------------------------------------------------

.qt.qetl.window_order.test_both_orders_store_the_same_rows_and_coverage:{[t]
    f:.qt.qetl.window_order.run[]; fwd:.qt.qetl.window_order.stored[]; gaps_fwd:count .qt.qetl.window_order.missing[];
    .qt.qetl.window_order.tearDown_restore[]; .qt.qetl.window_order.setUp_fresh[];
    .qt.qetl.window_order.go `newest_first;
    b:.qt.qetl.window_order.run[]; back:.qt.qetl.window_order.stored[];
    .qunit.assertEquals[(f`state`windows_completed;b`state`windows_completed);2#enlist (`completed;8);"both runs complete all eight windows"];
    .qunit.assertEquals[count fwd;9;"ten events, one of them a correction"];
    .qunit.assertEquals[back;fwd;"the stored rows are the same, in the same order"];
    .qunit.assertEquals[(gaps_fwd;count .qt.qetl.window_order.missing[]);0 0;"and neither leaves a gap"]};

.qt.qetl.window_order.test_a_correction_is_not_undone_by_the_older_window:{[t]
    .qt.qetl.window_order.go `newest_first;
    .qt.qetl.window_order.run[];
    .qunit.assertEquals[exec px from .qt.qetl.window_order.stored[] where id=7;enlist 105f;"the 20:00 correction stays, though 10:00 was written after it"]};

/ --- newest hours first, and usable ----------------------------------------------

.qt.qetl.window_order.test_the_plan_is_the_same_windows_reversed:{[t]
    fwd:(.qetl.job.bounded.plan_only[`wo_backfill;.qt.qetl.window_order.whole[]])`plan;
    .qt.qetl.window_order.go `newest_first;
    back:(.qetl.job.bounded.plan_only[`wo_backfill;.qt.qetl.window_order.whole[]])`plan;
    .qunit.assertEquals[back;reverse fwd;"the same eight windows, the other way"];
    .qunit.assertEquals[value first back;(.qt.qetl.window_order.d2+0D18:00;.qt.qetl.window_order.d3);"18:00 to midnight of the last day is first"]};

.qt.qetl.window_order.test_each_window_is_finished_before_the_next_is_read:{[t]
    .qt.qetl.window_order.go `newest_first;
    .qt.qetl.window_order.run[];
    first4:4#.qt.qetl.window_order.seen;
    .qunit.assertEquals[first4`rows;2 3 4 5;"the newest day fills from its last six hours back; 10:00's old version adds no row"];
    .qunit.assertEquals[first4`pending;0 0 0 0;"nothing is left open, so the HDB may reload after any of them"];
    .qunit.assertTrue[all first4`sorted;"and the day is sorted and attributed each time"]};

.qt.qetl.window_order.test_oldest_first_still_finishes_a_day_once_it_is_past:{[t]
    .qt.qetl.window_order.run[];
    .qunit.assertEquals[.qt.qetl.window_order.seen`pending;1 1 1 0 1 1 1 0 0;"a day is open until its last window, as before"]};

/ --- progress, and stopping half way ----------------------------------------------

.qt.qetl.window_order.test_the_cursor_is_the_start_of_the_oldest_window_done:{[t]
    .qt.qetl.window_order.go `newest_first;
    r:.qt.qetl.window_order.run_one[];
    c:.qt.qetl.window_order.d2+0D18:00;
    s:.qt.qetl.window_order.whole[];
    .qunit.assertEquals[r`windows_completed`cursor;(1;c);"one window done, back to 18:00"];
    .qunit.assertEquals[.qetl.job.bounded.state.load_checkpoint[`wo_backfill;.qetl.window_order.stamped s];c;"and the checkpoint says so"];
    .qunit.assertTrue[null .qetl.job.bounded.state.load_checkpoint[`wo_backfill;s];"a forward run does not read it as its own progress"];
    .qt.qetl.window_order.run_one[];
    .qunit.assertEquals[.qetl.job.bounded.state.load_checkpoint[`wo_backfill;.qetl.window_order.stamped s];.qt.qetl.window_order.d2+0D12:00;"the next run takes it further back"]};

.qt.qetl.window_order.test_a_run_stopped_half_way_is_completed_in_either_order:{[t]
    {[o]
        .qt.qetl.window_order.tearDown_restore[]; .qt.qetl.window_order.setUp_fresh[];
        .qt.qetl.window_order.go `newest_first;
        .qt.qetl.window_order.run_one[]; .qt.qetl.window_order.run_one[];
        .qt.qetl.window_order.go o;
        r:.qt.qetl.window_order.run[];
        .qunit.assertEquals[r`state`windows_completed;(`completed;6);"only the six windows left are done, going ",string o];
        .qunit.assertEquals[count .qt.qetl.window_order.missing[];0;"and the range is covered, going ",string o];
        } each `newest_first`oldest_first;
    }

.qt.qetl.window_order.test_a_checkpoint_from_before_the_setting_is_a_forward_runs:{[t]
    s:.qt.qetl.window_order.whole[];
    .qetl.job.bounded.state.save_checkpoint[`wo_backfill;s;.qt.qetl.window_order.d2];
    .qunit.assertTrue[not `window_order in key .qetl.job.bounded.state.read_json_dict .qetl.job.bounded.state.checkpoint_path `wo_backfill;"a forward run's file is as it always was"];
    .qunit.assertEquals[.qetl.job.bounded.state.load_checkpoint[`wo_backfill;s];.qt.qetl.window_order.d2;"and still reads"]};

.qt.qetl.window_order.test_a_cursor_against_the_runs_order_is_refused:{[t]
    .qt.qetl.window_order.go `newest_first;
    d:(.qt.qetl.window_order.d1;.qt.qetl.window_order.d2);
    .qunit.assertEquals[.qetl.job.bounded.advanced_to[`wo_backfill;d 1;d 0];d 0;"back is the way this run goes"];
    .qunit.assertThrows[{.qetl.job.bounded.advanced_to[`wo_backfill;x 0;x 1]};d;"*in a run that goes newest_first - a window was done out of the planned order";"forward is not"];
    .qunit.assertThrows[{.qetl.job.bounded.advanced_to[`wo_backfill;x;x]};d 0;"cursor for wo_backfill would move from *";"nor is standing still"]};

/ --- refusals -------------------------------------------------------------------

.qt.qetl.window_order.test_a_strategy_that_keeps_the_first_row_is_refused_before_anything_is_written:{[t]
    .qt.qetl.window_order.go `newest_first;
    {[oc]
        .qetl.cfg.set_override[`on_conflict;oc];
        .qunit.assertThrows[{.qpipe.job.wo_backfill.init x};.qt.qetl.window_order.whole[];
            "window_order newest_first: wo_backfill under on_conflict ",string[oc]," keeps whichever row came first*";"refused: ",string oc]} each `ignore`fill`fail;
    .qunit.assertEquals[count .qt.qetl.window_order.stored[];0;"nothing was written"];
    .qt.qetl.window_order.go `oldest_first;
    .qetl.cfg.set_override[`on_conflict;`ignore];
    .qunit.assertEquals[(.qetl.job.bounded.validate[`wo_backfill;.qt.qetl.window_order.whole[]])`state;`validated;"oldest first takes it as ever"]};

.qt.qetl.window_order.test_every_shipped_worker_may_run_newest_first:{[t]
    .qt.qetl.window_order.go `newest_first;
    w:.qetl.job.bounded.defined[];
    .qunit.assertEquals[.qetl.job.bounded.require_orderable each w;w;"each has a key or a strategy the order cannot change"]};

.qt.qetl.window_order.test_the_flag_sets_the_order_and_a_typo_is_refused:{[t]
    parsed:{.qetl.job.bounded.use_window_order["demo";.Q.opt x]};
    .qunit.assertEquals[parsed ();`oldest_first;"not given, oldest first"];
    .qunit.assertThrows[parsed;("-window_order";"newest");"window_order must be one of oldest_first, newest_first - not newest";"a typo"];
    setenv[`UQF_WINDOW_ORDER;"oldest_first"];
    .qunit.assertThrows[parsed;("-window_order";"newest_first");"demo: -window_order newest_first (uqs --window-order newest_first) would be ignored*";"a variable that outranks the flag"];
    setenv[`UQF_WINDOW_ORDER;""];
    .qunit.assertEquals[parsed ("-window_order";"newest_first");`newest_first;"given"]};

/ --- the rule for a key already there -----------------------------------------------

.qt.qetl.window_order.test_only_a_row_at_or_after_the_windows_end_outranks_the_batch:{[t]
    h:{2026.01.01D00:00+0D01:00*x};
    held:([] id:1 2 3 4; t:h 20 12 11 1; v:4#0);
    batch:([] id:1 2 3 4 5; t:h 5#10; v:5#1);
    o:`row_key`time_column`range_to!(`id;`t;h 12);
    done:([] range_from:enlist h 12; range_to:enlist h 24);
    .qunit.assertEquals[exec id from .qetl.io.without_superseded[held;batch;o,enlist[`keep_later]!enlist done];3 4 5;"later, and exactly at the exclusive end, stay; inside, before and new are written"];
    .qunit.assertEquals[exec id from .qetl.io.without_superseded[held;batch;o,enlist[`keep_later]!enlist 0#done];1 2 3 4 5;"a later row no window of this version holds is a stale one: the restated row replaces it (#3537 ETL-2)"];
    .qunit.assertEquals[.qetl.io.without_superseded[held;batch;o];batch;"a forward run drops nothing"]};

.qt.qetl.window_order.test_the_memory_manager_keeps_the_later_row_too:{[t]
    .qetl.io.default:.qetl.io.memory;
    `wo_out set .qt.qetl.window_order.shape;
    .qt.qetl.window_order.go `newest_first;
    .qt.qetl.window_order.run[];
    r:exec px from (value `wo_out) where id=7;
    ![`.;();0b;enlist `wo_out];
    .qunit.assertEquals[r;enlist 105f;"the correction stays"]};

/ #3461: a newest-first run says so in its facts, which `uqs job runs show` reads to re-run it
/ the same way; an oldest-first run records nothing, the default being what a re-run takes.
.qt.qetl.window_order.test_a_newest_first_run_records_its_order_as_a_fact:{[t]
    fact:{[] exec text from .qetl.run.meta_table[] where label=`window_order, run_id=last exec run_id from .qetl.run.runs[]};
    .qt.qetl.window_order.run[];
    fwd:fact[];
    .qt.qetl.window_order.tearDown_restore[]; .qt.qetl.window_order.setUp_fresh[];
    .qt.qetl.window_order.go `newest_first;
    .qt.qetl.window_order.run[];
    .qunit.assertEquals[(fwd;fact[]);(();enlist "newest_first");"recorded for the newest-first run only"]};
