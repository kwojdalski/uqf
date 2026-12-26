/ test_old_log.q - a tickerplant does not start on a day's log whose rows were written under other columns than its tables
/ have (scripts/processes/uqs_old_log.q). The comparison over a directory written here, and TorQ's own stp1 stopped and
/ started again on one.

system "l scripts/processes/uqs_old_log.q";
system "l scripts/processes/uqs_whole_log.q";

/ A plant day in `dir`: a log of `t` per entry of `logs`, (its recorded table; its messages), and the stpmeta that lists them.
/ @return the directory, a file symbol
.qt.qtorq.logshape.day:{[dir;t;logs]
    system "mkdir -p ",dir;
    d:hsym `$dir;
    fs:{[d;i;ms] f:` sv d,`$"stp1_t_",string i; f set (); h:hopen f; {[h;m] h enlist m}[h] each ms; hclose h; f}[d]'[til count logs;logs[;1]];
    (` sv d,`stpmeta) set ([] seq:`int$til count logs; logname:fs; tbls:count[logs]#enlist enlist t; schema:{[t;s] (enlist t)!enlist s}[t] each logs[;0]);
    d}

.qt.qtorq.logshape.dir:{[nm] "build/test-old-log/",(string .z.i),"/",nm}

.qt.qtorq.logshape.old:([] time:`timestamp$(); fill_id:`symbol$())
.qt.qtorq.logshape.new:([] time:`timestamp$(); fill_id:())
.qt.qtorq.logshape.row:(`upd;`executions;(enlist 2026.12.01D00:00:01;enlist `f1))

.qt.qtorq.logshape.test_a_log_is_compared_only_where_it_holds_rows_the_plant_would_replay:{[t]
    now:enlist[`executions]!enlist .qt.qtorq.logshape.new;
    changed:{[nm;now;logs] .qtorq.logshape.changed[.qt.qtorq.logshape.day[.qt.qtorq.logshape.dir nm;`executions;logs];now]};
    rows:(.qt.qtorq.logshape.old;enlist .qt.qtorq.logshape.row);
    .qunit.assertEquals[changed["rows";now;(rows;rows)];enlist "executions: fill_id is a symbol in the log, now a string";"named once, however many logs"];
    .qunit.assertEquals[changed["empty";now;enlist (.qt.qtorq.logshape.old;())];();"a log the older release opened and wrote nothing to"];
    .qunit.assertEquals[changed["same";now;enlist (.qt.qtorq.logshape.new;enlist .qt.qtorq.logshape.row)];();"this release's own"];
    .qunit.assertEquals[changed["gone";enlist[`trades]!enlist .qt.qtorq.logshape.new;enlist rows];();"a table the plant no longer has"];
    .qunit.assertEquals[.qtorq.logshape.changed[hsym `$.qt.qtorq.logshape.dir "none";now];();"no log at all"];
    .qunit.assertEquals[.qtorq.logshape.refuse[hsym `$.qt.qtorq.logshape.dir "empty";now];(::);"and the plant goes on to open the day's"];
    torn:.qt.qtorq.logshape.day[.qt.qtorq.logshape.dir "torn";`executions;enlist rows];
    (` sv torn,`stpmeta) 1: 0x0102;
    .qunit.assertEquals[.qtorq.logshape.changed[torn;now];();"a torn stpmeta"]};

.qt.qtorq.logshape.test_a_live_schema_change_leaves_a_log_every_replay_pads:{[t]
    was:getenv `UQF_EXPERIMENTAL_LIVE_SCHEMA;
    narrow:([] a:`long$()); wide:([] a:`long$(); b:`long$());
    got:{[narrow;wide;on] setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;on]; (.qtorq.logshape.differs[narrow;wide];.qtorq.logshape.differs[wide;narrow])}[narrow;wide] each ("";enlist "1");
    setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;was];
    .qunit.assertEquals[got;(("b is not in the log";"b is only in the log");("";"b is only in the log"));"narrower at the end, with the switch on, and only that"]};

/ TorQ's stp1 on the tables `schema` (lines of q), in `dir`: 1b once it serves, else the line it exited with.
.qt.qtorq.logshape.plant:{[dir;port;schema;f]
    (hsym `$dir,"/schema.q") 0: schema;
    pid:.qt.support.spawn_torq `proctype`procname`port`dir`extras`load!(`segmentedtickerplant;`stp1;port;dir;"-schemafile ",dir,"/schema.q";
        "scripts/processes/uqs_fresh_log.q scripts/processes/uqs_old_log.q scripts/processes/uqs_whole_log.q lib/torq/code/processes/segmentedtickerplant.q");
    .qt.support.note_pid[dir;pid];
    gone:{[pid] @[{system "kill -0 ",string x; 0b};pid;{[e] 1b}]};
    up:{[port] @[{h:hopen (`$":localhost:",string x;1000); r:1b~h"`dldir in key `.stplg"; hclose h; r};port;{[e] 0b}]};
    t0:.z.p; s:0b;
    while[(not s) and (not gone pid) and (.z.p-t0)<0D00:01; s:up port; if[not s; system "sleep 0.2"]];
    r:$[s; [h:hopen (`$":localhost:",(string port);5000); a:h f; hclose h; a]; last ls where (ls:read0 hsym `$dir,"/stp1.out") like "*uqs_old_log*"];
    .qt.support.stop_pid pid;
    while[(not gone pid) and (.z.p-t0)<0D00:01; system "sleep 0.2"];
    r}

/ The release before 2026-11-28 opened the next day's log at the roll and logged three fills to it; the new release's rdb1
/ replayed them, and refused every execution of the day. The plant is before both.
.qt.qtorq.logshape.test_stp1_refuses_the_open_log_of_an_older_release_and_keeps_it:{[t]
    port:.qt.support.free_port[];
    dir:.qt.qtorq.logshape.dir "plant";
    system "mkdir -p ",dir,"/hdb"; dir:(first system "pwd"),"/",dir;
    (hsym `$dir,"/process.csv") 0: ("host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd";"localhost,",(string port),",segmentedtickerplant,stp1,,1,0,,,,1,,q");
    wd:.qt.support.watchdog[dir;240];
    old:enlist "executions:([] time:`timestamp$(); sym:`symbol$(); fill_id:`symbol$())";
    new:enlist "executions:([] time:`timestamp$(); sym:`symbol$(); fill_id:())";
    plant:.qt.qtorq.logshape.plant[dir;port];
    empty:plant[old;"`executions in .stplg.logtabs"];
    after_empty:plant[new;"`executions in .stplg.logtabs"];
    logged:plant[old;".u.upd[`executions;(`EURUSD`EURUSD;`f1`f2)]; .stplg.ts[]; .stplg.rowcount`executions"];
    refused:plant[new;"1b"];
    again:plant[old;"r:0; upd:{[t;x] r+:count first x}; {-11!x} each exec distinct logname from .stpm.metatable; r"];
    .qt.support.stop_pid wd;
    .qunit.assertEquals[(empty;after_empty);11b;"a log nothing was written to does not stop the new release"];
    .qunit.assertEquals[logged;2;"two fills logged by the old one"];
    .qunit.assertTrue[refused like "*fill_id is a symbol in the log, now a string*";"the new one says which table and column"];
    .qunit.assertTrue[refused like "*as the upgrading guide*";"and the way out"];
    .qunit.assertEquals[again;2;"the old one starts on it again, both fills there"]};

/ ------------------------------------------------- a disk that was full for a moment (uqs_whole_log.q)

/ A file with the first bytes of a message after its whole ones, as an append to a full disk leaves it.
.qt.qtorq.logshape.half:{[f] f 1: (read1 f),0x0102030405060708;}

/ TorQ's stp1 kept the half message, logged every later batch after it, and published the rows it had said were NOT stored.
.qt.qtorq.logshape.test_stp1_cuts_a_half_message_off_its_log_and_takes_the_refused_rows_back:{[t]
    port:.qt.support.free_port[];
    dir:.qt.qtorq.logshape.dir "full";
    system "mkdir -p ",dir,"/hdb"; dir:(first system "pwd"),"/",dir;
    (hsym `$dir,"/process.csv") 0: ("host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd";"localhost,",(string port),",segmentedtickerplant,stp1,,1,0,,,,1,,q");
    wd:.qt.support.watchdog[dir;120];
    r:.qt.qtorq.logshape.plant[dir;port;enlist "executions:([] time:`timestamp$(); sym:`symbol$(); fill_id:())";
        ({[accept;half]
            f:exec first logname from currlog where tbl=`executions;
            accept[`executions;(enlist `EURUSD;enlist "f1")];
            / only the append itself is stood in for: half a message, and the error of a full disk
            `loghandles set enlist[`executions]!enlist {[half;f;msg] half f; '"No space left on device"}[half;f];
            refused:accept[`executions;(enlist `EURUSD;enlist "f2")];
            restoreloghandles[];
            held:count executions;
            accept[`executions;(enlist `EURUSD;enlist "f3")];
            .stplg.ts[];
            (refused;held;-11!(-2;f);.stplg.rowcount`executions;loghandles[`executions]=currlog[`executions;`handle])};.qtorq.accept_fn;.qt.qtorq.logshape.half)];
    .qt.support.stop_pid wd;
    .qunit.assertEquals[r;("No space left on device";1;2;2;1b);"refused with the reason, its row not published, and both batches the plant took can be replayed"]};

/ The same functions here, on stand-ins for the names of TorQ they use.
.qt.qtorq.logshape.test_a_failed_append_is_cut_off_and_the_error_kept:{[t]
    had:{[ns;n] $[n in key ns; (1b;get ` sv ns,n); (0b;::)]};
    saved:had[`.stplg] each `upd`badmsg`errorlogname; log_error:had[`.lg;`e];
    dir:.qt.qtorq.logshape.dir "it's here"; system "mkdir -p ",.qetl.job.bounded.state.shell_word dir;
    f:hsym `$dir,"/log"; f set (); `currlog set ([tbl:`t`err] logname:2#f; handle:2#hopen f);
    `.stplg.upd set `defaultbatch`immediate!({[t;x;now] currlog[t;`handle] enlist (`upd;t;x)};{[f;t;x;now] .qt.qtorq.logshape.half f; '"No space"}[f]);
    `.stplg.badmsg set {[f;e;t;x] .qt.qtorq.logshape.half f; '"No space either"}[f];
    `.stplg.errorlogname set `err; `.lg.e set {[ctx;msg] `.qt.qtorq.logshape.said set msg;};
    r:@[{[f]
        .qtorq.wholelog.install[];
        .stplg.upd[`defaultbatch][`t;1;.z.p];
        a:.[.stplg.upd`immediate;(`t;2;.z.p);{[e] e}];
        b:.[.stplg.badmsg;("x";`t;2);{[e] e}];
        said:.qt.qtorq.logshape.said;
        .stplg.upd[`defaultbatch][`t;3;.z.p]; n:-11!(-2;f);
        / a log that cannot be cut is named, with what to do
        c:.[.qtorq.wholelog.guarded;(`t;{[f;x] f 1: 200#0x00; system "chmod 400 ",.qetl.job.bounded.state.shell_word 1_string f; '"No space"};(f;0));{[e] e}];
        (a;b;n;said;c)};f;{[e] e}];
    {[h] @[hclose;h;::]} each exec distinct handle from currlog;
    ![`.;();0b;enlist `currlog];
    {[ns;n;was] $[first was; (` sv ns,n) set last was; ![ns;();0b;enlist n]]}'[`.stplg`.stplg`.stplg`.lg;`upd`badmsg`errorlogname`e;saved,enlist log_error];
    .qunit.assertEquals[r 0 1 2;("No space";"No space either";2);"each error as it was, and the batch after them is one a replay reads"];
    .qunit.assertTrue[r[3] like "*cut back to its whole messages*";"said in the plant's log"];
    .qunit.assertEquals[r 4;"No space";"the plant's own error"];
    .qunit.assertTrue[.qt.qtorq.logshape.said like "*restart stp1, which opens a new log*";"and what to do"]};
