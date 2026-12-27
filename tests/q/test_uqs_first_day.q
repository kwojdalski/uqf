/ test_uqs_first_day.q - an HDB process on a database that lacks declared tables (scripts/processes/uqs_first_day.q), in a process
/ of its own: the database is its working directory.

/ Load `<dir>/hdb` as hdb1 does, then the script, and run `ask` (lines that print).
.qt.qtorq.firstday.serve:{[dir;ask]
    root:first system "pwd";
    (hsym `$dir,"/serve.q") 0: (enlist["system \"l ",dir,"/hdb\";"],
        enlist[".lg.w:{[a;b] -1 \"WARN \",b;}; .lg.e:{[a;b] -1 \"ERR \",b;}; reload:{[d] system \"l .\"};"],
        enlist[".dataaccess.metainfo:([tablename:`$()] n:`long$()); .checkinputs.getmetainfo:{([tablename:tables[]] n:count each cols each tables[])};"],
        ({[root;f] "system \"l ",root,"/src/etl/core/",f,"\";"}[root] each ("io_hdb.q";"io_hdb_claims.q";"hdb_history.q")),
        enlist["system \"l ",root,"/scripts/processes/uqs_mounted.q\";"],
        enlist["system \"l ",root,"/scripts/processes/uqs_first_day.q\";"]),ask,enlist "exit 0";
    system "env TORQDATA=",dir," ",.qt.support.q_interpreter[]," ",dir,"/serve.q -q < /dev/null 2>&1"}

.qt.qtorq.firstday.dir:{[]
    d:first system "mktemp -d"; system "mkdir ",d,"/hdb";
    (hsym `$d,"/database.q") 0: ("trade:([]time:`timestamp$(); sym:`g#`symbol$(); px:`float$())";"quote:([] time:`timestamp$(); sym:`symbol$(); bid:())";"/ not:(a table)");
    d}

/ hdb1 exited on it, and the first day saved was served by nobody.
.qt.qtorq.firstday.test_an_empty_hdb_serves_the_declared_tables_and_then_the_first_day_saved:{[t]
    d:.qt.qtorq.firstday.dir[];
    r:.qt.qtorq.firstday.serve[d;("-1 .Q.s1 (tables[];cols trade;count select from trade where date=2026.01.05,sym=`a;.Q.pf;.Q.PV);";
        "{(` sv `:2026.01.05,x,`) set .Q.en[`:.] y}'[`trade`quote;(([] time:2#2026.01.05D10; sym:`a`b; px:1 2f);([] time:enlist 2026.01.05D10; sym:enlist `a; bid:enlist 1 2f))];";
        "reload .z.d; -1 .Q.s1 (count select from trade where date=2026.01.05,sym=`a;.Q.PV;count .dataaccess.metainfo);")];
    .qunit.assertTrue[first[r] like "WARN 2 declared table(s) are not in the HDB yet*trade, quote";"said"];
    .qunit.assertEquals[r 1;"(`quote`trade;`date`time`sym`px;0;`date;,2000.01.01)";"empty, with the partition column, and no day here"];
    .qunit.assertEquals[r 2;"(1;,2026.01.05;2)";"after the reload, the stored ones"]};

.qt.qtorq.firstday.test_the_stored_tables_of_a_partly_filled_hdb_stay_and_a_whole_one_is_left_alone:{[t]
    d:.qt.qtorq.firstday.dir[]; h:hsym `$d,"/hdb";
    put:{[h;n;x] (` sv h,`2026.01.05,n,`) set .Q.en[h] x}[h];
    put[`trade;([] time:2#2026.01.05D10; sym:`a`b; px:1 2f)];
    ask:enlist "-1 .Q.s1 (count select from trade where date=2026.01.05;count select from quote where date=2026.01.05;.Q.PV;.Q.qp trade;reload);";
    r:.qt.qtorq.firstday.serve[d;ask];
    .qunit.assertTrue[first[r] like "WARN 1 declared table(s)*: quote";"only what it lacks"];
    .qunit.assertTrue[r[1] like "(2;0;,2026.01.05;1b;*";"beside the stored one, mapped"];
    put[`quote;([] time:enlist 2026.01.05D10; sym:enlist `a; bid:enlist 1 2f)];
    r:.qt.qtorq.firstday.serve[d;ask];
    .qunit.assertEquals[r;enlist "(2;1;,2026.01.05;1b;{[d] system \"l .\"})";"nothing said, nothing changed"]};
