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

.qt.qtorq.sym_check.run:{[] .qtorq.sym_check.run[.qt.qtorq.sym_check.root;.qt.qtorq.sym_check.wdb;2026.01.07]}

.qt.qtorq.sym_check.test_a_whole_sym_file_lets_the_process_start_and_is_recorded_after:{[t]
    .qunit.assertEquals[.qt.qtorq.sym_check.run[];"";"nothing against it"];
    .qunit.assertTrue[()~key .qetl.io.domain_record .qt.qtorq.sym_check.root;"and nothing written yet"];
    .qtorq.sym_check.record[];
    .qunit.assertEquals[first .qetl.io.domain_known .qetl.io.domain_record .qt.qtorq.sym_check.root;.qetl.io.domain_size .qt.qtorq.sym_check.root;"the size the load left"];
    .qunit.assertEquals[.qetl.io.domain_also;(`symbol$())!();"the WDB's directory is judged for this one check"]};

/ The start makes today again from the log, so a copy of the sym file that lacks what only today used is right; an earlier day's is not made again.
.qt.qtorq.sym_check.test_the_day_the_start_makes_again_is_not_judged_and_an_earlier_one_is:{[t]
    f:` sv .qt.qtorq.sym_check.root,`sym;
    f set 3#.qt.qtorq.sym_check.sym;
    .qunit.assertEquals[.qt.qtorq.sym_check.run[];"";"today's own symbols are not asked for"];
    .qetl.io.domain_judged:(`symbol$())!();
    f set 2#.qt.qtorq.sym_check.sym;
    .qunit.assertTrue[.qt.qtorq.sym_check.run[] like "hdb: the sym file holds 2 entries and wdbhdb/2026.01.06/trade.sym*";"yesterday's, not moved yet, are"];
    .qunit.assertEquals[.qtorq.sym_check.not_judged[`:/no/such/dir;2026.01.07];`symbol$();"no directory yet"]};

.qt.qtorq.sym_check.test_a_setting_is_a_path_or_none:{[t]
    `.qt.qtorq.sym_check.given set `hdbdir;
    .qunit.assertEquals[.qtorq.sym_check.setting `.qt.qtorq.sym_check.given;`:hdbdir;"as a file symbol"];
    `.qt.qtorq.sym_check.given set "text";
    .qunit.assertEquals[.qtorq.sym_check.setting each `.qt.qtorq.sym_check.given`.qt.qtorq.sym_check.nothing;``;"anything else is none"]};

/ In the process: it ends before the script loaded after it, which deletes the day and writes it again.
.qt.qtorq.sym_check.test_the_process_does_not_start_on_a_sym_file_that_is_gone:{[t]
    r:.qt.qtorq.sym_check.root; f:first system "mktemp -d";
    (hsym `$f,"/start.q") 0: (
        "{system \"l src/etl/core/\",x} each (\"log.q\";\"backfill_state.q\";\"lock_wait.q\";\"io_hdb.q\";\"io_hdb_claims.q\");";
        ".lg.e:{[a;b] -1 \"ERR \",b;};";
        ".wdb.hdbdir:`$\"",(1_string r),"\"; .wdb.savedir:`$\"",(1_string .qt.qtorq.sym_check.wdb),"\";";
        "system \"l scripts/processes/uqs_sym_check.q\";";
        "-1 \"the day is replayed\"; exit 0");
    said:.qt.qproc.hdbstaged.run[f;f,"/start.q";""];
    .qunit.assertTrue[(any said[0] like "the day is replayed") and 0=said 1;"whole: it goes on"];
    hdel ` sv r,`sym;
    said:.qt.qproc.hdbstaged.run[f;f,"/start.q";""];
    .qunit.assertEquals[said 1;1;"gone: it ends"];
    .qunit.assertTrue[not any said[0] like "the day is replayed";"before the replay"];
    .qunit.assertTrue[any said[0] like "ERR not started - nothing was deleted or written*";"saying so"];
    .qunit.assertTrue[()~key ` sv r,`sym;"and no new sym file was made"]};
