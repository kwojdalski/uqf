/ test_retention.q - .qetl.retention: declared, dry-runnable removal that never
/ leaves etl_coverage claiming data that is gone (#948).
/ .
/ The HDB cases build a real partitioned directory with the HDB writer and read
/ the directory back, so "removed" means gone from disk. Nothing here re-reads
/ a splayed table that was replaced in the same process (PeachQ throws
/ 'corrupt on that); the checks list directories and read the record, which is
/ a plain table.


.qt.qetl.retention.dir:"build/test-retention"
.qt.qetl.retention.v:`v1
.qt.qetl.retention.as_at:2026.03.01D00:00:00.000000000
.qt.qetl.retention.d:{[s] "D"$s}

/ A clean status directory, coverage ledger, record and HDB per test.
.qt.qetl.retention.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.retention.dir];
    system"rm -rf ",.qt.qetl.retention.dir;
    system"mkdir -p ",.qt.qetl.retention.dir;
    .qt.support.reset_coverage_ledger[];
    delete etl_retention from `.;
    delete etl_stream_uptime from `.;
    `.qetl.uptime.mine set 0#0Ng;
    / the datasets these declarations name are ones a bounded worker fills: define refuses one nothing knows
    `.qetl.job.bounded.worker_cfg upsert ([name:`rt_w1`rt_w2] dataset:`rtdeals_ds`rtother_ds);
    }

.qt.qetl.retention.tearDown_fresh:{[]
    delete from `.qetl.job.bounded.worker_cfg where name in `rt_w1`rt_w2;
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    delete etl_retention from `.;
    delete etl_stream_uptime from `.;
    `.qetl.uptime.mine set 0#0Ng;
    .qt.support.reset_coverage_ledger[];
    }

/ A fresh HDB with one table, rtdeals, on 01-02, 01-03 and 02-20.
.qt.qetl.retention.hdb:{[]
    root:`$":",first system"mktemp -d";
    b:([] deal_time:2026.01.02D10:00:00.000000000 2026.01.02D09:00:00.000000000 2026.01.03D11:00:00.000000000 2026.02.20D11:00:00.000000000;
        sym:`GBPUSD`EURUSD`EURUSD`EURUSD; notional:1e6 2e6 3e6 4e6);
    .qetl.io.write[.qetl.io.hdb[root;`deal_time];`rtdeals;b];
    root}

/ The dates that have an rtdeals partition, read from the directory.
.qt.qetl.retention.dates:{[root] ds:asc .qt.qetl.retention.d each string key root; ds where not null ds}
.qt.qetl.retention.held:{[root] .qt.qetl.retention.dates[root] where {[root;dt] not ()~key hsym `$.qetl.io.part_path[root;dt;`rtdeals]}[root] each .qt.qetl.retention.dates[root]}

/ A 30-day retention of rtdeals, declared under a name no other test uses.
.qt.qetl.retention.declare:{[name;root]
    .qetl.retention.define[name;`kind`root`table`dataset`horizon!(`hdb_partitions;root;`rtdeals;`rtdeals_ds;30D)]}

/ A claim that the dataset is covered over [a;b), both dates.
.qt.qetl.retention.claim:{[a;b] .qetl.coverage.stage_completion[`rtdeals_ds;`;.qt.qetl.retention.v;`timestamp$.qt.qetl.retention.d[a];`timestamp$.qt.qetl.retention.d[b];4]}

/ --- the dry run --------------------------------------------------------

.qt.qetl.retention.test_a_dry_run_lists_the_old_partitions_and_removes_nothing:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_dry;root];
    p:.qetl.retention.run[`rt_dry;.qt.qetl.retention.as_at;()!()];
    .qunit.assertEquals[p`item;`2026.01.02`2026.01.03;
        "the two days wholly before the horizon, and not 02-20"];
    .qunit.assertEquals[p`rows;2 1;"with the rows each holds, counted off disk"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.02 2026.01.03 2026.02.20;"nothing was removed"];
    .qunit.assertEquals[count .qetl.retention.history[];0;"and nothing was recorded"]};

.qt.qetl.retention.test_the_horizon_is_measured_whole_days_before_as_of:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_edge;root];
    / cutoff 2026.01.04D00: 01-03 ends exactly there, so it is old; 01-04 is not.
    p:.qetl.retention.plan[`rt_edge;2026.02.03D00:00:00.000000000];
    .qunit.assertEquals[p`item;`2026.01.02`2026.01.03;"a day ending exactly at the cutoff is old"];
    p:.qetl.retention.plan[`rt_edge;2026.02.02D23:59:59.000000000];
    .qunit.assertEquals[p`item;enlist `2026.01.02;"one second earlier, it is not"]};

/ --- the real run -------------------------------------------------------

.qt.qetl.retention.test_an_applied_run_removes_the_partitions_and_records_them:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_real;root];
    dry:.qetl.retention.run[`rt_real;.qt.qetl.retention.as_at;()!()];
    got:.qetl.retention.run[`rt_real;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[got;dry;"an applied run returns what the dry run reported"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"the old days are gone, the recent one is not"];
    h:.qetl.retention.history[];
    .qunit.assertEquals[(h`name;h`kind;h`target;h`item;h`rows);
        (`rt_real`rt_real;`hdb_partitions`hdb_partitions;`rtdeals`rtdeals;`2026.01.02`2026.01.03;2 1);
        "each removed partition is a record row"];
    .qunit.assertEquals[(h`range_from;h`range_to)~(`timestamp$2026.01.02 2026.01.03;`timestamp$2026.01.03 2026.01.04);1b;
        "with the day it covered"];
    .qunit.assertEquals[1;count distinct h`retention_id;"one run, one id"];
    / on disk: a fresh reader finds it
    delete etl_retention from `.;
    .qunit.assertEquals[count .qetl.retention.history[];2;"the record survives the process"]};

/ #2302: retention removes partitions under the root's write lock, as every writer does, so it
/ cannot delete a partition a backfill is writing, or share its staging path mid-swap.
.qt.qetl.retention.test_retention_waits_for_the_roots_write_lock_and_removes_nothing_while_it_is_held:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_locked;root];
    held:.qetl.io.hdb_lock root;
    system"mkdir -p ",held;
    .qetl.job.bounded.state.write_owner held;
    saved:.qetl.io.hdb_lock_wait;
    `.qetl.io.hdb_lock_wait set 0D00:00:00.050;
    r:@[{.qetl.retention.run[`rt_locked;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b]; `removed};::;{x}];
    `.qetl.io.hdb_lock_wait set saved;
    system"rm -rf ",held;
    .qunit.assertTrue[r like "hdb root lock: could not take the lock within*";"refused while another writer holds the root"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.02 2026.01.03 2026.02.20;"and every partition is still on disk"];
    .qunit.assertEquals[count .qetl.retention.history[];0;"with nothing recorded as removed"]};

.qt.qetl.retention.test_retention_releases_the_roots_write_lock_after_removing:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_unlocked;root];
    .qetl.retention.run[`rt_unlocked;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"the old days are gone"];
    .qunit.assertEquals[()~key hsym `$.qetl.io.hdb_lock root;1b;"and the lock is released for the next writer"]};

.qt.qetl.retention.test_a_second_applied_run_finds_nothing_left:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_twice;root];
    .qetl.retention.run[`rt_twice;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[count .qetl.retention.run[`rt_twice;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];0;
        "retention is idempotent"];
    .qunit.assertEquals[count .qetl.retention.history[];2;"and records nothing for nothing"]};

/ #2871: retention of one table of several left dates holding the others but
/ not it, and an HDB needs every table in every date: a reload then threw on
/ any query of the pruned table across dates. It leaves an empty splay.
.qt.qetl.retention.test_pruning_one_table_of_several_leaves_it_empty_not_missing:{[t]
    root:.qt.qetl.retention.hdb[];
    .qetl.io.write[.qetl.io.hdb[root;`deal_time];`rtother;([] deal_time:2026.01.02D08:00:00.000000000 2026.02.20D08:00:00.000000000; sym:`USDJPY`USDJPY; px:150 151f)];
    .qt.qetl.retention.declare[`rt_two;root];
    p:.qetl.retention.run[`rt_two;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[p`item;`2026.01.02`2026.01.03;"both old days are pruned"];
    .qunit.assertEquals[.qetl.retention.part_rows[root;2026.01.02;`rtdeals];0;"01-02 holds rtother, so rtdeals is left there empty"];
    .qunit.assertEquals[cols get hsym `$.qetl.io.part_path[root;2026.01.02;`rtdeals],"/";cols get hsym `$.qetl.io.part_path[root;2026.02.20;`rtdeals],"/";
        "with the table's columns"];
    .qunit.assertTrue[()~key hsym `$1_string[root],"/2026.01.03";"01-03 held rtdeals alone and is gone"];
    .qunit.assertEquals[count .qetl.retention.run[`rt_two;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];0;
        "and the empty table is not pruned again"]};

/ #3260 COREB-9: once every table of a date is pruned the date goes - left with two empty tables, each
/ table's retention saw an empty table beside another and kept it for good.
.qt.qetl.retention.test_pruning_the_last_table_with_rows_removes_the_date:{[t]
    root:.qt.qetl.retention.hdb[];
    .qetl.io.write[.qetl.io.hdb[root;`deal_time];`rtother;([] deal_time:enlist 2026.01.02D08:00:00.000000000; sym:enlist `USDJPY; px:enlist 150f)];
    .qt.qetl.retention.declare[`rt_first;root];
    .qetl.retention.define[`rt_second;`kind`root`table`dataset`horizon!(`hdb_partitions;root;`rtother;`rtother_ds;30D)];
    .qetl.retention.run[`rt_first;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    kept:not ()~key hsym `$1_string[root],"/2026.01.02";
    .qetl.retention.run[`rt_second;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[(kept;()~key hsym `$1_string[root],"/2026.01.02");11b;"kept while rtother has rows, gone once it has none"]};

/ ...and a date an earlier retire left holding only empty tables is planned, so it goes too.
.qt.qetl.retention.test_a_date_left_with_only_empty_tables_is_planned:{[t]
    root:.qt.qetl.retention.hdb[];
    .qetl.io.write[.qetl.io.hdb[root;`deal_time];`rtother;([] deal_time:enlist 2026.01.02D08:00:00.000000000; sym:enlist `USDJPY; px:enlist 150f)];
    / the state the old retire left: both tables of 01-02 emptied in place
    {[root;tbl] .qetl.io.stage[root;2026.01.02;tbl;0#get hsym `$.qetl.io.part_path[root;2026.01.02;tbl],"/"]; .qetl.io.swap[root;2026.01.02;tbl;"any"]}[root] each `rtdeals`rtother;
    .qt.qetl.retention.declare[`rt_stuck;root];
    p:.qetl.retention.run[`rt_stuck;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[(`2026.01.02 in p`item;()~key hsym `$1_string[root],"/2026.01.02");11b;"planned, and removed whole"]};

.qt.qetl.retention.test_a_removal_killed_after_the_rename_is_put_back_by_recovery:{[t]
    root:.qt.qetl.retention.hdb[];
    / The state a kill leaves between retire's rename and its delete: the
    / table is in the staging area's `old`, and absent from the partition.
    live:.qetl.io.part_path[root;2026.01.03;`rtdeals];
    old:.qetl.io.staged[root;`old;2026.01.03;`rtdeals];
    system"mkdir -p ",(.qetl.io.staging root),"/old/2026.01.03";
    system"mv ",live," ",old;
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.02 2026.02.20;"mid-removal, the day reads as absent"];
    (.qetl.io.hdb[root;`deal_time])[`recover][`rtdeals;2026.01.03D00:00:00.000000000;2026.01.04D00:00:00.000000000];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.02 2026.01.03 2026.02.20;
        "recovery restores it: an interrupted removal under-removes, never loses data"]};

/ A date removed while a stopped retire had one of its tables under `old`: the copy had no directory to go back to, and every
/ write of the table, every finish of the root, every replay and migration was refused for good.
.qt.qetl.retention.test_a_retired_copy_whose_date_is_gone_is_settled:{[t]
    {[segmented]
        root:.qt.qetl.retention.hdb[]; home:1_string root;
        if[segmented;
            seg:home,".seg"; .qetl.io.sh["mkdir -p";seg];
            {[home;seg;d] .qetl.io.sh["mv";(home,"/",string d;seg)]}[home;seg] each .qt.qetl.retention.dates root;
            (hsym `$home,"/par.txt") 0: enlist seg];
        / one copy with rows, one that a retire had emptied beside a table with some
        {[root;d;emptied]
            p:.qetl.io.part_path[root;d;`rtdeals];
            if[emptied; .qetl.io.stage[root;d;`rtdeals;0#get hsym `$p,"/"]; .qetl.io.swap[root;d;`rtdeals;"any"]];
            .qetl.io.sh["mkdir -p";.qetl.io.staging[root],"/old/",string d];
            .qetl.io.sh["mv";(p;.qetl.io.staged[root;`old;d;`rtdeals])];
            .qetl.io.sh["rm -rf";(neg count "/rtdeals")_p]}[root]'[2026.01.02 2026.01.03;01b];
        .qunit.assertEquals[.qetl.io.restore_every_retired root;1;"the one with rows is put back"];
        .qunit.assertEquals[0<.qetl.io.part_rows[root;2026.01.02;`rtdeals];1b;"and holds them"];
        .qunit.assertEquals[()~key hsym `$(neg count "/rtdeals")_.qetl.io.part_path[root;2026.01.03;`rtdeals];1b;"an empty one brings no date back"];
        .qunit.assertEquals[count each key each hsym `$.qetl.io.staging[root],/:("/old/2026.01.02";"/old/2026.01.03";"/new/2026.01.03");0 0 0;"nothing is left in staging"]} each 01b;};

/ Judged by its first column alone, a damaged copy that still had rows was taken for an emptied one, and deleted.
.qt.qetl.retention.test_a_damaged_retired_copy_with_rows_is_never_deleted:{[t]
    short:{[f;n;p] f:hsym `$p,"/",f; f 1: n#read1 f};
    damage:(`$("first column empty";"first column gone";"no .d";".d lists nothing"))!(
        {[p] c:first get hsym `$p,"/.d"; f:hsym `$p,"/",string c; f set 0#get f};
        {[p] hdel hsym `$p,"/",string first get hsym `$p,"/.d"};
        {[p] hdel hsym `$p,"/.d"};
        {[p] (hsym `$p,"/.d") set `symbol$()});
    / each returns a function of the copy's path
    damage,:(`$"first column cut to ",/:string 0 8 16)!{[short;n] {[short;n;p] short[string first get hsym `$p,"/.d";n;p]}[short;n]}[short] each 0 8 16;
    damage,:(`$".d cut to ",/:string 0 8)!{[short;n] short[".d";n]}[short] each 0 8;
    {[nm;f]
        root:.qt.qetl.retention.hdb[]; d:2026.01.02; live:.qetl.io.part_path[root;d;`rtdeals]; old:.qetl.io.staged[root;`old;d;`rtdeals];
        .qetl.io.sh["mkdir -p";.qetl.io.staging[root],"/old/",string d]; .qetl.io.sh["mv";(live;old)]; .qetl.io.sh["rm -rf";(neg count "/rtdeals")_live];
        / the last column holds the rows still
        f old; n:count key hsym `$old;
        @[.qetl.io.settle[root;d;];`rtdeals;{[e] e}];
        .qunit.assertEquals[(count key hsym `$live)|count key hsym `$old;n;string[nm],": kept, file for file"]}'[key damage;value damage];};

/ Stopped while the retired copy was being deleted, it left half of it under `old`, which was put back as the partition.
.qt.qetl.retention.test_a_removal_stopped_half_way_through_the_delete_does_not_come_back:{[t]
    root:.qt.qetl.retention.hdb[];
    sh:.qetl.io.sh;
    / an rm of the table's files that gets through one of them and is stopped there
    `.qetl.io.sh set {[sh;cmd;ps]
        ps:$[10h=type ps; enlist ps; ps];
        if[cmd~"rm -rf"; {[sh;p] if[not ()~key hsym `$p,"/.d"; sh["rm -f";p,"/px"]; '"stopped"]}[sh] each ps];
        sh[cmd;ps]}[sh];
    r:.[.qetl.io.retire;(root;2026.01.02;`rtdeals);{[e] e}];
    `.qetl.io.sh set sh;
    .qunit.assertEquals[r;"stopped";"stopped in the delete"];
    .qetl.io.restore_retired[root;`rtdeals];
    .qunit.assertEquals[key hsym `$.qetl.io.part_path[root;2026.01.02;`rtdeals];();"the date does not come back in part"]};

/ --- coverage -----------------------------------------------------------

.qt.qetl.retention.test_removing_data_coverage_still_claims_is_refused_and_removes_nothing:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_claimed;root];
    .qt.qetl.retention.claim["2026.01.03";"2026.01.04"];
    .qunit.assertThrows[{.qetl.retention.run[`rt_claimed;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b]};::;
        "retention: rt_claimed would remove 1 item(s) of rtdeals that etl_coverage still claims for rtdeals_ds*";
        "a claim over a day blocks its removal"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.02 2026.01.03 2026.02.20;
        "and the unclaimed day before it was not removed either - the refusal precedes every removal"];
    .qunit.assertEquals[count .qetl.retention.history[];0;"nothing recorded"]};

.qt.qetl.retention.test_a_partitions_span_is_its_roll_day_not_its_utc_day:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_roll;root];
    saved:(.qetl.io.scoped_roots;.qetl.io.calendar;.qetl.io.native_day_fn);
    `.qetl.io.scoped_roots set enlist `$string root;
    `.qetl.io.calendar set "off=x,adj=y";
    `.qetl.io.native_day_fn set {[times] `date$times+0D02:00};
    / 01.02D22:30 UTC is partition 01.03 on a roll at 22:00 UTC: its UTC day is 01.02, which the plan did not look at
    .qetl.coverage.stage_completion[`rtdeals_ds;`;.qt.qetl.retention.v;2026.01.02D22:30;2026.01.02D23:00;1];
    p:@[.qetl.retention.plan[`rt_roll;];.qt.qetl.retention.as_at;{[e] e}];
    `.qetl.io.scoped_roots set saved 0;
    `.qetl.io.calendar set saved 1;
    `.qetl.io.native_day_fn set saved 2;
    .qunit.assertEquals[(p where p[`item]=`2026.01.03)`claims;enlist 1;"the claim over partition 01.03's rows is seen"];
    .qunit.assertEquals[(p where p[`item]=`2026.01.03)`range_from;enlist 2026.01.02D22:00;"over the roll day's span"]};

.qt.qetl.retention.test_a_dry_run_reports_the_claims_instead_of_refusing:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_claim_dry;root];
    .qt.qetl.retention.claim["2026.01.01";"2026.01.04"];
    p:.qetl.retention.run[`rt_claim_dry;.qt.qetl.retention.as_at;()!()];
    .qunit.assertEquals[p`claims;1 1;"the claim overlaps both old days"]};

.qt.qetl.retention.test_a_claim_over_a_day_that_stays_does_not_block:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_other;root];
    .qt.qetl.retention.claim["2026.02.20";"2026.02.21"];
    .qetl.retention.run[`rt_other;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"only claims over removed data matter"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;.z.p;`timestamp$2026.02.20;`timestamp$2026.02.21];1b;
        "and the claim over the kept day stands"]};

.qt.qetl.retention.test_superseding_removes_the_data_and_the_claim_over_it:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_sup;root];
    .qt.qetl.retention.claim["2026.01.01";"2026.01.04"];
    before:.z.p;
    .qetl.retention.run[`rt_sup;.qt.qetl.retention.as_at;`apply`supersede!(1b;1b)];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"the data is gone"];
    now:.z.p;
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;now;`timestamp$2026.01.02;`timestamp$2026.01.04];0b;
        "and the ledger no longer claims the removed range"];
    .qunit.assertEquals[count .qetl.coverage.missing[`rtdeals_ds;`;.qt.qetl.retention.v;now;`timestamp$2026.01.02;`timestamp$2026.01.04];1;
        "it is reported as one gap, so a backfill would refill it"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;before;`timestamp$2026.01.02;`timestamp$2026.01.04];1b;
        "the claim was withdrawn, not deleted: what was believed earlier is still answerable"];
    h:.qetl.retention.history[];
    .qunit.assertEquals[sum h`claims_superseded;2;
        "the withdrawals are on the record (the claim, then the remainder the first day's removal left over the second)"]};

/ #2440: a refill of 01-03 records its claim while the run is removing 01-02 -
/ stood in for by recording it as the first item's record is written. Returns
/ what the run threw, or its plan.
.qt.qetl.retention.run_with_a_late_claim:{[name;opts]
    rec:.qetl.retention.record;
    `.qetl.retention.record set {[rec;id;p;n]
        r:rec[id;p;n];
        if[`2026.01.02~first p`item; .qt.qetl.retention.claim["2026.01.03";"2026.01.04"]];
        r}[rec];
    r:@[.qetl.retention.run[name;.qt.qetl.retention.as_at;];opts;{[e] e}];
    `.qetl.retention.record set rec;
    r}

.qt.qetl.retention.test_a_claim_recorded_after_the_plan_stops_an_unsuperseding_run:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_late;root];
    r:.qt.qetl.retention.run_with_a_late_claim[`rt_late;enlist[`apply]!enlist 1b];
    .qunit.assertTrue[$[10h=type r; r like "retention: rt_late stopped before removing 2026.01.03*"; 0b];"the claim is read when its day is reached, and refuses"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.03 2026.02.20;"so the claimed day is still on disk"]};

.qt.qetl.retention.test_a_claim_recorded_after_the_plan_is_superseded_with_its_day:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_late_sup;root];
    .qt.qetl.retention.run_with_a_late_claim[`rt_late_sup;`apply`supersede!11b];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"the day is removed"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;.z.p;`timestamp$2026.01.03;`timestamp$2026.01.04];0b;
        "and the ledger no longer claims it"]};

.qt.qetl.retention.test_a_claim_recorded_during_the_removal_is_withdrawn_after_it:{[t]
    / between the re-read and the retire: withdrawn after, an under-claim (#2440)
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_during;root];
    ret:.qetl.io.retire;
    `.qetl.io.retire set {[ret;root;dt;tbl]
        r:ret[root;dt;tbl];
        if[dt=2026.01.03; .qt.qetl.retention.claim["2026.01.03";"2026.01.04"]];
        r}[ret];
    @[.qetl.retention.run[`rt_during;.qt.qetl.retention.as_at;];`apply`supersede!11b;{[e] e}];
    `.qetl.io.retire set ret;
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"the day is removed"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;.z.p;`timestamp$2026.01.03;`timestamp$2026.01.04];0b;
        "and the claim that landed meanwhile is withdrawn"]};

/ #2596: another process's claim reaches the ledger file, not this process's
/ copy of it - stood in for by restoring the in-memory ledger after the claim.
.qt.qetl.retention.claim_elsewhere:{[a;b]
    own:.qetl.coverage.ledger[];
    .qt.qetl.retention.claim[a;b];
    `etl_coverage set own}

.qt.qetl.retention.test_a_claim_another_process_records_during_the_run_is_seen:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_elsewhere;root];
    ret:.qetl.io.retire;
    `.qetl.io.retire set {[ret;root;dt;tbl]
        r:ret[root;dt;tbl];
        if[dt=2026.01.02; .qt.qetl.retention.claim_elsewhere["2026.01.03";"2026.01.04"]];
        r}[ret];
    r:@[.qetl.retention.run[`rt_elsewhere;.qt.qetl.retention.as_at;];enlist[`apply]!enlist 1b;{[e] e}];
    `.qetl.io.retire set ret;
    .qunit.assertTrue[$[10h=type r; r like "retention: rt_elsewhere stopped before removing 2026.01.03*"; 0b];
        "the claim on disk stops the run before its day"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.03 2026.02.20;"so the claimed day is still on disk"]};

.qt.qetl.retention.test_a_claim_another_process_records_during_a_removal_is_withdrawn:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_elsewhere_late;root];
    ret:.qetl.io.retire;
    `.qetl.io.retire set {[ret;root;dt;tbl]
        r:ret[root;dt;tbl];
        if[dt=2026.01.03; .qt.qetl.retention.claim_elsewhere["2026.01.03";"2026.01.04"]];
        r}[ret];
    @[.qetl.retention.run[`rt_elsewhere_late;.qt.qetl.retention.as_at;];`apply`supersede!11b;{[e] e}];
    `.qetl.io.retire set ret;
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"the day is removed"];
    .qetl.coverage.reload[];
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;.z.p;`timestamp$2026.01.03;`timestamp$2026.01.04];0b;
        "and the claim the other process recorded meanwhile is withdrawn on disk"]};

/ #2437: the remainder of a cut claim is a new claim no reaction outcome matches;
/ the reaction that succeeded over its parent must not read as owed over it.
.qt.qetl.retention.test_a_cut_claims_remainder_keeps_its_reactions_done:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_react;root];
    fillable:.qetl.reaction.fillable;
    .qetl.reaction.fillable:{[] enlist `rtdeals_ds};
    owed:@[{[x]
        .qetl.reaction.on[`rtdeals_ds;`derive_rt;{[d;f;t] }];
        .qt.qetl.retention.claim["2026.01.02";"2026.01.04"];
        w:`dataset`partition`source_version`range_from`range_to`depth!(`rtdeals_ds;`;.qt.qetl.retention.v;`timestamp$2026.01.02;`timestamp$2026.01.04;0);
        .qetl.reaction.record[w;`derive_rt;`ok;""];
        / 30 days before 02-02: only 01-02 lies wholly before the horizon
        .qetl.retention.run[`rt_react;2026.02.02D00:00:00.000000000;`apply`supersede!11b];
        .qetl.reaction.pending[`rtdeals_ds;`;.qt.qetl.retention.v;`timestamp$2026.01.01;`timestamp$2026.01.10]};::;{[e] e}];
    .qetl.reaction.off[`rtdeals_ds;`derive_rt];
    .qetl.reaction.fillable:fillable;
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.03 2026.02.20;"01-02 is removed"];
    .qunit.assertEquals[owed;([] name:`symbol$(); range_from:`timestamp$(); range_to:`timestamp$());
        "and the reaction over the kept 01-03 is not owed again"]};

.qt.qetl.retention.test_a_claim_crossing_into_a_kept_day_keeps_the_kept_part:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_cross;root];
    .qetl.coverage.stage_completion[`rtdeals_ds;`;.qt.qetl.retention.v;2026.01.03D12:00:00.000000000;`timestamp$2026.02.21;4];
    .qetl.retention.run[`rt_cross;.qt.qetl.retention.as_at;`apply`supersede!(1b;1b)];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"only the kept day is left"];
    now:.z.p;
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;now;`timestamp$2026.02.20;`timestamp$2026.02.21];1b;
        "the kept day is still covered"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;now;`timestamp$2026.01.04;`timestamp$2026.02.21];1b;
        "so is everything from the end of the removed day"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;now;2026.01.03D12:00:00.000000000;`timestamp$2026.01.04];0b;
        "the removed part is not covered"]};

/ #3402: every claim above starts inside a removed day, so the LEFT remainder - the
/ part before the removed day, on a day with no partition - was never exercised.
.qt.qetl.retention.test_a_claim_starting_before_the_removed_day_keeps_its_left_part:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_left;root];
    .qetl.coverage.stage_completion[`rtdeals_ds;`;.qt.qetl.retention.v;`timestamp$2026.01.01;2026.01.02D12:00:00.000000000;4];
    .qetl.retention.run[`rt_left;.qt.qetl.retention.as_at;`apply`supersede!(1b;1b)];
    now:.z.p;
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;now;`timestamp$2026.01.01;`timestamp$2026.01.02];1b;
        "the day before the removed one, which had no partition, is still covered"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`rtdeals_ds;`;.qt.qetl.retention.v;now;`timestamp$2026.01.02;2026.01.02D12:00:00.000000000];0b;
        "the removed part is not covered"]};

/ #1660: the remainder is recorded after the key's readiness watermark, so cutting a ready claim hid the days it kept from /query's require_coverage.
.qt.qetl.retention.test_cutting_a_ready_claim_leaves_the_kept_days_queryable:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_ready;root];
    .qt.qetl.retention.claim["2026.01.02";"2026.02.21"];
    .qetl.coverage.note_written[`rtdeals_ds;`;.qt.qetl.retention.v;0b];
    .qunit.assertEquals[count .qetl.coverage.ready_claims[`rtdeals_ds;`;.qt.qetl.retention.v;.z.p];1;"queryable before the cut"];
    .qetl.retention.run[`rt_ready;.qt.qetl.retention.as_at;`apply`supersede!(1b;1b)];
    rc:.qetl.coverage.ready_claims[`rtdeals_ds;`;.qt.qetl.retention.v;.z.p];
    .qunit.assertEquals[(rc`range_from;rc`range_to);(enlist `timestamp$2026.01.04;enlist `timestamp$2026.02.21);"the kept days [01-04, 02-21) are still queryable"];
    .qunit.assertEquals[.qetl.coverage.outstanding[`rtdeals_ds;`;.qt.qetl.retention.v];0b;"and nothing is left outstanding"]};

/ A key with a claim its deployment has not released must stay unreleased: the re-advance is only for a key that was fully ready.
.qt.qetl.retention.test_cutting_an_unreleased_claim_does_not_release_it:{[t]
    root:.qt.qetl.retention.hdb[];
    .qt.qetl.retention.declare[`rt_unready;root];
    .qt.qetl.retention.claim["2026.01.02";"2026.02.21"];
    .qetl.retention.run[`rt_unready;.qt.qetl.retention.as_at;`apply`supersede!(1b;1b)];
    .qunit.assertEquals[count .qetl.coverage.ready_claims[`rtdeals_ds;`;.qt.qetl.retention.v;.z.p];0;"never released, still not queryable"];
    .qunit.assertEquals[.qetl.coverage.outstanding[`rtdeals_ds;`;.qt.qetl.retention.v];1b;"and still outstanding"]};

/ --- ledger rows --------------------------------------------------------

.qt.qetl.retention.test_ledger_retention_removes_only_withdrawn_claims_past_the_horizon:{[t]
    .qetl.retention.define[`rt_cov;`kind`table`horizon!(`ledger_rows;`etl_coverage;30D)];
    .qt.qetl.retention.claim["2026.01.01";"2026.01.04"];
    .qt.qetl.retention.claim["2026.01.04";"2026.01.05"];
    .qetl.coverage.supersede[`rtdeals_ds;`;.qt.qetl.retention.v;`timestamp$2026.01.01;`timestamp$2026.01.02];
    / The withdrawal is stamped now (2026-10+), after the cutoff, so age it.
    `etl_coverage set update superseded_at:2026.01.10D00:00:00.000000000 from .qetl.coverage.ledger[] where superseded_at<0Wp;
    .qetl.coverage.persist[];
    p:.qetl.retention.run[`rt_cov;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[p`rows;enlist 1;"one withdrawn claim is past the horizon"];
    .qunit.assertEquals[count .qetl.coverage.ledger[];1;
        "the current claim stays, however old its range"];
    .qunit.assertEquals[exec superseded_at from .qetl.coverage.ledger[];enlist 0Wp;"it is the unwithdrawn one"];
    .qunit.assertEquals[first (.qetl.retention.history[])`rows;1;"recorded"]};

.qt.qetl.retention.test_the_retention_record_cannot_be_declared_for_pruning:{[t]
    .qunit.assertThrows[{.qetl.retention.define[`rt_self;`kind`table`horizon!(`ledger_rows;`etl_retention;1D)]};::;
        "retention: rt_self: table must be one of etl_coverage, etl_runs, etl_reactions*";
        "the record is never pruned"]};

.qt.qetl.retention.test_run_ledger_retention_removes_ended_runs_only:{[t]
    .qetl.retention.define[`rt_runs;`kind`table`horizon!(`ledger_rows;`etl_runs;30D)];
    .qetl.run.init_runs[];
    ins:{[w;a;b] `etl_runs insert (first 1?0Ng;w;`p;`h;1i;a;b;`ok;`ds;`v1;a;b;0D;1j;1j;0j;1j)};
    ins[`rtw;2026.01.01D00:00:00.000000000;2026.01.01D01:00:00.000000000];
    ins[`rtw;2026.02.25D00:00:00.000000000;2026.02.25D01:00:00.000000000];
    `etl_runs insert (first 1?0Ng;`rtw;`p;`h;1i;2026.01.01D00:00:00.000000000;0Wp;`running;`ds;`v1;2026.01.01D00:00:00.000000000;2026.01.02D00:00:00.000000000;0D;1j;0j;0j;0j);
    p:.qetl.retention.run[`rt_runs;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[p`rows;enlist 1;"only the one ended run before the horizon"];
    .qunit.assertEquals[count select from .qetl.run.runs[] where worker=`rtw;2;
        "a recent run and one still running stay"];
    delete from `etl_runs where worker=`rtw;
    .qetl.run.persist[]};

/ #3614: etl_reactions had no retention. An outcome is read only against a current claim, so one whose window has none
/ answers nothing; the ledger is an append log (.qetl.alog), and the prune folds its tail.
.qt.qetl.retention.test_reaction_retention_removes_old_outcomes_of_windows_with_no_current_claim:{[t]
    .qetl.reaction.reset_outcomes[];
    .qetl.retention.define[`rt_react;`kind`table`horizon!(`ledger_rows;`etl_reactions;30D)];
    .qt.qetl.retention.claim["2026.01.01";"2026.01.02"];
    .qt.qetl.retention.claim["2026.01.02";"2026.01.03"];
    .qetl.coverage.supersede[`rtdeals_ds;`;.qt.qetl.retention.v;`timestamp$2026.01.02;`timestamp$2026.01.03];
    old:2026.01.05D00:00:00.000000000;
    row:{[f;t;nm;oc;at] (`rtdeals_ds;`;.qt.qetl.retention.v;nm;f;t;oc;at;`)};
    d:{`timestamp$"D"$x};
    .qetl.reaction.persist_outcome row[d"2026.01.01";d"2026.01.02";`kept_current;`failed;old];
    .qetl.reaction.persist_outcome row[d"2026.01.02";d"2026.01.03";`gone_withdrawn;`ok;old];
    .qetl.reaction.persist_outcome row[d"2026.01.07";d"2026.01.08";`gone_never_claimed;`failed;old];
    .qetl.reaction.persist_outcome row[d"2026.01.07";d"2026.01.08";`kept_recent;`ok;2026.02.20D00:00:00.000000000];
    p:.qetl.retention.run[`rt_react;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[p`rows;enlist 2;"the withdrawn window's and the never-claimed window's outcomes, both past the horizon"];
    .qunit.assertEquals[asc exec name from .qetl.reaction.outcomes[];`kept_current`kept_recent;"a current claim's outcome and a recent one stay"];
    .qunit.assertEquals[key hsym `$.qetl.reaction.outcomes_tail_path[];();"the tail was folded into the ledger file"];
    .qetl.reaction.reset_outcomes[]};

/ #3150: etl_run_meta had no retention, and pruning etl_runs left the pruned
/ runs' facts behind, so the table every window rewrites only ever grew.
.qt.qetl.retention.test_pruning_a_run_prunes_its_metadata_with_it:{[t]
    .qetl.retention.define[`rt_runs_meta;`kind`table`horizon!(`ledger_rows;`etl_runs;30D)];
    .qetl.run.init_runs[]; .qetl.run.init_meta[];
    old:first 1?0Ng; new:first 1?0Ng;
    ins:{[id;a;b] `etl_runs insert (id;`rtm;`p;`h;1i;a;b;`ok;`ds;`v1;a;b;0D;1j;1j;0j;1j)};
    ins[old;2026.01.01D00:00:00.000000000;2026.01.01D01:00:00.000000000];
    ins[new;2026.02.25D00:00:00.000000000;2026.02.25D01:00:00.000000000];
    `etl_run_meta upsert ([] run_id:(old;new); dataset:`ds`ds; range_from:2#2026.01.01D00:00:00.000000000;
        range_to:2#2026.01.02D00:00:00.000000000; label:`rows`rows; text:("1";"2"); recorded_at:2#.z.p);
    .qetl.run.persist[];
    .qetl.retention.run[`rt_runs_meta;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qetl.run.reload[];
    .qunit.assertEquals[exec run_id from .qetl.run.meta_table[] where run_id in (old;new);enlist new;
        "the pruned run's facts are gone, the kept run's stay"];
    delete from `etl_runs where worker=`rtm;
    delete from `etl_run_meta where run_id=new;
    .qetl.run.persist[]};

/ A stop after the pruned runs were written and before their facts were: `gone` is read from etl_runs, so no
/ later retention removed those facts. The facts are written first now.
.qt.qetl.retention.test_a_stop_mid_prune_leaves_no_fact_without_its_run:{[t]
    .qetl.retention.define[`rt_runs_meta_stop;`kind`table`horizon!(`ledger_rows;`etl_runs;30D)];
    .qetl.run.init_runs[]; .qetl.run.init_meta[];
    old:first 1?0Ng;
    `etl_runs insert (old;`rtms;`p;`h;1i;2026.01.01D00:00:00.000000000;2026.01.01D01:00:00.000000000;`ok;`ds;`v1;
        2026.01.01D00:00:00.000000000;2026.01.01D01:00:00.000000000;0D;1j;1j;0j;1j);
    `etl_run_meta upsert ([] run_id:enlist old; dataset:`ds; range_from:2026.01.01D00:00:00.000000000;
        range_to:2026.01.02D00:00:00.000000000; label:`rows; text:enlist "1"; recorded_at:.z.p);
    .qetl.run.persist[]; .qetl.run.persist_meta[];
    pm:.qetl.run.persist_meta; pr:.qetl.run.persist;
    `.qetl.run.persist_meta set {[] '"stopped"};
    `.qetl.run.persist set {[pr;x] pr[]; '"stopped"}[pr];
    r:@[.qetl.retention.run[`rt_runs_meta_stop;.qt.qetl.retention.as_at;];enlist[`apply]!enlist 1b;{x}];
    `.qetl.run.persist_meta set pm; `.qetl.run.persist set pr;
    .qetl.run.reload[];
    .qetl.retention.run[`rt_runs_meta_stop;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qetl.run.reload[];
    .qunit.assertEquals[r;"stopped";"the first prune stopped"];
    .qunit.assertEquals[(old in exec run_id from .qetl.run.runs[];old in exec run_id from .qetl.run.meta_table[]);00b;
        "the re-run removed the run and its facts"]};

/ #3088 item 20: the same declaration again passes (a reload), another under the name is refused.
.qt.qetl.retention.test_a_retention_declared_again_passes_only_when_it_is_the_same:{[t]
    d:`kind`horizon!(`uptime_sessions;30D);
    .qetl.retention.define[`rt_redeclared;d];
    .qunit.assertEquals[.qetl.retention.define[`rt_redeclared;d];`rt_redeclared;"the same declaration again is a reload"];
    .qunit.assertThrows[.qetl.retention.define[`rt_redeclared;];`kind`horizon!(`uptime_sessions;31D);
        "retention: rt_redeclared is already declared with a different declaration*";"another one under the name is not"]};

/ --- uptime sessions ----------------------------------------------------

.qt.qetl.retention.test_uptime_retention_removes_old_sessions_and_keeps_this_processs:{[t]
    .qetl.retention.define[`rt_up;`kind`horizon!(`uptime_sessions;30D)];
    .qetl.uptime.init_table[];
    `etl_stream_uptime insert (first 1?0Ng;`a;`p;`h;1i;2026.01.01D00:00:00.000000000;2026.01.01D06:00:00.000000000);
    `etl_stream_uptime insert (first 1?0Ng;`a;`p;`h;1i;2026.02.25D00:00:00.000000000;2026.02.25D06:00:00.000000000);
    mine:first 1?0Ng;
    `etl_stream_uptime insert (mine;`a;`p;`h;1i;2026.01.01D00:00:00.000000000;2026.01.01D06:00:00.000000000);
    `.qetl.uptime.mine set enlist mine;
    .qetl.uptime.update_shared[{[x] x};enlist 1];
    dry:.qetl.retention.run[`rt_up;.qt.qetl.retention.as_at;()!()];
    .qunit.assertEquals[(dry`rows;count .qetl.uptime.sessions[]);(enlist 1;3);"the dry run counts and keeps"];
    .qetl.retention.run[`rt_up;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[count .qetl.uptime.sessions[];2;
        "the old session is gone; a recent one and a session this process still beats stay"];
    .qunit.assertEquals[(.qetl.retention.history[])`kind;enlist `uptime_sessions;"recorded"]};

/ --- declaration --------------------------------------------------------

/ Two declarations with the same keys made `decls` a table on KDB-X, so a
/ third with other keys was refused 'mismatch.
.qt.qetl.retention.test_declarations_of_different_shapes_are_all_listed:{[t]
    .qetl.retention.define[`rt_shape_cov;`kind`table`horizon!(`ledger_rows;`etl_coverage;30D)];
    .qetl.retention.define[`rt_shape_runs;`kind`table`horizon!(`ledger_rows;`etl_runs;30D)];
    .qetl.retention.define[`rt_shape_up;`kind`horizon!(`uptime_sessions;30D)];
    .qunit.assertTrue[all `rt_shape_cov`rt_shape_runs`rt_shape_up in .qetl.retention.declared[];
        "every declaration is listed, whatever keys it has"]};

.qt.qetl.retention.test_there_is_no_default_horizon:{[t]
    .qunit.assertThrows[{.qetl.retention.define[`rt_nohorizon;enlist[`kind]!enlist `uptime_sessions]};::;
        "retention: rt_nohorizon must name its `kind and its `horizon - there is no default horizon";
        "a declaration without a horizon is refused"]};

.qt.qetl.retention.test_a_horizon_must_be_positive:{[t]
    .qunit.assertThrows[{.qetl.retention.define[`rt_zero;`kind`horizon!(`uptime_sessions;0D)]};::;
        "retention: rt_zero: horizon must be a timespan greater than zero";
        "a zero horizon would prune everything"]};

.qt.qetl.retention.test_an_hdb_declaration_must_name_its_coverage_dataset:{[t]
    .qunit.assertThrows[{.qetl.retention.define[`rt_nods;`kind`root`table`horizon!(`hdb_partitions;`:/tmp/x;`rtdeals;30D)]};::;
        "retention: rt_nods is missing dataset";
        "the claims to check cannot be guessed from the table's name"]};

/ A string root is refused by name, not with a bare 'type (#3197).
.qt.qetl.retention.test_an_hdb_root_must_be_a_file_symbol:{[t]
    .qunit.assertThrows[{.qetl.retention.define[`rt_str;`kind`root`table`dataset`horizon!(`hdb_partitions;"/tmp/x";`rtdeals;`rtdeals_ds;30D)]};::;
        "retention: rt_str: root must be a file symbol*";
        "a path string is not a file symbol"]};

.qt.qetl.retention.test_an_undeclared_dataset_is_not_pruned:{[t]
    root:.qt.qetl.retention.hdb[];
    .qunit.assertThrows[{.qetl.retention.run[`rt_never_declared;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b]};::;
        "retention: no retention named rt_never_declared is declared";
        "only a declaration names a dataset"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.02 2026.01.03 2026.02.20;"its partitions are untouched"]};


/ --- the registry ---------------------------------------------------------

/ #1028: the registry collapsed into a keyed table on its first declaration,
/ so a declaration of another kind - or the same keys in another order - was
/ refused with a bare 'mismatch. A deployment declares several at once.
.qt.qetl.retention.test_retentions_of_every_kind_are_declared_together:{[t]
    .qetl.retention.define[`rt_mix_hdb;`kind`root`table`dataset`horizon!(`hdb_partitions;`:/tmp/rt_mix;`rtdeals;`rtdeals_ds;30D)];
    .qetl.retention.define[`rt_mix_runs;`kind`table`horizon!(`ledger_rows;`etl_runs;30D)];
    .qetl.retention.define[`rt_mix_up;`kind`horizon!(`uptime_sessions;30D)];
    .qetl.retention.define[`rt_mix_order;`horizon`kind!(30D;`uptime_sessions)];
    .qunit.assertTrue[all `rt_mix_hdb`rt_mix_runs`rt_mix_up`rt_mix_order in .qetl.retention.declared[];"all four are declared"];
    .qunit.assertEquals[{(.qetl.retention.decl_of x)`kind} each `rt_mix_hdb`rt_mix_runs`rt_mix_up`rt_mix_order;
        `hdb_partitions`ledger_rows`uptime_sessions`uptime_sessions;"each reads back as the dictionary it was declared as"]};

/ #3404 COREB3-9: a misspelt root is refused, not planned as nothing forever.
.qt.qetl.retention.test_a_root_that_is_not_a_directory_is_refused:{[t]
    .qt.qetl.retention.declare[`rt_typo_root;`:/no/such/hdb_root];
    .qunit.assertThrows[.qetl.retention.run[`rt_typo_root;;()!()];.qt.qetl.retention.as_at;
        "retention: rt_typo_root: the root /no/such/hdb_root is not a directory - check hdb_partitions' root";"refused by name"]};

/ #3404 COREB3-9: a table no partition holds plans nothing, and says so.
.qt.qetl.retention.test_a_table_no_partition_holds_is_warned:{[t]
    root:.qt.qetl.retention.hdb[];
    .qetl.retention.define[`rt_typo_table;`kind`root`table`dataset`horizon!(`hdb_partitions;root;`rtdealz;`rtdeals_ds;30D)];
    lines:.qt.support.captured_log[0b;{.qetl.retention.run[`rt_typo_table;.qt.qetl.retention.as_at;()!()]}];
    .qunit.assertTrue[any {x like "*no partition of the root holds the table*"} each lines[;2];"a warning names it"]};

/ --- a day another writer replaces whole (`uqs data replay`) -------------

/ A claim over the day is withdrawn WHOLE, however far it reaches: which of its rows went with the partition is only known in the
/ calendar it was filed by, and a cut at another one leaves deleted rows claimed.
.qt.qetl.retention.test_a_replaced_day_withdraws_every_claim_whose_rows_it_held:{[t]
    day:2026.01.03;
    stage:{[ds;v;f;t;w] .qetl.coverage.stage_written[ds;`;v;`timestamp$f;`timestamp$t;4;w]};
    stage[`rtdeals_ds;`v1;day-1;day+2;(day-1)+til 3];    / over the day and its neighbors
    stage[`rtdeals_ds;`v2;day-1;day;(day-1;day)];        / the day before's window, whose rows reach into the day
    stage[`rtdeals_ds;`v3;day-1;day;enlist day-1];       / the day before alone
    stage[`rtdeals_ds;`v4;day+3;day+4;`date$()];         / wrote it does not say where, too far off to be the day
    stage[`rtdeals_ds;`v5;day-1;day;`date$()];           / and near enough to
    stage[`rtdeals_ds;`v6;day;day+1;enlist day];         / the day, and a claim of the same key overlapping it: withdrawn
    stage[`rtdeals_ds;`v6;day+0.5;day+2;enlist day+1];   / together, or the second still covers rows of the first
    stage[`other_ds;`v1;day;day+1;enlist day];           / another table's
    .qetl.coverage.stage_completion[`rtdeals_ds;`;`v7;`timestamp$day;`timestamp$day+1;0];  / a window that held nothing
    c:.qetl.retention.claims_on[enlist `rtdeals_ds;day];
    .qunit.assertEquals[asc c`source_version;`v1`v2`v5`v6`v6;"every claim that may hold a row of the day"];
    .qunit.assertEquals[count .qetl.retention.claims_on[`rtdeals_ds`other_ds;day];6;"for each dataset asked"];
    two:.qetl.retention.claims_on[enlist `rtdeals_ds;(day-1),day];
    .qunit.assertEquals[asc two`source_version;`v1`v2`v3`v5`v6`v6;"of either day, when two go together"];
    .qunit.assertEquals[.qetl.retention.withdraw_on[enlist `rtdeals_ds;day;.z.p];5;"all are withdrawn, and no other"];
    left:exec source_version from .qetl.coverage.read_disk[] where superseded_at=.qetl.coverage.still_current, dataset=`rtdeals_ds;
    .qunit.assertEquals[asc left;`v3`v4`v7;"whole: nothing is left of one that reached further"];
    .qunit.assertEquals[count .qetl.retention.claims_on[enlist `other_ds;day];1;"another table's claim is untouched"];
    .qunit.assertEquals[.qetl.retention.withdraw_on[enlist `rtdeals_ds;day;.z.p];0;"and there is nothing left to withdraw"]};

/ A removal that stops half way: only the claims over the days that went stay withdrawn, and a claim another run filed over since.
.qt.qetl.retention.test_a_withdrawal_is_put_back_but_for_the_days_that_went:{[t]
    day:2026.01.03;
    stage:{[v;f;t;w] .qetl.coverage.stage_written[`rtdeals_ds;`;v;`timestamp$f;`timestamp$t;4;w]};
    stage[`v1;;;]'[day+til 4;day+1+til 4;enlist each day+til 4];
    stage[`v2;day;day+2;day+0 1];                                 / over a day that goes and one that stays
    persist:.qetl.coverage.persist;
    `.qt.qetl.retention.writes set 0;
    `.qetl.coverage.persist set {[f;x] .qt.qetl.retention.writes+:1; f[]}[persist];
    n:.qetl.retention.withdraw_on[enlist `rtdeals_ds;day+til 4;at:.z.p];
    `.qetl.coverage.persist set persist;
    .qunit.assertEquals[(n;.qt.qetl.retention.writes);5 1;"all in one write of the ledger"];
    .qunit.assertEquals[count .qetl.retention.withdrawn_on[enlist `rtdeals_ds;day;at];2;"told from the others by its instant"];
    stage[`v3;day+3;day+4;enlist day+3];                          / another run, over the last day
    left:.qetl.retention.put_back[enlist `rtdeals_ds;day;at];
    .qunit.assertEquals[exec went by source_version from left;`v1`v2!(10b;enlist 1b);"the day that went, and the one filed over since"];
    now:select source_version,d:`date$range_from from .qetl.coverage.read_disk[] where superseded_at=.qetl.coverage.still_current, dataset=`rtdeals_ds;
    .qunit.assertEquals[asc now;asc ([] source_version:`v1`v1`v3; d:day+1 2 3);"the days that stayed are claimed again"]};

/ After the withdrawal every row that was in the replaced partition is in a gap, whatever calendar filed it: the stack's roll at
/ UTC midnight, at 17:00 New York on both days its clock changes, at midnight in Kolkata. The filing is the stack's own (.qdev.calendar).
.qt.qetl.retention.test_what_a_replay_deletes_is_replanned_in_every_roll_calendar:{[t]
    system "l scripts/jobs/attached_lib.q";
    was:.qetl.io.calendar;
    one:{[c]
        .qetl.io.use_calendar first c;
        day:c 1;
        h:(`timestamp$day-3)+0D01*til 24*7;                                 / an hour a window
        {.qetl.coverage.stage_written[`rtroll;`hourly;`v1;x;x+0D01;1;distinct .qetl.io.scoped_day_of (x;x+0D01-1)]} each h;
        w:(`timestamp$day-3)+0D06+1D*til 7;                                 / a day a window, on no calendar's day
        {.qetl.coverage.stage_written[`rtroll;`daily;`v1;x;x+1D;1;distinct .qetl.io.scoped_day_of x+0D00:30*til 48]} each w;
        / the replay's process adopts no calendar
        .qetl.io.use_calendar "";
        said:.qetl.retention.claims_on[enlist `rtroll;day];
        .qetl.retention.withdraw_on[enlist `rtroll;day;.z.p];
        .qetl.io.use_calendar first c;
        at:h where day=.qetl.io.scoped_day_of h;                            / rows the partition held
        r:{[said;at;p]
            cl:.qetl.coverage.claims[`rtroll;p;`v1;.z.p];
            planned:raze {[cl;x] .qetl.coverage.gaps[x`range_from;x`range_to;cl]}[cl] each select from said where partition=p;
            all {[g;x] any (g[`range_from]<=x) and x<g`range_to}[planned] each at}[said;at] each `hourly`daily;
        .qt.support.reset_coverage_ledger[];
        (count at;r)};
    ny:"off=61200000000000,adj=-18000000000000,zone=America/New_York,roll=6";
    r:one each ((""; 2026.12.02);(ny;2026.03.08);(ny;2026.03.09);(ny;2026.11.01);(ny;2026.11.02);
        ("off=0,adj=19800000000000,zone=Asia/Kolkata,roll=6";2026.12.02));
    .qetl.io.use_calendar was;
    .qunit.assertTrue[all 22<r[;0];"each day held about a day of rows: ",.Q.s1 r[;0]];
    .qunit.assertEquals[r[;1];6#enlist 11b;"and each of them is planned again, by hour and by day"]};

/ A misspelt dataset planned no claims, and an applied run removed partitions etl_coverage still claimed. A declaration
/ may only WARN about one - it can precede its worker, or name a table with no coverage - but an applied run refuses.
.qt.qetl.retention.test_a_dataset_nothing_knows_is_warned_at_define_and_refused_when_applied:{[t]
    root:.qt.qetl.retention.hdb[];
    bad:`kind`root`table`dataset`horizon!(`hdb_partitions;root;`rtdeals;`rtdeals_dea;30D);
    `.qt.qetl.retention.bad set bad;
    lines:.qt.support.captured_log[0b;{.qetl.retention.define[`rt_typo_ds;.qt.qetl.retention.bad]}];
    .qunit.assertTrue[`rt_typo_ds in .qetl.retention.declared[];"declared all the same"];
    .qunit.assertTrue[any {x like "*is its name right*"} each lines[;2];"with a warning"];
    .qunit.assertThrows[{.qetl.retention.run[`rt_typo_ds;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b]};::;
        "retention: rt_typo_ds: dataset rtdeals_dea is no dataset this process knows*";"the applied run refuses before removing"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.02 2026.01.03 2026.02.20;"its partitions are untouched"];
    .qetl.retention.define[`rt_nocov;bad,`dataset`no_coverage!(`rtdeals_dea;1b)];
    .qetl.retention.run[`rt_nocov;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"declared as having no coverage, it removes"]};

/ A table with no coverage by design names itself, or a dataset the ledger once held and pruned.
.qt.qetl.retention.test_a_dataset_named_as_the_table_or_claimed_in_the_ledger_is_applied:{[t]
    root:.qt.qetl.retention.hdb[];
    .qetl.retention.define[`rt_same;`kind`root`table`dataset`horizon!(`hdb_partitions;root;`rtdeals;`rtdeals;30D)];
    .qetl.retention.run[`rt_same;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"the table's own name needs no worker"]};

/ A wrong but REAL dataset name hid the claims under the table's own name: they block a run without supersede, and with it
/ the item goes, the claims stay and a warning names them.
.qt.qetl.retention.test_claims_under_the_tables_name_block_a_run_and_survive_supersede:{[t]
    root:.qt.qetl.retention.hdb[];
    .qetl.retention.define[`rt_wrong;`kind`root`table`dataset`horizon!(`hdb_partitions;root;`rtdeals;`rtother_ds;30D)];
    .qetl.coverage.stage_completion[`rtdeals;`;.qt.qetl.retention.v;`timestamp$2026.01.03;`timestamp$2026.01.04;4];
    .qetl.coverage.stage_completion[`rtother_ds;`;.qt.qetl.retention.v;`timestamp$2026.01.02;`timestamp$2026.01.03;4];
    .qunit.assertEquals[(.qetl.retention.plan[`rt_wrong;.qt.qetl.retention.as_at])`claims;1 1;"the plan counts both claims"];
    .qunit.assertThrows[{.qetl.retention.run[`rt_wrong;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b]};::;
        "retention: rt_wrong would remove 1 item(s) of rtdeals that etl_coverage claims under the table's own name rtdeals, not the declared dataset rtother_ds*";"refused without supersede"];
    .qunit.assertEquals[.qt.qetl.retention.held[root];2026.01.02 2026.01.03 2026.02.20;"nothing was removed"];
    lines:.qt.support.captured_log[0b;{.qetl.retention.run[`rt_wrong;.qt.qetl.retention.as_at;`apply`supersede!11b]}];
    .qunit.assertEquals[.qt.qetl.retention.held[root];enlist 2026.02.20;"with supersede the items go"];
    cur:{exec count i from .qetl.coverage.read_disk[] where dataset=x, superseded_at=.qetl.coverage.still_current};
    .qunit.assertEquals[(cur`rtdeals;cur`rtother_ds);(1;0);"the table-name claim stands, the dataset's is withdrawn"];
    .qunit.assertTrue[any {x like "*still claims under the table's own name*"} each lines[;2];"and a warning says so"]};

/ Another root's table of the same name, declared with its own dataset, can be pruned: its days go, the live HDB's claims stay.
.qt.qetl.retention.test_an_archive_root_prunes_and_leaves_the_live_hdbs_claims:{[t]
    arch:.qt.qetl.retention.hdb[];
    .qetl.coverage.stage_completion[`rtdeals;`;.qt.qetl.retention.v;`timestamp$2026.01.02;`timestamp$2026.01.04;4];
    .qetl.retention.define[`rt_arch;`kind`root`table`dataset`horizon!(`hdb_partitions;arch;`rtdeals;`rtother_ds;30D)];
    .qunit.assertThrows[{.qetl.retention.run[`rt_arch;.qt.qetl.retention.as_at;enlist[`apply]!enlist 1b]};::;
        "retention: rt_arch would remove 2 item(s) of rtdeals that etl_coverage claims under the table's own name*";"refused without supersede"];
    .qetl.retention.run[`rt_arch;.qt.qetl.retention.as_at;`apply`supersede!11b];
    .qunit.assertEquals[.qt.qetl.retention.held[arch];enlist 2026.02.20;"the archive's days are removed"];
    .qunit.assertEquals[exec count i from .qetl.coverage.read_disk[] where dataset=`rtdeals, superseded_at=.qetl.coverage.still_current;1;"the live claim is not withdrawn"]};
