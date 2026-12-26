/ test_uqs_rolls.q - what a tickerplant counts at a roll, and how it rolls over periods a suspended host slept through
/ (scripts/processes/uqs_rolls.q), on TorQ's own stp1.

system "l scripts/processes/uqs_rolls.q";

.qt.qtorq.rolls.dir:{[nm] (first system "pwd"),"/build/test-rolls/",(string .z.i),"/",nm}

/ What `f` answers on a new stp1 with one table, started with `extras`.
.qt.qtorq.rolls.on_a_plant:{[nm;extras;f]
    port:.qt.support.free_port[]; dir:.qt.qtorq.rolls.dir nm;
    system "mkdir -p ",dir,"/hdb";
    (hsym `$dir,"/process.csv") 0: ("host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd";"localhost,",(string port),",segmentedtickerplant,stp1,,1,0,,,,1,,q");
    (hsym `$dir,"/schema.q") 0: enlist "executions:([] time:`timestamp$(); sym:`symbol$(); fill_id:())";
    wd:.qt.support.watchdog[dir;120];
    pid:.qt.support.spawn_torq `proctype`procname`port`dir`extras`load!(`segmentedtickerplant;`stp1;port;dir;"-schemafile ",dir,"/schema.q ",extras;
        "scripts/processes/uqs_fresh_log.q src/etl/core/log_tail.q scripts/processes/uqs_whole_log.q scripts/processes/uqs_rolls.q lib/torq/code/processes/segmentedtickerplant.q");
    .qt.support.note_pid[dir;pid];
    .qt.support.await_serving[port;60;"stp1";dir,"/stp1.out"];
    h:hopen (`$":localhost:",(string port);5000);
    / its timer out of the way: a roll is what is looked at
    h "system \"t 600000\"; .stplg.ts[.z.p]; msgs:(); .stpps.endp:{[c;n;d] msgs,:enlist (`period;n-c)}; .stpps.end:{[d;x] msgs,:enlist (`day;d)};";
    r:@[h;f;{[e] "failed: ",e}];
    hclose h; .qt.support.stop_pid pid; .qt.support.stop_pid wd;
    r}

/ Three batches wait for the timer when a roll comes. (messages counted in the open log; messages it holds) after it and one more batch,
/ and the rows published by then.
.qt.qtorq.rolls.waiting:{[roll]
    out::(); .stpps.pub:{[t;x] if[count x; out,:x`fill_id];};
    send:{[id] .u.upd[`executions;(enlist `EURUSD;enlist id)]};
    send each ("f1";"f2";"f3");
    / the next log is named by its second
    system "sleep 1.1"; roll[]; send "f4"; .stplg.ts .z.p;
    open:first exec logname from currlog where tbl=`executions;
    (.stplg.msgcount`executions;first -11!(-2;open);out;sum {first -11!(-2;x)} each exec distinct logname from .stpm.metatable where `executions in/: tbls)}

.qt.qtorq.rolls.by_kind:`hour`chained_hour`day!({[] .stplg.nextperiod:.z.p-1; .stplg.nextendUTC:.z.p-1; .stpps.zts.def[]};
    {[] .sctp.loggingmode:`create; .stplg.endofperiod[.stplg.currperiod;.stplg.nextperiod;.stplg.endofdaydata[],enlist[`p]!enlist .z.p]};
    {[] .eodtime.d-:1; .eodtime.nextroll:.z.p-1; .stplg.nextendUTC:.z.p-1; .stplg.checkends .z.p})

/ The waiting batch's count was added to the next log's: a restarted rdb1 and wdb1 got that many messages twice.
.qt.qtorq.rolls.test_a_roll_counts_what_it_publishes_in_the_log_that_holds_it:{[t]
    got:{[mode] {[mode;kind] .qt.qtorq.rolls.on_a_plant[(string mode),string kind;"-.stplg.batchmode ",string mode;(.qt.qtorq.rolls.waiting;.qt.qtorq.rolls.by_kind kind)]}[mode] each `hour`chained_hour`day} each `defaultbatch`immediate`memorybatch;
    want:(1;1;("f1";"f2";"f3";"f4"));
    .qunit.assertEquals[got[;;0 1 2];3 3#enlist want;"counted as the open log holds, and published once, in every batching mode at every roll"];
    / a day roll starts a list of its own; memorybatch logs what waits as one message
    .qunit.assertEquals[got[;0 1;3];(4 4;4 4;2 2);"no batch is published that no log has"]};

/ (the periods and days rolled; the timer; whether the plant's next ends are ahead; its day against today's; a batch is taken)
.qt.qtorq.rolls.slept:{[hours;days]
    system "sleep 1.1"; now:.z.p;
    .stplg.currperiod:(0D01 xbar now)-0D01*hours; .stplg.nextperiod:.stplg.currperiod+0D01;
    if[days>0; .eodtime.d-:days; .eodtime.nextroll:now-0D01];
    .stplg.nextendUTC:now-1;
    .stpps.zts.def[];
    .u.upd[`executions;(enlist `EURUSD;enlist "f1")]; .stplg.ts .z.p;
    (msgs;system "t";(.stplg.nextperiod>.z.p) and .eodtime.nextroll>.z.p;.eodtime.d-.z.d;.stplg.rowcount`executions;first -11!(-2;first exec logname from currlog where tbl=`executions))}

/ "next period is in the past" switched the timer off, for good: rows accepted and logged, none delivered.
.qt.qtorq.rolls.test_a_plant_whose_host_was_suspended_goes_on:{[t]
    d:.z.d; hour:enlist (`period;0D01);
    got:.qt.qtorq.rolls.on_a_plant["slept";"";(.qt.qtorq.rolls.slept;3;0)];
    .qunit.assertEquals[got;(hour;600000i;1b;0i;1;1);"three hours: one roll, into this hour"];
    got:.qt.qtorq.rolls.on_a_plant["overnight";"";(.qt.qtorq.rolls.slept;9;1)];
    .qunit.assertEquals[got;(hour,enlist (`day;d-1);600000i;1b;0i;1;1);"over a midnight: the period, then that day"];
    got:.qt.qtorq.rolls.on_a_plant["weekend";"";(.qt.qtorq.rolls.slept;60;3)];
    .qunit.assertEquals[got;(hour,(`day;) each d-3 2 1;600000i;1b;0i;1;1);"over a weekend: every day has its end of day, in order"]};

/ The same over stand-ins, in this process: which of TorQ's functions a tick calls, in order, with the plant `days` behind.
.qt.qtorq.rolls.called:{[days]
    nss:`.stplg`.eodtime`.proc`.lg; was:{@[get;x;::]} each nss;
    `.qt.qtorq.rolls.seen set (); saw:{[x] .qt.qtorq.rolls.seen,:x;};
    now:2026.12.02D10:30;
    `.lg set enlist[`w]!enlist {[a;b]}; `.proc set enlist[`cp]!enlist {[] .z.p};
    `.eodtime set `d`dailyadj`nextroll`getday!(2026.12.02-days;0D;$[days>0;now-0D01;now+0D13];{[p] `date$p});
    `.stplg set `nextendUTC`nextperiod`currperiod`multilogperiod`ts`endofdaydata`checkends`stpeoperiod`endofperiod`endofday!
        (now-1;now-0D02;now-0D03;0D01;{[s;x] s `flush}[saw];{[] enlist[`proctype]!enlist `stp};{[s;x] s `torq}[saw];{[s;a;b;c;d] s `period}[saw];{[s;a;b;c] s `chained}[saw];{[s;a;b] s `day; .eodtime.d+:1}[saw]);
    .qtorq.rolls.install[]; .stplg.checkends now; .stplg.endofperiod[now;now;()!()];
    r:(.qt.qtorq.rolls.seen;.stplg.nextperiod;.eodtime.d); .stplg.nextendUTC:now+1; .stplg.checkends now;
    more:(count .qt.qtorq.rolls.seen)-count r 0;
    {[ns;v] $[v~(::); ![`.;();0b;enlist `$1_string ns]; ns set v]}'[nss;was];
    r,more}

.qt.qtorq.rolls.test_a_tick_hands_one_roll_to_torq_and_does_the_rest_itself:{[t]
    .qunit.assertEquals[.qt.qtorq.rolls.called 0;(`torq`flush`chained;2026.12.02D10:00;2026.12.02;0);"hours late: TorQ rolls, into this hour; and before the roll time nothing is called"];
    .qunit.assertEquals[.qt.qtorq.rolls.called 2;(`flush`period`flush`day`flush`day`flush`chained;2026.12.02D10:00;2026.12.02;0);"days late: the period, then each day, the waiting rows counted before each"]};
