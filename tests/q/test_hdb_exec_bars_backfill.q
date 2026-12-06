/ test_hdb_exec_bars_backfill.q - the bounded exec-bars worker's window_column (#1143).
/ .
/ The output's `time` is the bar's END (bar_start+width). Without a
/ window_column, `replace cleared a window on `time`, so the window
/ [11:00;12:00) deleted the 10:59 bar (time 11:00) the previous window wrote.
/ The fixture is swapped for one fill in each of two windows.


/ Its own status directory: the runs here write status and outcome files, and
/ without this the suite borrowed the one an earlier suite had set - so run
/ alone (a selected subset, #1690) it wrote to "/status" and failed.
.qt.qpipe.job.hdb_exec_bars_backfill.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qpipe.job.hdb_exec_bars_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

/ One fill at 10:59:30 (window 10:00) and one at 11:00:30 (window 11:00).
.qt.qpipe.job.hdb_exec_bars_backfill.two_window_fills:{[]
    ([] source_time:2026.10.09D10:59:30 2026.10.09D11:00:30; sym:`EURUSD`EURUSD;
        venue:`fx`fx; fill_id:("f1";"f2"); size:1e6 2e6; price:1.10 1.11)}

.qt.qpipe.job.hdb_exec_bars_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_EXECUTIONS;""];
    .qetl.job.bounded.state.release_lock `hdb_exec_bars_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_exec_bars_backfill;
    `exec_bar set 0#.qetl.plant.shape `exec_bar;
    `.qt.qpipe.job.hdb_exec_bars_backfill.orig set (.qetl.source.def `hdb_executions)`fixture;
    .qt.support.set_field[`.qetl.source.sources;`hdb_executions;`fixture;.qt.qpipe.job.hdb_exec_bars_backfill.two_window_fills];
    }

.qt.qpipe.job.hdb_exec_bars_backfill.tearDown_release:{[]
    .qt.support.set_field[`.qetl.source.sources;`hdb_executions;`fixture;.qt.qpipe.job.hdb_exec_bars_backfill.orig];
    .qpipe.job.hdb_exec_bars_backfill.cleanup[];
    }

.qt.qpipe.job.hdb_exec_bars_backfill.test_the_window_column_is_bar_start_not_the_bar_end:{[t]
    .qunit.assertEquals[(.qetl.job.bounded.def `hdb_exec_bars_backfill)`window_column;`bar_start;
        "windows are cleared on the bar's start"]};

.qt.qpipe.job.hdb_exec_bars_backfill.test_replace_across_windows_keeps_the_previous_windows_last_bar:{[t]
    .qpipe.job.hdb_exec_bars_backfill.init[.qt.qpipe.job.hdb_exec_bars_backfill.spec_for[`v1;2026.10.09D10:00;2026.10.09D12:00]];
    r:.qpipe.job.hdb_exec_bars_backfill.run[];
    b:`bar_start xasc select from get `exec_bar;
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;2);"both windows ran"];
    .qunit.assertEquals[b`bar_start;2026.10.09D10:59 2026.10.09D11:00;"the 10:59 bar survives the 11:00 window's replace"];
    .qunit.assertEquals[b`volume;1e6 2e6;"each bar from its own fill"]};

.qt.qpipe.job.hdb_exec_bars_backfill.test_an_unaligned_range_is_refused_before_a_straddling_bar_is_built_twice:{[t]
    msg:"init: hdb_exec_bars_backfill builds 0D00:01:00.000000000 bars - --from and --to must be multiples of it*";
    .qunit.assertThrows[{.qpipe.job.hdb_exec_bars_backfill.init x};
        .qt.qpipe.job.hdb_exec_bars_backfill.spec_for[`v1;2026.10.09D10:00:30;2026.10.09D12:00];msg;"an unaligned --from is refused"];
    .qunit.assertThrows[{.qpipe.job.hdb_exec_bars_backfill.init x};
        .qt.qpipe.job.hdb_exec_bars_backfill.spec_for[`v1;2026.10.09D10:00;2026.10.09D12:00:30];msg;"an unaligned --to is refused"]};

.qt.qpipe.job.hdb_exec_bars_backfill.test_the_declared_grain_is_the_live_bar_width:{[t]
    .qunit.assertEquals[(.qetl.job.bounded.def `hdb_exec_bars_backfill)`align;.qpipe.transform.exec_bars.width;
        "the worker cuts to the live job's bar width"]};

/ #2881: the quality check is the worker's gate. A bar with no volume, or a
/ high below its low, is refused as bar_range, each on its own; a sound bar,
/ and a one-fill bar whose high equals its low, pass.
.qt.qpipe.job.hdb_exec_bars_backfill.sound_bar:{[]
    .qpipe.job.hdb_exec_bars_backfill.bars .qt.qpipe.job.hdb_exec_bars_backfill.two_window_fills[]}

.qt.qpipe.job.hdb_exec_bars_backfill.test_the_check_passes_sound_bars:{[t]
    .qunit.assertEquals[count .qpipe.job.hdb_exec_bars_backfill.quality_check .qt.qpipe.job.hdb_exec_bars_backfill.sound_bar[];0;
        "two one-fill bars, each with volume and high = low: no failure"]};

.qt.qpipe.job.hdb_exec_bars_backfill.test_the_check_refuses_a_bar_with_no_volume:{[t]
    b:update volume:0 1e6 from .qt.qpipe.job.hdb_exec_bars_backfill.sound_bar[];
    .qunit.assertEquals[.qpipe.job.hdb_exec_bars_backfill.quality_check b;
        ([] check:enlist `bar_range; status:enlist `fail; detail:enlist "1 bar(s) with no volume, a high below the low, or a price that is not positive and finite");
        "a zero-volume bar is refused, and counted"]};

.qt.qpipe.job.hdb_exec_bars_backfill.test_the_check_refuses_a_bar_whose_high_is_below_its_low:{[t]
    b:update high:low-0.01 from .qt.qpipe.job.hdb_exec_bars_backfill.sound_bar[];
    .qunit.assertEquals[.qpipe.job.hdb_exec_bars_backfill.quality_check b;
        ([] check:enlist `bar_range; status:enlist `fail; detail:enlist "2 bar(s) with no volume, a high below the low, or a price that is not positive and finite");
        "a high below the low is refused, with volume present"]};

/ A bar priced at no market price - an infinite high or a non-positive low - is
/ refused too (#3199): the check passed them before.
.qt.qpipe.job.hdb_exec_bars_backfill.test_the_check_refuses_a_bar_priced_infinite_or_not_positive:{[t]
    msg:"1 bar(s) with no volume, a high below the low, or a price that is not positive and finite";
    b:update high:0w 1.11 from .qt.qpipe.job.hdb_exec_bars_backfill.sound_bar[];
    .qunit.assertEquals[exec detail from .qpipe.job.hdb_exec_bars_backfill.quality_check b;enlist msg;"an infinite high"];
    b:update low:-1.2 1.11 from .qt.qpipe.job.hdb_exec_bars_backfill.sound_bar[];
    .qunit.assertEquals[exec detail from .qpipe.job.hdb_exec_bars_backfill.quality_check b;enlist msg;"a negative low"]};

/ The shared aggregation (#3199): a fill priced infinite or not positive makes no
/ bar, two fills tied on source_time give one open and close in any arrival order,
/ and a fill delivered twice - one (venue; fill_id) - counts once.
.qt.qpipe.job.hdb_exec_bars_backfill.fills:{[st;px;sz;ids]
    n:count px;
    ([] source_time:st; sym:n#`EURUSD; venue:n#`fx; fill_id:ids; size:sz; price:px)}

.qt.qpipe.job.hdb_exec_bars_backfill.test_a_fill_priced_infinite_or_not_positive_makes_no_bar:{[t]
    f:.qt.qpipe.job.hdb_exec_bars_backfill.fills[2026.10.09D10:00:05 2026.10.09D10:00:10 2026.10.09D10:00:20;1.10 0w -1.2;3#1e6;("a";"b";"c")];
    b:.qpipe.job.hdb_exec_bars_backfill.bars f;
    .qunit.assertEquals[(exec high from b;exec low from b;exec trades from b);(enlist 1.10;enlist 1.10;enlist 1);"only the priced fill is barred"]};

.qt.qpipe.job.hdb_exec_bars_backfill.test_open_and_close_of_tied_fills_do_not_depend_on_arrival_order:{[t]
    f:.qt.qpipe.job.hdb_exec_bars_backfill.fills[2#2026.10.09D10:00:05;1.10 1.20;2#1e6;("a";"b")];
    one:select open, close from .qpipe.job.hdb_exec_bars_backfill.bars f;
    .qunit.assertEquals[select open, close from .qpipe.job.hdb_exec_bars_backfill.bars reverse f;one;"either arrival order, one bar"]};

.qt.qpipe.job.hdb_exec_bars_backfill.test_a_redelivered_fill_counts_once:{[t]
    f:.qt.qpipe.job.hdb_exec_bars_backfill.fills[2026.10.09D10:00:05 2026.10.09D10:00:05 2026.10.09D10:00:06;1.10 1.10 1.11;3#1e6;("7";"7";"")];
    b:.qpipe.job.hdb_exec_bars_backfill.bars f;
    .qunit.assertEquals[(exec trades from b;exec volume from b);(enlist 2;enlist 2e6);"the repeat of fill 7 is dropped; an id-less fill is kept"];
    g:update fill_id:(3#enlist "") from f;
    .qunit.assertEquals[exec trades from .qpipe.job.hdb_exec_bars_backfill.bars g;enlist 3;"fills without an id are never repeats"]};

/ A venue numbers its fills per symbol (#3312): a GBPUSD fill numbered like a
/ EURUSD one is its own fill and makes its own bar, not a dropped redelivery.
.qt.qpipe.job.hdb_exec_bars_backfill.test_a_same_id_fill_of_another_sym_makes_its_own_bar:{[t]
    f:update sym:`EURUSD`GBPUSD from .qt.qpipe.job.hdb_exec_bars_backfill.fills[2026.10.09D10:00:05 2026.10.09D10:00:06;1.10 1.30;2#1e6;("7";"7")];
    b:.qpipe.job.hdb_exec_bars_backfill.bars f;
    .qunit.assertEquals[exec sym!trades from b;`EURUSD`GBPUSD!1 1;"a bar per symbol"]};

/ The bar twins' headers promise that a window replaces what the live job wrote for it, and so they declare `replace rather than leave it
/ to an operator's override: under the default upsert a bar the live job wrote and the twin no longer produces would survive (#3264 ETLSRC-12).
.qt.qpipe.job.hdb_exec_bars_backfill.test_the_bar_twins_declare_replace:{[t]
    ws:`hdb_exec_bars_backfill`hdb_crypto_book_backfill`hdb_book_liquidity_1m_backfill`hdb_order_latency_events_backfill`hdb_order_latency_orders_backfill;
    .qunit.assertEquals[{(.qetl.job.bounded.def x)`on_conflict} each ws;5#`replace;"each declares replace"]};
