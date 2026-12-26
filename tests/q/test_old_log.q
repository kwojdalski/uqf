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
        "scripts/processes/uqs_fresh_log.q scripts/processes/uqs_old_log.q src/etl/core/log_tail.q scripts/processes/uqs_whole_log.q lib/torq/code/processes/segmentedtickerplant.q");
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

/ TorQ's stp1 with one table, an accept_fn and a stand-in for a full disk: `half` replaces the append to `executions only, with
/ half a message and the error of a full disk. `f` gets (accept; full; a sender of one row; roll) and runs on the plant.
.qt.qtorq.logshape.on_a_plant:{[nm;f]
    port:.qt.support.free_port[];
    dir:.qt.qtorq.logshape.dir nm;
    system "mkdir -p ",dir,"/hdb"; dir:(first system "pwd"),"/",dir;
    (hsym `$dir,"/process.csv") 0: ("host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd";"localhost,",(string port),",segmentedtickerplant,stp1,,1,0,,,,1,,q");
    wd:.qt.support.watchdog[dir;120];
    r:.qt.qtorq.logshape.plant[dir;port;enlist "executions:([] time:`timestamp$(); sym:`symbol$(); fill_id:())";
        (f;{[accept;id] accept[`executions;(enlist `EURUSD;enlist id)]}[.qtorq.accept_fn];
         {[half;u] `loghandles set enlist[`executions]!enlist {[half;msg] half first exec logname from currlog where tbl=`executions; '"No space left on device"}[half];}[.qt.qtorq.logshape.half];
         / the next batch is the first of the next hour, whose log is named by the second
         {[u] system "sleep 1.1"; .stplg.nextperiod:.z.p+.eodtime.dailyadj; .stplg.nextendUTC:.z.p-1;})];
    .qt.support.stop_pid wd;
    r}

/ The fill ids a plant's logs replay, as a function sent to it.
.qt.qtorq.logshape.replayed:{[u] was:upd; R::(); upd::{[t;x] R::R,x 2}; {-11!x} each exec distinct logname from .stpm.metatable; upd::was; R}

/ stp1 kept the half message, logged every later batch after it, and published the rows it had said were NOT stored.
.qt.qtorq.logshape.test_stp1_cuts_a_half_message_off_its_log_and_takes_the_refused_rows_back:{[t]
    r:.qt.qtorq.logshape.on_a_plant["full";{[send;full;roll]
        a:send "f1"; full[]; b:send "f2"; held:count executions;
        c:send "f3"; .stplg.ts[];
        (a;b;held;c;-11!(-2;first exec logname from currlog where tbl=`executions);.stplg.rowcount`executions)}];
    .qunit.assertEquals[r;(1b;"No space left on device";1;1b;2;2);"refused with the reason, its row not published, and both batches the plant took can be replayed"]};

/ After one cut the plant wrote to the handle it had closed: from the next hourly log on, PeachQ refused every batch.
.qt.qtorq.logshape.test_the_logs_after_a_cut_one_are_written:{[t]
    r:.qt.qtorq.logshape.on_a_plant["rolls";({[replayed;send;full;roll]
        a:send "f1"; full[]; b:send "f2";
        c:{[send;roll;id] roll[]; send id}[send;roll] each ("f3";"f4");
        (a;b;c;loghandles[`executions]=currlog[`executions;`handle];replayed[])}[.qt.qtorq.logshape.replayed])];
    .qunit.assertEquals[r;(1b;"No space left on device";11b;1b;("f1";"f3";"f4"));"each hour's first batch is accepted, and in a log"]};

/ The hour turns while rows wait for the timer: the roll sends those first, so a count from before the batch was no count of what to
/ take back, and the refused batch was published.
.qt.qtorq.logshape.test_a_batch_refused_at_the_roll_is_not_published:{[t]
    r:.qt.qtorq.logshape.on_a_plant["rollfull";{[send;full;roll]
        system "t 60000"; .stplg.ts[];
        a:send each ("f1";"f2";"f3"); full[]; roll[];
        / the new hour's log is on the full disk too
        real:restoreloghandles; restoreloghandles::full;
        b:send "f4"; held:count executions;
        restoreloghandles::real; restoreloghandles[]; d:send "f4"; .stplg.ts[];
        (a;b;held;d;.stplg.rowcount`executions)}];
    .qunit.assertEquals[r;(111b;"No space left on device";0;1b;4);"none of it is left to publish, and sent again it is there once"]};

/ An external recorder sends a plain .u.upd, whose error TorQ swallows: it never sends the rows again, so they go to the
/ subscribers though no log has them, and the plant says how many. Also while the log cannot be cut.
.qt.qtorq.logshape.test_rows_whose_sender_is_not_told_are_published_and_counted:{[t]
    r:.qt.qtorq.logshape.on_a_plant["untold";({[replayed;send;full;roll]
        system "t 60000"; `lines set (); .lg.e:{[a;b] lines,:enlist b;};
        `out set (); .stpps.pub:{[t;x] if[count x; out,:x`fill_id];};
        plain:{[id] .u.upd[`executions;(enlist `EURUSD;enlist id)]};
        real_cut:.qetl.logtail.cut;
        send "f1"; full[]; plain "f2"; full[]; told:send "f3"; .stplg.ts .z.p;
        .qetl.logtail.cut:{[p;n] '"read-only"}; full[]; plain "f4"; plain "f5"; told:(told;10h=type send "f6"); .stplg.ts .z.p;
        .qetl.logtail.cut:real_cut; restoreloghandles[]; again:send each ("f3";"f6"); .stplg.ts .z.p+0D00:02;
        (told;again;out;replayed[];lines where lines like "*in no log*";.qtorq.wholelog.told)}[.qt.qtorq.logshape.replayed])];
    .qunit.assertEquals[r 0 1;(("No space left on device";1b);11b);"a sender that is told"];
    .qunit.assertEquals[r 2;("f1";"f2";"f4";"f5";"f3";"f6");"each at the subscribers once: the told ones only when sent again"];
    .qunit.assertEquals[r 3;("f1";"f3";"f6");"and in the log only what could be written"];
    .qunit.assertEquals[(count r 4;r[4] like\: "1 rows of executions were published*";r[4] like\: "3 rows of executions were published*");(2;10b;01b);"said at once, then not again within a minute, with the whole count"];
    .qunit.assertEquals[r 5;0b;"and no call leaves its word behind"]};

/ A log that could not be cut went on taking batches no replay reads.
.qt.qtorq.logshape.test_a_log_that_cannot_be_cut_takes_no_batch_until_it_can:{[t]
    r:.qt.qtorq.logshape.on_a_plant["uncut";({[replayed;send;full;roll]
        a:send "f1"; real_cut:.qetl.logtail.cut; .qetl.logtail.cut:{[p;n] '"read-only"};
        full[]; b:send "f2"; restoreloghandles[];
        c:send "f3"; .qetl.logtail.cut:real_cut; d:send "f4";
        (a;b;c;d;replayed[];count .qtorq.wholelog.ends)}[.qt.qtorq.logshape.replayed])];
    .qunit.assertEquals[r 0 1 3 4 5;(1b;"No space left on device";1b;("f1";"f4");0);"every batch accepted is replayed"];
    .qunit.assertTrue[r[2] like "no batch is accepted: the log ends in half a message*";"and one it cannot log is refused, saying why"]};

/ Stand-ins for the names of TorQ the same functions use: a plant of one table `t`, whose log and error log are the file `f`.
.qt.qtorq.logshape.stand_ins:{[f]
    `currlog set ([tbl:`t`err] logname:2#f; handle:2#hopen f); `restoreloghandles set {[]};
    `t set ([] a:`long$()); `.qt.qtorq.logshape.full set 0b;
    append:{[f;msg] if[.qt.qtorq.logshape.full; .qt.qtorq.logshape.half f; '"No space"]; currlog[`t;`handle] enlist msg}[f];
    `.stplg.updtab set enlist[`t]!enlist {[x;now] x};
    `.stplg.upd set `defaultbatch`immediate!({[append;t;x;now] t insert x; append (`upd;t;x)}[append];{[append;t;x;now] if[x~`bad; '"type"]; append (`upd;t;x)}[append]);
    `.stplg.zts set `memorybatch`defaultbatch!({[append;now] append (`upd;`t;value flip t); `t set 0#t}[append];{[now]});
    `.stplg.badmsg set {[append;e;t;x] append (`upderr;t;x)}[append];
    `.stplg.openlog set {[multilog;dir;tab;p] ::};
    `.stplg.errorlogname set `err; `.stpps.t set enlist `t;
    `.qt.qtorq.logshape.said set (); `.lg.e set {[ctx;msg] .qt.qtorq.logshape.said,:enlist msg;};}

/ One batch of `n` in each batch mode and to the error log while the disk is full: (its error; the rows left in the table), each.
.qt.qtorq.logshape.refused_each_way:{[n]
    `.qt.qtorq.logshape.full set 1b; e:{[e] e}; x:enlist enlist n;
    .qtorq.wholelog.told:1b; d:.[.stplg.upd`defaultbatch;(`t;x;.z.p);e]; .qtorq.wholelog.told:0b; d_left:count t;
    i:.[.stplg.upd`immediate;(`t;x;.z.p);e]; i_left:count t;
    `t insert x; m:@[.stplg.zts`memorybatch;.z.p;e]; m_left:count t;
    b:.[.stplg.badmsg;("x";`t;x);e];
    `.qt.qtorq.logshape.full set 0b;
    ((d;d_left);(i;i_left);(m;m_left);(b;m_left))}

/ Two batches of a sender that is not told, the second while the log cannot be cut, then two ticks of the plant's timer:
/ (the second's error; the rows left to publish; the lines that count the rows no log has).
.qt.qtorq.logshape.untold_while_uncut:{[]
    real_cut:.qetl.logtail.cut; said:.qt.qtorq.logshape.said; .qetl.logtail.cut:{[p;n] '"read-only"};
    `t set 0#t; send:{[n] .[.stplg.upd`defaultbatch;(`t;enlist enlist n;.z.p);{[e] e}]};
    `.qt.qtorq.logshape.full set 1b; send 1; `.qt.qtorq.logshape.full set 0b; err:send 2;
    .stplg.zts[`defaultbatch] each 2#.z.p;
    lines:.qt.qtorq.logshape.said; .qetl.logtail.cut:real_cut; `.qt.qtorq.logshape.said set said;
    {[nm] nm set 0#get nm} each `.qtorq.wholelog.ends`.qtorq.wholelog.unlogged`.qtorq.wholelog.said`.qtorq.wholelog.said_at;
    (err;t`a;lines where lines like "*in no log*")}

.qt.qtorq.logshape.test_a_failed_append_is_cut_off_and_the_error_kept:{[t]
    had:{[ns;n] $[n in key ns; (1b;get ` sv ns,n); (0b;::)]};
    nss:(6#`.stplg),`.lg`.stpps; names:`upd`zts`badmsg`errorlogname`updtab`openlog`e`t; saved:had'[nss;names];
    dir:.qt.qtorq.logshape.dir "it's here"; system "mkdir -p ",.qetl.job.bounded.state.shell_word dir;
    f:hsym `$dir,"/log"; f set ();
    .qt.qtorq.logshape.stand_ins f;
    r:@[{[f]
        .qtorq.wholelog.install[]; .stplg.openlog[`;`;`t;.z.p];
        a:.qt.qtorq.logshape.refused_each_way 1;
        b:.[.stplg.upd`immediate;(`t;`bad;.z.p);{[e] e}]; known:count .qtorq.wholelog.ends;
        .stplg.zts[`memorybatch] .z.p; `t set 0#t; x:enlist enlist 2;
        .stplg.upd[`defaultbatch][`t;x;.z.p]; .stplg.upd[`immediate][`t;x;.z.p]; .stplg.badmsg["x";`t;x];
        (a;b;known;-11!(-2;f);count .qtorq.wholelog.ends)};f;{[e] e}];
    u:@[.qt.qtorq.logshape.untold_while_uncut;::;{[e] 3#enlist e}];
    {[h] @[hclose;h;::]} each exec distinct handle from currlog;
    ![`.;();0b;`currlog`restoreloghandles`t];
    {[ns;n;was] $[first was; (` sv ns,n) set last was; ![ns;();0b;enlist n]]}'[nss;names;saved];
    .qunit.assertEquals[r 0;(("No space";0);("No space";0);("No space";1);("No space";1));"each mode's error as it was; no row left where the batch goes back to its sender, and kept where the timer tries again"];
    .qunit.assertEquals[r 1 2 3 4;("type";1;4;0);"the four batches logged after them are all a replay reads"];
    .qunit.assertTrue[u[0] like "no batch is accepted*";"a log that cannot be cut takes no batch"];
    .qunit.assertEquals[u 1;1 2;"but the rows of a sender that is not told are published"];
    .qunit.assertEquals[(count u 2;first[u 2] like "2 rows of t were published*");(1;1b);"and counted, once a minute"];
    .qunit.assertEquals[count .qt.qtorq.logshape.said;1;"said once, not for every batch refused"];
    .qunit.assertTrue[first[.qt.qtorq.logshape.said] like "a batch could not be logged and was refused (No space)*";"and why"]};
