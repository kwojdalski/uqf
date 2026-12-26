/ test_stranded_fills.q - the fills no markout window reads, and the run that reaches them
/ (src/etl/core/stranded_fills.q, .qetl.source.widen_skew, -date_skew; #3471).
/ .
/ One fixture HDB. A fill is stranded when its partition is more than the source's date_skew (1) after its
/ source_time's day: on 2026.09.14 (a Monday) a fill stamped on the Friday is 3 days late, one stamped on the
/ Saturday 2 days; a fill on the Sunday is 1 day late and read, as is one stamped the same day.

.qt.qetl.stranded_fills.root:`$":build/test-stranded-hdb"

.qt.qetl.stranded_fills.beforeNamespace_hdb:{[]
    system"rm -rf build/test-stranded-hdb";
    r:.qt.qetl.stranded_fills.root;
    / arrival 2026.09.14: Friday (3 late) x2, Saturday (2 late), Sunday (1 late), same day
    (` sv r,`2026.09.14,`executions,`) set ([] source_time:2026.09.11D18:00 2026.09.11D23:59:59 2026.09.12D12:00 2026.09.13D23:00 2026.09.14D09:00; size:1 2 3 4 5);
    / arrival 2026.09.13: one Thursday fill (3 late) and an on-time one
    (` sv r,`2026.09.13,`executions,`) set ([] source_time:2026.09.10D08:00 2026.09.13D01:00; size:6 7);
    / a day with no executions table at all
    (` sv r,`2026.09.12,`other,`) set ([] x:1 2);
    }

.qt.qetl.stranded_fills.tearDown_floor:{[] .qetl.source.skew_floor:0;}

.qt.qetl.stranded_fills.test_a_fill_three_days_late_is_counted_by_arrival_and_source_date:{[t]
    r:.qetl.stranded.of_table[.qt.qetl.stranded_fills.root;`executions;1;2026.09.01;2026.09.30];
    .qunit.assertEquals[count r;3;"Thu->Sun (arrival 13th), Fri and Sat (arrival 14th); the 1-day-late and same-day fills are not"];
    .qunit.assertEquals[r`arrival;2026.09.13 2026.09.14 2026.09.14;"ascending by arrival, then source date"];
    .qunit.assertEquals[r`source_date;2026.09.10 2026.09.11 2026.09.12;"the day the fill was stamped"];
    .qunit.assertEquals[r`lag;3 3 2;"days between"];
    .qunit.assertEquals[r`n;1 2 1;"two Friday fills"];
    .qunit.assertEquals[(first r`min_time;r[`max_time] 1);(2026.09.10D08:00;2026.09.11D23:59:59);"min and max source_time"]};

.qt.qetl.stranded_fills.test_a_fill_one_day_late_and_one_on_time_are_not_counted:{[t]
    r:.qetl.stranded.of_table[.qt.qetl.stranded_fills.root;`executions;1;2026.09.14;2026.09.14];
    .qunit.assertTrue[not 2026.09.13 in r`source_date;"the Sunday fill, one day late, is read by the window of its day"];
    .qunit.assertTrue[not 2026.09.14 in r`source_date;"a same-day fill"]};

/ d > skew + 0Nd is true: a fill with no source_time read as late, on no day, and `uqs job stranded` died on the null.
.qt.qetl.stranded_fills.test_a_fill_with_no_source_time_is_not_counted:{[t]
    r:`$":build/test-stranded-nulls";
    system"rm -rf build/test-stranded-nulls";
    (` sv r,`2026.09.14,`executions,`) set ([] source_time:(0Np;2026.09.11D18:00;0Np); size:1 2 3);
    (` sv r,`2026.09.15,`executions,`) set ([] source_time:2#0Np; size:4 5);
    got:.qetl.stranded.of_table[r;`executions;1;2026.09.01;2026.09.30];
    system"rm -rf build/test-stranded-nulls";
    .qunit.assertEquals[(got`source_date;got`n);(enlist 2026.09.11;enlist 1);"the late one alone; a partition of nulls holds nothing"]};

.qt.qetl.stranded_fills.test_a_wider_skew_leaves_nothing_stranded_and_the_range_bounds_arrival:{[t]
    root:.qt.qetl.stranded_fills.root;
    .qunit.assertEquals[count .qetl.stranded.of_table[root;`executions;3;2026.09.01;2026.09.30];0;"3 days of skew read all of them"];
    .qunit.assertEquals[distinct (.qetl.stranded.of_table[root;`executions;1;2026.09.14;2026.09.14])`arrival;enlist 2026.09.14;"only the asked arrival partitions"];
    .qunit.assertEquals[count .qetl.stranded.of_table[hsym `$"build/no-such-hdb";`executions;1;2026.09.01;2026.09.30];0;"no HDB, nothing stranded"]};

.qt.qetl.stranded_fills.test_a_source_is_asked_with_its_own_table_and_declared_skew:{[t]
    r:.qetl.stranded.of_source[.qt.qetl.stranded_fills.root;`hdb_fx_markouts;2026.09.01;2026.09.30];
    .qunit.assertEquals[(distinct r`source;distinct r`skew);(enlist `hdb_fx_markouts;enlist 1);"the declared skew, not a widened one"];
    .qetl.source.widen_skew[`hdb_fx_markouts;3];
    .qunit.assertEquals[count .qetl.stranded.of_source[.qt.qetl.stranded_fills.root;`hdb_fx_markouts;2026.09.01;2026.09.30];3;"widening a run does not hide what the declaration strands"]};

.qt.qetl.stranded_fills.test_the_report_names_the_worker_and_refuses_one_without_a_date_skew:{[t]
    r:.qetl.stranded.report[.qt.qetl.stranded_fills.root;enlist `hdb_fx_markouts_backfill;2026.09.01;2026.09.30];
    .qunit.assertEquals[(distinct r`worker;sum r`n);(enlist `hdb_fx_markouts_backfill;4);"four stranded fills"];
    .qunit.assertTrue[`hdb_fx_markouts_backfill in .qetl.stranded.workers[];"a markout worker is one that can be asked"];
    .qunit.assertThrows[{.qetl.stranded.report[.qt.qetl.stranded_fills.root;x;2026.09.01;2026.09.30]};enlist `demo_deals_backfill;"*read no date_skew*";"a worker whose source reads none"]};

.qt.qetl.stranded_fills.test_a_run_only_widens_date_skew:{[t]
    .qunit.assertThrows[{.qetl.source.widen_skew[`hdb_fx_markouts;x]};0;"*under hdb_fx_markouts's declared 1*";"fewer days than declared"];
    .qunit.assertThrows[{.qetl.source.widen_skew[`hdb_fx_markouts;x]};2.5;"*whole number of days*";"not whole"];
    .qunit.assertEquals[(.qetl.source.reference_read `hdb_fx_markouts)`date_skew;1;"nothing widened yet"];
    .qetl.source.widen_skew[`hdb_fx_markouts;3];
    .qunit.assertEquals[(.qetl.source.reference_read `hdb_fx_markouts)`date_skew;3;"the run reads 3"];
    .qunit.assertEquals[(.qetl.source.declared_read `hdb_fx_markouts)`date_skew;1;"the declaration is untouched"]};

.qt.qetl.stranded_fills.test_the_flag_is_checked_before_a_run:{[t]
    w:`hdb_fx_markouts_backfill;
    .qunit.assertEquals[.qetl.job.bounded.use_date_skew["t";w;()!()];0;"absent: nothing widened"];
    .qunit.assertThrows[{.qetl.job.bounded.use_date_skew["t";`hdb_fx_markouts_backfill;.Q.opt ("-date_skew";x)]};"1.5";"*whole number of days*";"not whole"];
    .qunit.assertThrows[{.qetl.job.bounded.use_date_skew["t";`hdb_fx_markouts_backfill;.Q.opt ("-date_skew";x)]};enlist "0";"*under hdb_fx_markouts's declared 1*";"under the declaration"];
    .qunit.assertEquals[.qetl.job.bounded.use_date_skew["t";w;.Q.opt ("-date_skew";enlist "4")];4;"4 days"];
    .qunit.assertEquals[(.qetl.source.reference_read `hdb_fx_markouts)`date_skew;4;"in force for this run"]};

.qt.qetl.stranded_fills.test_a_widened_run_reads_the_partition_the_declared_skew_cannot:{[t]
    / the source's own query, run over in-memory executions partitioned as the HDB would
    executions::([] date:2026.09.14 2026.09.14; source_time:2026.09.11D18:00 2026.09.14D09:00; venue:`a`a; sym:`EURUSD`EURUSD; side:`B`B; size:1 2f; price:1 1f; fill_id:1 2; clock:`x`x);
    window:2026.09.11D00:00 2026.09.12D00:00;
    plain:.qpipe.source.hdb_fx_markouts.deals_remote[1] . window;
    wide:.qpipe.source.hdb_fx_markouts.deals_remote[3] . window;
    delete executions from `.;
    .qunit.assertEquals[(count plain;count wide);0 1;"a plain backfill at skew 1 cannot reach Monday's partition; skew 3 does"]};

/ #3537 ETL2-1: the twin ordered a window by stamp before keeping a key's last row, so a correction delivered later
/ but stamped earlier lost to the original, where the live job keeps the last delivery.
.qt.qetl.stranded_fills.test_a_correction_stamped_earlier_but_delivered_later_wins:{[t]
    executions::([] date:2#2026.09.11; source_time:2026.09.11D10:00 2026.09.11D09:00; venue:`a`a; sym:`EURUSD`EURUSD; side:`B`B; size:1 2f; price:1 1f; fill_id:7 7; clock:`x`x);
    r:.qpipe.source.hdb_fx_markouts.deals_remote[1] . 2026.09.11D00:00 2026.09.12D00:00;
    delete executions from `.;
    .qunit.assertEquals[r`size;enlist 2f;"one row per fill, the one delivered last"]};

/ A correction whose stamp moved into the next window: the window the original fell in kept it as its key's last
/ delivery, so both deliveries were scored, where the live job scores only the correction.
.qt.qetl.stranded_fills.test_a_correction_stamped_into_the_next_window_leaves_the_first_window:{[t]
    executions::([] date:2#2026.09.17; source_time:2026.09.17D10:59:59 2026.09.17D11:00:01; venue:`a`a; sym:`EURUSD`EURUSD; side:`B`B; size:1 2f; price:1 1f; fill_id:7 7; clock:`x`x);
    w1:.qpipe.source.hdb_fx_markouts.deals_remote[1] . 2026.09.17D10:00 2026.09.17D11:00;
    w2:.qpipe.source.hdb_fx_markouts.deals_remote[1] . 2026.09.17D11:00 2026.09.17D12:00;
    delete executions from `.;
    .qunit.assertEquals[count w1;0;"the superseded delivery is not the first window's"];
    .qunit.assertEquals[w2`size;enlist 2f;"the correction is the next window's"]};

/ An id-less row (an empty id, as crypto_public_trades' trade_id often is) has no identity: each is kept in its own
/ window, never folded into a later id-less row's last delivery.
.qt.qetl.stranded_fills.test_id_less_rows_are_each_kept_in_their_window:{[t]
    executions::([] date:4#2026.09.17; source_time:2026.09.17D10:10 2026.09.17D10:20 2026.09.17D10:30 2026.09.17D11:30; venue:`a`a`a`a; sym:4#`EURUSD; side:4#`B; size:1 2 9 3f; price:4#1f; fill_id:("";"";enlist "k";""); clock:4#`x);
    w1:.qpipe.source.hdb_fx_markouts.deals_remote[1] . 2026.09.17D10:00 2026.09.17D11:00;
    w2:.qpipe.source.hdb_fx_markouts.deals_remote[1] . 2026.09.17D11:00 2026.09.17D12:00;
    delete executions from `.;
    .qunit.assertEquals[w1`size;1 2 9f;"both id-less rows of the first window, and the keyed one"];
    .qunit.assertEquals[w2`size;enlist 3f;"the later id-less row in its own"]};

/ A redelivery with no stamp does not replace a stamped delivery, as the live horizon keeps it.
.qt.qetl.stranded_fills.test_an_untimed_redelivery_does_not_replace_a_timed_one:{[t]
    executions::([] date:2#2026.09.17; source_time:2026.09.17D10:10 0Np; venue:`a`a; sym:`EURUSD`EURUSD; side:`B`B; size:1 2f; price:1 1f; fill_id:("7";"7"); clock:`x`x);
    w:.qpipe.source.hdb_fx_markouts.deals_remote[1] . 2026.09.17D10:00 2026.09.17D11:00;
    delete executions from `.;
    .qunit.assertEquals[w`size;enlist 1f;"the stamped delivery is scored"]};

/ B20: a run widened with -date_skew records it, so the re-run line reads as many days; a run that widened nothing records nothing.
.qt.qetl.stranded_fills.test_a_widened_run_records_its_date_skew_for_the_rerun_line:{[t]
    .qunit.assertEquals[.qetl.source.skew_facts[];()!();"nothing widened, nothing recorded"];
    .qetl.source.widen_skew[`hdb_fx_markouts;3];
    .qunit.assertEquals[.qetl.source.skew_facts[];enlist[`date_skew]!enlist `3;"the widened days are the fact"]};

/ A partition of fills whose source_time file is gone counted as none stranded.
.qt.qetl.stranded_fills.test_a_partition_without_its_source_time_is_refused_not_counted_as_none:{[t]
    r:`$":build/test-stranded-lost";
    system"rm -rf build/test-stranded-lost";
    (` sv r,`2026.09.14,`executions,`) set ([] source_time:2#2026.09.11D18:00; size:1 2);
    (` sv r,`2026.09.15,`executions,`) set ([] size:`long$());
    of:{[r;d] .qetl.stranded.of_table[r;`executions;1;d;d]}[r];
    .qunit.assertEquals[(exec sum n from of 2026.09.14;count of 2026.09.15;count of 2026.09.16);2 0 0;"whole; empty in an older shape; no partition"];
    hdel ` sv r,`2026.09.14`executions`source_time;
    .qunit.assertThrows[of;2026.09.14;"stranded: executions on 2026.09.14 cannot be read: it has no source_time file*";"refused by name"];
    system"rm -rf build/test-stranded-lost"};
