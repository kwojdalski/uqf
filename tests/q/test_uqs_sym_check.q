/ test_uqs_sym_check.q - the HDB's sym file is judged before wdb.q and tickerlogreplay.q enumerate into it as they load
/ (scripts/processes/uqs_sym_check.q).

/ An HDB with one stored day, and a WDB directory with an earlier day not yet moved and today's; the script loaded with no root set.
.qt.qtorq.sym_check.beforeNamespace_load:{[]
    system "l scripts/processes/uqs_sym_check.q";
    b:first system "mktemp -d";
    `.qt.qtorq.sym_check.root set r:hsym `$b,"/hdb";
    `.qt.qtorq.sym_check.wdb set w:hsym `$b,"/wdbhdb";
    put:{[r;d;day;s] (` sv d,(`$string day),`trade`) set .Q.en[r;([] time:day+0D00:00:01*til count s; sym:s)]}[r];
    put[r;2026.01.05;`A`B];
    put[w;2026.01.06;`A`B`C];
    put[w;2026.01.07;`A`B`C`D];
    `.qt.qtorq.sym_check.sym set get ` sv r,`sym}

.qt.qtorq.sym_check.setUp_whole:{[]
    (` sv .qt.qtorq.sym_check.root,`sym) set .qt.qtorq.sym_check.sym;
    .qetl.io.domain_judged:(`symbol$())!()}

.qt.qtorq.sym_check.run:{[] .qtorq.sym_check.run .qt.qtorq.sym_check.root}

.qt.qtorq.sym_check.test_a_whole_sym_file_lets_the_process_start_and_is_recorded_after:{[t]
    .qunit.assertEquals[.qt.qtorq.sym_check.run[];"";"nothing against it"];
    .qunit.assertTrue[()~key .qetl.io.domain_record .qt.qtorq.sym_check.root;"and nothing written yet"];
    .qtorq.sym_check.record[];
    .qunit.assertEquals[first .qetl.io.domain_known .qetl.io.domain_record .qt.qtorq.sym_check.root;.qetl.io.domain_size .qt.qtorq.sym_check.root;"the size the load left"]};

/ The HDB alone decides whether the process starts. An earlier day left in the WDB's directory that the sym file does not cover - the
/ stack stopped before its end of day, then the HDB was replaced - refused every start, and nothing the refusal named could help.
.qt.qtorq.sym_check.test_an_earlier_day_left_in_the_wdb_directory_is_named_and_does_not_stop_the_start:{[t]
    f:` sv .qt.qtorq.sym_check.root,`sym;
    left:{[today] .qtorq.sym_check.left_over[.qt.qtorq.sym_check.root;.qt.qtorq.sym_check.wdb;today]};
    .qunit.assertEquals[left 2026.01.07;`symbol$();"covered: nothing to say"];
    f set 2#.qt.qtorq.sym_check.sym;
    .qunit.assertEquals[.qt.qtorq.sym_check.run[];"";"the HDB's own partitions are whole, so it starts"];
    .qunit.assertEquals[left 2026.01.07;enlist `2026.01.06;"the earlier day is named, not the day made again"];
    .qunit.assertEquals[.qtorq.sym_check.left_over[.qt.qtorq.sym_check.root;`:/no/such/dir;2026.01.07];`symbol$();"no directory yet"];
    .qetl.io.domain_judged:(`symbol$())!();
    f set 1#.qt.qtorq.sym_check.sym;
    .qunit.assertTrue[.qt.qtorq.sym_check.run[] like "hdb: the sym file holds 1 entries and hdb/2026.01.05/trade.sym*";"the HDB's partitions are judged as before"]};

.qt.qtorq.sym_check.test_a_setting_is_a_path_or_none:{[t]
    `.qt.qtorq.sym_check.given set `hdbdir;
    .qunit.assertEquals[.qtorq.sym_check.setting `.qt.qtorq.sym_check.given;`:hdbdir;"as a file symbol"];
    `.qt.qtorq.sym_check.given set "text";
    .qunit.assertEquals[.qtorq.sym_check.setting each `.qt.qtorq.sym_check.given`.qt.qtorq.sym_check.nothing;``;"anything else is none"]};

/ In the process: it ends before the script loaded after it, which deletes the day and writes it again.
.qt.qtorq.sym_check.test_the_process_does_not_start_on_a_sym_file_that_is_gone:{[t]
    r:.qt.qtorq.sym_check.root; f:first system "mktemp -d";
    (hsym `$f,"/start.q") 0: (
        "{system \"l src/etl/core/\",x} each (\"log.q\";\"backfill_state.q\";\"lock_wait.q\";\"io_hdb.q\";\"io_hdb_claims.q\";\"hdb_history.q\"); system \"l scripts/processes/uqs_mounted.q\";";
        ".lg.e:{[a;b] -1 \"ERR \",b;}; .lg.w:{[a;b] -1 \"WRN \",b;}; .proc.cd:{2026.01.07};";
        ".wdb.hdbdir:`$\"",(1_string r),"\"; .wdb.savedir:`$\"",(1_string .qt.qtorq.sym_check.wdb),"\";";
        "system \"l scripts/processes/uqs_sym_check.q\";";
        "-1 \"the day is replayed\"; exit 0");
    said:.qt.qproc.hdbstaged.run[f;f,"/start.q";""];
    .qunit.assertTrue[(any said[0] like "the day is replayed") and 0=said 1;"whole: it goes on"];
    .qunit.assertTrue[not any said[0] like "WRN *";"and says nothing"];
    (` sv r,`sym) set 2#.qt.qtorq.sym_check.sym;
    said:.qt.qproc.hdbstaged.run[f;f,"/start.q";""];
    .qunit.assertTrue[(any said[0] like "the day is replayed") and 0=said 1;"an earlier WDB day not covered: it goes on"];
    .qunit.assertEquals[count where said[0] like "*still holds 2026.01.06,*";1;"naming the day, once"];
    hdel .qetl.io.domain_record r;
    hdel ` sv r,`sym;
    said:.qt.qproc.hdbstaged.run[f;f,"/start.q";""];
    .qunit.assertEquals[said 1;1;"gone: it ends"];
    .qunit.assertTrue[not any said[0] like "the day is replayed";"before the replay"];
    .qunit.assertTrue[any said[0] like "ERR not started - nothing was deleted or written*";"saying so"];
    .qunit.assertTrue[()~key ` sv r,`sym;"and no new sym file was made"]};
