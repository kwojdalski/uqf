/ test_hdb_history.q - what the files around an HDB say of its past (src/etl/core/hdb_history.q,
/ scripts/processes/uqs_mounted.q), and the processes that ask.

system "l scripts/processes/uqs_mounted.q";

/ A data directory with these HDB entries, days in the WDB's directory and (day; bytes) logs.
.qt.qetl.io.history.dir:{[hdb;wdb;logs]
    d:first system "mktemp -d"; system "mkdir ",d,"/hdb ",d,"/wdbhdb ",d,"/tplogs";
    {[d;n] system "mkdir -p ",d,"/hdb/",n}[d] each hdb; {[d;n] system "mkdir ",d,"/wdbhdb/",string n}[d] each wdb;
    {[d;l] t:d,"/tplogs/stp1_",string l 0; system "mkdir -p ",t; (hsym `$t,"/stp1_trade_1") 1: (l 1)#0x00; (hsym `$t,"/stp1_heartbeat_1") 1: 99#0x00}[d] each logs;
    d}
.qt.qetl.io.history.ask:{[d] .qtorq.mounted.refusal . hsym `$d,/:("/hdb";"/tplogs";"/wdbhdb")}

/ hdb1 served an unmounted volume's mount point as a first day, and wdb1 would have saved into it.
.qt.qetl.io.history.test_an_empty_root_with_a_past_is_not_a_new_hdb:{[t]
    ask:.qt.qetl.io.history.ask; dir:.qt.qetl.io.history.dir; d1:2026.01.05; d2:2026.01.06;
    .qunit.assertEquals[ask each (dir[();();()];dir[();enlist d1;enlist (d1;50)];dir[();();enlist (d1;8)];dir[enlist "2015.01.08";();enlist (d1;50)];dir[();();enlist (.z.d;50)]);5#enlist "";
        "new; stopped on its first evening; a day nothing was logged on; one that holds a day; and the live day is no evidence"];
    d:dir[();enlist d2;((d1;50);(d2;50))];
    .qunit.assertTrue[all ask[d] like/: ("no day in the HDB at *";"*the tickerplant logged 2026.01.05, which is not in wdb1*";"*Mount it*";"*/hdb.new`");"a logged day the WDB no longer has was saved"];
    system "gzip ",d,"/tplogs/stp1_2026.01.05/*"; .qunit.assertTrue[0<count ask d;"gzipped too"];
    system "touch ",d,"/hdb.new"; .qunit.assertEquals[ask d;"";"the operator says it is new"];
    r:hsym `$d,"/hdb"; a:.qtorq.mounted.no_longer_new r; system "mkdir ",d,"/hdb/2026.01.07"; b:.qtorq.mounted.no_longer_new r; system "rmdir ",d,"/hdb/2026.01.07";
    .qunit.assertEquals[(a;b;count ask d);(0b;1b;count ask d);"which ends with the first day"]; .qunit.assertTrue[0<count ask d;"so an unmounted volume is told again"];
    e:dir[();();()]; .qetl.io.domain_record[hsym `$e,"/hdb"] 0: enlist "4096 2026.01.05";
    .qunit.assertTrue[ask[e] like "*its sym file is on record with 4096 bytes*";"the record beside it"];
    (hsym `$e,"/hdb/sym") set `a`b; .qunit.assertEquals[ask e;"";"which says nothing once the sym file is there"];
    .qunit.assertEquals[.qtorq.mounted.refusal[`:;`:x;`:y];"";"a process that was told no directory"]};

/ @return (what it said; its exit code)
.qt.qetl.io.history.run:{[d;lines]
    (hsym `$d,"/run.q") 0: (".lg.e:{[a;b] -1 \"ERR \",b;}; .lg.w:{[a;b] -1 \"WRN \",b;}; .proc.cd:{.z.d}; reload:{[d] ()};";"{system \"l src/etl/core/\",x} each (\"log.q\";\"backfill_state.q\";\"lock_wait.q\";\"io_hdb.q\";\"io_hdb_claims.q\";\"hdb_history.q\"); system \"l scripts/processes/uqs_mounted.q\";"),lines,enlist "-1 \"started\"; exit 0";
    r:system "(env KDBHDB=",d,"/hdb KDBTPLOG=",d,"/tplogs KDBWDB=",d,"/wdbhdb TORQDATA=",d," ",.qt.support.q_interpreter[]," ",d,"/run.q -q < /dev/null 2>&1; echo $?)";
    (-1_r;"J"$last r)}

.qt.qetl.io.history.test_hdb1_and_wdb1_do_not_start_on_it:{[t]
    d:.qt.qetl.io.history.dir[();();enlist (2026.01.05;50)];
    wdb:(".wdb.hdbdir:`$\"",d,"/hdb\"; .wdb.savedir:`$\"",d,"/wdbhdb\";";"system \"l scripts/processes/uqs_sym_check.q\";");
    both:{[d;ls] .qt.qetl.io.history.run[d] each ls}[d;(enlist "system \"l scripts/processes/uqs_first_day.q\";";wdb)];
    .qunit.assertEquals[both[;1];1 1;"they exit"];
    .qunit.assertTrue[all {(any x like "ERR not started*") and any x like "*no day in the HDB at*"} each both[;0];"and say why"];
    system "mkdir ",d,"/hdb/2026.01.05";
    system "touch ",d,"/hdb.new";
    .qunit.assertEquals[(.qt.qetl.io.history.run[d] each (enlist "system \"l scripts/processes/uqs_first_day.q\";";wdb))[;1];0 0;"mounted, they start"];
    .qunit.assertEquals[key hsym `$d,"/hdb.new";();"and take the marker away"]};
