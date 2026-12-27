/ test_uqs_day_passed.q - a tickerplant down across its daily roll: TorQ's own stp1, rdb1 and wdb1, and what they hold once it is
/ back on the next day (scripts/processes/uqs_day_passed.q).

.qt.qtorq.dayroll.w:()!()

/ Start a process of the world with more switches; its pid.
.qt.qtorq.dayroll.start:{[nm;more]
    w:.qt.qtorq.dayroll.w; root:first system "pwd"; dir:w`dir;
    spec:`stp1`rdb1`wdb1!((`segmentedtickerplant;"scripts/processes/uqs_fresh_log.q lib/torq/code/processes/segmentedtickerplant.q";"-schemafile ",dir,"/schema.q");
        (`rdb;"lib/torq/code/processes/rdb.q scripts/processes/uqs_day_passed.q";"-.rdb.tpconnsleepintv 1");
        (`wdb;"lib/torq/code/processes/wdb.q scripts/processes/uqs_day_passed.q";"-.wdb.tpconnsleepintv 1"));
    s:spec nm; port:w[`ports] nm; env:`KDBSERVCONFIG`KDBWDB!(root,"/scripts/torqconfig";dir,"/wdbhdb");
    @[system;"rm -f /tmp/kx.",string port;::];
    pid:.qt.support.spawn_torq `proctype`procname`port`dir`load`env`extras!(s 0;nm;port;dir;s 1;env;
        (s 2)," -.servers.CONNECTIONSFROMDISCOVERY 0b -.servers.DISCOVERYREGISTER 0b -.servers.RETRY 0D00:00:01 ",more);
    .qt.support.note_pid[dir;pid];
    .qt.support.await_serving[port;60;string nm;dir,"/",(string nm),".out"];
    pid}

.qt.qtorq.dayroll.ask:{[nm;q] h:hopen (`$":localhost:",(string .qt.qtorq.dayroll.w[`ports] nm),":admin:admin";5000); r:@[h;q;{[e] "failed: ",e}]; hclose h; r}
.qt.qtorq.dayroll.until:{[nm;q;want] t0:.z.p; r:`none; while[(not r~want) and (.z.p-t0)<0D00:00:40; r:@[.qt.qtorq.dayroll.ask[nm;];q;{[e] e}]; if[not r~want; system "sleep 0.2"]]; r}
.qt.qtorq.dayroll.publish:{[ids] .qt.qtorq.dayroll.ask[`stp1;({[ids] .u.upd[`deals;(count[ids]#`EURUSD;ids)]; 1b};ids)]}

/ TorQ's daily roll at `offset` past midnight: a plant started with a whole day of it is on yesterday.
.qt.qtorq.dayroll.yesterday:"-.eodtime.rolltimeoffset 1D00:00:00"

.qt.qtorq.dayroll.run:{[]
    dir:(first system "pwd"),"/build/test-day-passed/",string .z.i; p:.qt.support.free_port[];
    system "mkdir -p ",dir,"/hdb ",dir,"/wdbhdb";
    (hsym `$dir,"/schema.q") 0: enlist "deals:([] time:`timestamp$(); sym:`symbol$(); id:`long$())";
    (hsym `$dir,"/process.csv") 0: enlist["host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd"],
        {[n;t;p] "localhost,",(string p),",",(string t),",",(string n),",,1,0,,,,1,,q"}'[`stp1`rdb1`wdb1;`segmentedtickerplant`rdb`wdb;p+0 1 2];
    `.qt.qtorq.dayroll.w set `dir`ports!(dir;`stp1`rdb1`wdb1!p+0 1 2);
    wd:.qt.support.watchdog[dir;200]; start:.qt.qtorq.dayroll.start; until:.qt.qtorq.dayroll.until; ids:"exec id from deals";
    stp:start[`stp1;.qt.qtorq.dayroll.yesterday]; pids:start[;""] each `rdb1`wdb1;
    .qt.qtorq.dayroll.publish 1 2 3; r:enlist[`old]!enlist (until[`rdb1;ids;1 2 3];until[`wdb1;ids;1 2 3]);
    / back on the same day: TorQ subscribes again, and what each holds stays
    system "kill -9 ",string stp; stp:start[`stp1;.qt.qtorq.dayroll.yesterday];
    n:"exec sum active from .sub.SUBSCRIPTIONS where table=`deals"; until[;n;1i] each `rdb1`wdb1;
    r[`same]:(until[`rdb1;ids;1 2 3];until[`wdb1;ids;1 2 3]);
    / back on the next, with rows logged before anyone has subscribed again
    system "kill -9 ",string stp; stp:start[`stp1;""]; .qt.qtorq.dayroll.publish 4 5;
    until[`rdb1;ids;4 5]; until[`wdb1;ids;4 5]; .qt.qtorq.dayroll.publish enlist 6;
    r[`new]:(until[`rdb1;ids;4 5 6];until[`wdb1;ids;4 5 6]);
    r[`day]:(.qt.qtorq.dayroll.ask[`rdb1;".rdb.rdbpartition"];.qt.qtorq.dayroll.ask[`wdb1;".wdb.currentpartition"];.qt.qtorq.dayroll.ask[`stp1;".eodtime.d"]);
    r[`disk]:{[dir;d] @[{get ` sv x,`deals`id};hsym `$dir,"/wdbhdb/",string d;{[e] e}]}[dir] each (r[`day] 2)-1 0;
    r[`subs]:.qt.qtorq.dayroll.ask[;n] each `rdb1`wdb1;
    .qt.support.stop_pid each pids,stp,wd;
    r}

/ wdb1 filed the new day's rows under the old day, and rdb1 held both days as one.
.qt.qtorq.dayroll.test_a_plant_back_on_a_later_day_begins_it_in_its_subscribers:{[t]
    r:.qt.qtorq.dayroll.run[];
    .qunit.assertEquals[r`old;2#enlist 1 2 3;"both hold the first day"];
    .qunit.assertEquals[r`same;2#enlist 1 2 3;"and still do when the plant is back on it"];
    .qunit.assertEquals[r`new;2#enlist 4 5 6;"the next day: its rows alone, those logged before they subscribed again too, once each"];
    .qunit.assertEquals[r`day;(enlist .z.d;.z.d;.z.d);"on the plant's day"];
    .qunit.assertEquals[r`disk;(1 2 3;`long$());"wdb1 saved what it held of the old day as that day, and none of the new one with it"];
    .qunit.assertEquals[r`subs;1 1i;"one subscription each"]};
