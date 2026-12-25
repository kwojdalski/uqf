// test_attached_readers.q - the check an attached backfill makes of its HDB readers before
// readiness advances (#1773): scripts/jobs/attached_lib.q. Load qunit.q and support.q first.
//
// The reader-side lambda is run in process against a real partitioned directory built with .Q.dpft,
// which is what it sees over IPC on a TorQ HDB; .Q.pv is set by hand to what a loaded database holds.

system "l scripts/jobs/attached_lib.q";

.qt.qetl.attached.root:`:build/test_attached_readers

.qt.qetl.attached.cols:`time`sym`price

.qt.qetl.attached.types:"psf"

.qt.qetl.attached.d:{[n] 2026.09.10+n}

// One date's partition of table pb: the expected shape, or without price, or with price a long,
// or holding a different table altogether.
.qt.qetl.attached.write:{[d;kind]
    t:([] time:2#`timestamp$d; sym:`A`B; price:1.5 2.5);
    t:$[kind~`ok; t; kind~`no_price; `time`sym#t; kind~`long_price; update price:1 2 from t; kind~`other; ([] time:2#`timestamp$d; sym:`A`B; qty:1 2); '"kind"];
    tab:$[kind~`other; `other; `pb];
    tab set t;
    .Q.dpft[.qt.qetl.attached.root;d;`sym;tab];
    ![`.;();0b;enlist tab]}

// A database with a partition per (offset; kind) pair, and .Q.pv as a loaded database would hold it.
.qt.qetl.attached.world:{[spec]
    system "rm -rf build/test_attached_readers; mkdir -p build/test_attached_readers";
    {.qt.qetl.attached.write[.qt.qetl.attached.d x 0;x 1]} each spec;
    `.Q.pv set asc .qt.qetl.attached.d spec[;0];
    }

.qt.qetl.attached.inspect:{[dates]
    .qdev.attached.inspect[.qt.qetl.attached.root;`pb;dates;.qt.qetl.attached.cols;.qt.qetl.attached.types]}

.qt.qetl.attached.tearDown_pv:{[] system "rm -rf build/test_attached_readers"; `.Q.pv set `date$();}

.qt.qetl.attached.test_a_database_holding_every_covered_date_has_no_problem:{[t]
    .qt.qetl.attached.world[((0;`ok);(1;`ok);(2;`ok))];
    .qunit.assertEquals[.qt.qetl.attached.inspect[.qt.qetl.attached.d 0 2];();"complete partitions serve the covered dates"]};

// acceptance 1: the table is visible (the latest partition holds it) but a covered older date lacks it
.qt.qetl.attached.test_a_covered_older_date_without_the_table_is_named:{[t]
    .qt.qetl.attached.world[((0;`other);(2;`ok))];
    r:.qt.qetl.attached.inspect[.qt.qetl.attached.d 0];
    .qunit.assertEquals[r;enlist "2026.09.10: no pb directory";"the date and the table are named"]};

// acceptance 2: a covered date lacks a required column, or holds it with another type
.qt.qetl.attached.test_a_covered_date_missing_a_column_is_named:{[t]
    .qt.qetl.attached.world[((0;`no_price);(2;`ok))];
    .qunit.assertEquals[.qt.qetl.attached.inspect[.qt.qetl.attached.d 0];enlist "2026.09.10: pb lacks column(s) price";"the missing column is named"]};

.qt.qetl.attached.test_a_covered_date_with_an_incompatible_column_type_is_named:{[t]
    .qt.qetl.attached.world[((0;`long_price);(2;`ok))];
    .qunit.assertEquals[.qt.qetl.attached.inspect[.qt.qetl.attached.d 0];enlist "2026.09.10: pb has incompatible type for price";"the column is named"]};

.qt.qetl.attached.test_every_failing_date_is_reported_together:{[t]
    .qt.qetl.attached.world[((0;`other);(1;`no_price);(2;`ok))];
    r:.qt.qetl.attached.inspect[.qt.qetl.attached.d 0 1 2];
    .qunit.assertEquals[r;("2026.09.10: no pb directory";"2026.09.11: pb lacks column(s) price");"both are reported, not the first only"]};

// the contract is a query over the covered dates: an older date nobody covered may be bare
.qt.qetl.attached.test_an_uncovered_older_date_is_not_checked:{[t]
    .qt.qetl.attached.world[((0;`other);(1;`ok);(2;`ok))];
    .qunit.assertEquals[.qt.qetl.attached.inspect[.qt.qetl.attached.d 1 2];();"only the covered dates are promised"]};

.qt.qetl.attached.test_a_latest_partition_without_the_table_is_named:{[t]
    .qt.qetl.attached.world[((0;`ok);(2;`other))];
    r:.qt.qetl.attached.inspect[.qt.qetl.attached.d 0];
    .qunit.assertEquals[r;enlist "latest partition 2026.09.12 has no pb directory, so the database does not list the table";"the table list comes from the latest partition"]};

.qt.qetl.attached.test_a_database_with_no_partitions_is_refused_whole:{[t]
    `.Q.pv set `date$();
    .qunit.assertEquals[.qt.qetl.attached.inspect[.qt.qetl.attached.d 0];enlist "no date partitions are mapped: not a partitioned database";"nothing to serve from"]};

.qt.qetl.attached.test_the_expected_shape_puts_time_first_and_skips_general_columns:{[t]
    s:.qdev.attached.shape_of[([] sym:`symbol$(); bid_prices:(); price:`float$())];
    .qunit.assertEquals[s;`columns`types!(`time`sym`bid_prices`price;"ps f");"time is prepended; a nested column's type is blank"]};

.qt.qetl.attached.test_readers_are_named_by_name_host_and_port:{[t]
    r:.qdev.attached.readers enlist[`readers]!enlist enlist "hdb1@localhost:6001,hdb2@otherhost:6002";
    .qunit.assertEquals[(r`name;r`host;r`port);(`hdb1`hdb2;`localhost`otherhost;6001 6002);"each reader is name@host:port"]};

.qt.qetl.attached.test_no_readers_is_an_empty_typed_table:{[t]
    r:.qdev.attached.readers enlist[`readers]!enlist enlist "_none_";
    .qunit.assertEquals[(count r;type r`name);(0;11h);"typed, so name reads as a symbol list either way"]};

.qt.qetl.attached.test_with_no_readers_nothing_is_asked_and_nothing_fails:{[t]
    .qdev.attached.readers_named:.qdev.attached.readers enlist[`readers]!enlist enlist "_none_";
    .qdev.attached.dataset:`pb;
    .qdev.attached.reach_user:"nobody";
    r:.qdev.attached.reload_all[`date$()];
    .qunit.assertEquals[(r`registered;r`reloaded;count r`failed);(0;0;0);"there is no reader to fall short"]};

.qt.qetl.attached.test_the_reload_interval_defaults_to_thirty_seconds:{[t]
    .qunit.assertEquals[.qdev.attached.reload_interval[];0D00:00:30;"unset or invalid hdb_reload_seconds means 30"]};

// #3315: an attached reload told the gateways nothing, so a backfilled date stayed unroutable; reloadend makes
// them re-read their servers. #3383: never reloadstart - this runs at every mid-run reload, and reloadstart
// fails a gateway's in-flight queries. Every hopen is replaced here.
.qt.qetl.attached.log:()

// Run reload_all with inform_one and reload_one replaced by recorders; gateway gw2 refuses `bad`.
.qt.qetl.attached.told:{[bad]
    keep:(.qdev.attached.inform_one;.qdev.attached.reload_one);
    `.qt.qetl.attached.log set ();
    `.qdev.attached.inform_one set {[bad;u;p;m;g] `.qt.qetl.attached.log set .qt.qetl.attached.log,enlist (m;g`name);
        $[(g[`name]=`gw2) and m in bad; (0b;string[m]," failed: refused"); (1b;"")]}[bad];
    `.qdev.attached.reload_one set {[u;p;n;r] `.qt.qetl.attached.log set .qt.qetl.attached.log,enlist (`reload;r`name); (1b;"")};
    .qdev.attached.readers_named:.qdev.attached.readers enlist[`readers]!enlist enlist "hdb1@localhost:6001";
    .qdev.attached.gateways_named:.qdev.attached.gateways enlist[`gateways]!enlist enlist "gw1@localhost:6101,gw2@otherhost:6102";
    .qdev.attached.dataset:`pb;
    .qdev.attached.reach_user:"nobody";
    r:@[.qdev.attached.reload_all;`date$();{[e] e}];
    `.qdev.attached.inform_one`.qdev.attached.reload_one set' keep;
    .qdev.attached.gateways_named:.qdev.attached.gateways enlist[`gateways]!enlist enlist "_none_";
    r}

.qt.qetl.attached.test_gateways_are_told_only_reloadend_after_the_readers:{[t]
    r:.qt.qetl.attached.told[`symbol$()];
    .qunit.assertEquals[.qt.qetl.attached.log;((`reload;`hdb1);(`reloadend;`gw1);(`reloadend;`gw2));
        "the readers, then reloadend to each gateway - no reloadstart to fail their queries in flight"];
    .qunit.assertEquals[(r`registered;r`reloaded;r`failed);(3;3;());"each gateway counts as one more process told"]};

.qt.qetl.attached.test_three_mid_run_reloads_never_send_reloadstart:{[t]
    logs:{[x] .qt.qetl.attached.told[`symbol$()]; .qt.qetl.attached.log} each til 3;
    .qunit.assertFalse[`reloadstart in raze first each' logs;"a reload every 30 seconds ends no gateway query"]};

.qt.qetl.attached.test_a_gateway_that_refuses_reloadend_is_a_failure:{[t]
    r:.qt.qetl.attached.told[enlist `reloadend];
    .qunit.assertEquals[(r`registered;r`reloaded;r`failed);(3;2;enlist "gw2: reloadend failed: refused");
        "the run is not queryable while a gateway cannot route the new dates"]};

.qt.qetl.attached.test_gateways_are_named_like_readers:{[t]
    g:.qdev.attached.gateways enlist[`gateways]!enlist enlist "_none_";
    .qunit.assertEquals[(count g;type g`name);(0;11h);"_none_ is an empty typed table"]};

// ERRMSG3-8: a type mismatch named `data check --apply`, which never repairs a type, with NAME left in
.qt.qetl.attached.test_a_type_mismatch_names_data_migrate_and_a_missing_column_data_check:{[t]
    was:.qdev.attached.attachment;
    .qdev.attached.attachment:"pb-uat";
    fill:"uqs data check --attachment pb-uat --apply";
    typed:.qdev.attached.remedy[`pb;enlist "2026.09.10: pb has incompatible type for price";fill];
    gone:.qdev.attached.remedy[`pb;enlist "2026.09.10: pb lacks column(s) price";fill];
    .qdev.attached.attachment:was;
    .qunit.assertTrue[0<count typed ss "uqs data migrate --table pb --attachment pb-uat --date DATE --cast COLUMN";"the cast is named, for this attachment"];
    .qunit.assertFalse[0<count typed ss fill;"data check is not offered for a type"];
    .qunit.assertEquals[gone;"fill the older partitions with ",fill;"a missing column is data check's"]};


/ A fixed-offset roll zone has one row; it began at 1970.01.01 and the walk starts a week before the earliest time asked, so a time before 1970.01.08
/ found a null adjustment, a null roll, and `while[b>=0Np]` looped for ever. Run in a q of its own under `timeout`, so a regression ends the test, not the suite.
.qt.qetl.attached_readers.calendar_in_a_child:{[lines]
    d:first system "mktemp -d";
    (hsym `$d,"/t.q") 0: ("\\l src/init.q";"\\l src/etl/init.q";"\\l scripts/jobs/attached_lib.q"),lines,enlist "exit 0";
    out:system "exec timeout -k 5 40 ",(first .z.X)," ",d,"/t.q -q </dev/null 2>&1";
    system "command rm -rf ",d;
    $[10h=type out; out; last out]}

.qt.qetl.attached_readers.test_a_time_before_1970_has_rolls_under_a_fixed_offset_and_is_refused_by_name_under_a_zone:{[t]
    r:.qt.qetl.attached_readers.calendar_in_a_child enlist "-1 .Q.s1 count .qdev.calendar.adopt[79200000000000;0;`;6]; -1 .Q.s1 first .qdev.calendar.rolls[1970.01.01D0;1970.01.03D0];";
    .qunit.assertTrue[r like "*1969.12.25D22:00:00*";"a fixed offset answers for 1970.01.01 and before: ",r];
    r:.qt.qetl.attached_readers.calendar_in_a_child enlist ".qdev.calendar.adopt[61200000000000;0;`$\"America/New_York\";6]; -1 @[{.qdev.calendar.rolls[1900.01.01D0;1900.01.03D0]};::;{\"ERR \",x}];";
    .qunit.assertTrue[r like "ERR calendar: the roll zone has no adjustment that early*";"a zone's table begins later: refused, not looped on: ",r]};
