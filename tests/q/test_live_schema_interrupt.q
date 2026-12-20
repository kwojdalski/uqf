/ test_live_schema_interrupt.q - a live schema change interrupted at each of its steps (.qt.qtorq.live_interrupt).
/ .
/ Real processes, as tests/q/test_live_schema.q starts them: stp1, sctp1 and a REAL rdb1 (lib/torq/code/processes/rdb.q with the overlay files
/ loaded before it, as the stack does). A process is killed (kill -9) at a named step of the plant's change - before the marker, after it,
/ after the table is widened, after each subscriber's notice - restarted, and what it holds is compared with what an uninterrupted run holds:
/ the rows every acknowledged publish put there, once each, in the shape plant_tables.q now declares.
/ .
/ A restarted rdb replays the day's log, so the log is what is under test: old-shape messages, the marker, new-shape messages.

.qt.qtorq.live_interrupt.beforeNamespace_load:{[]
    system"l scripts/processes/uqs_replay_pad.q";
    system"l scripts/processes/uqs_live_schema.q"};
.qt.qtorq.live_interrupt.afterNamespace_restore:{[]
    delete replay, schema from `.qtorq;
    ![`.;();0b;enlist `uqf_schema];};

.qt.qtorq.live_interrupt.old_q:("demo_events:([] time:`timestamp$(); sym:`symbol$(); px:`float$())";"demo_other:([] time:`timestamp$(); sym:`symbol$())")
.qt.qtorq.live_interrupt.new_q:("demo_events:([] time:`timestamp$(); sym:`symbol$(); px:`float$(); venue:`symbol$())";"demo_other:([] time:`timestamp$(); sym:`symbol$())")
.qt.qtorq.live_interrupt.plant_load:"lib/torq/code/processes/segmentedtickerplant.q scripts/processes/uqs_replay_pad.q scripts/processes/uqs_live_schema.q"

/ The world: directory, ports, pids, what has been acknowledged. Global because the steps are separate lambdas.
.qt.qtorq.live_interrupt.w:()!()

.qt.qtorq.live_interrupt.env:{[]
    `UQF_EXPERIMENTAL_LIVE_SCHEMA`UQF_LIVE_SCHEMA_USERS`KDBSERVCONFIG`KDBWDB!(enlist "1";"admin";(first system"pwd"),"/scripts/torqconfig";(.qt.qtorq.live_interrupt.w`dir),"/wdbhdb")}

/ Start (or restart) a process of the world; its pid is kept.
.qt.qtorq.live_interrupt.start:{[nm]
    w:.qt.qtorq.live_interrupt.w;
    spec:$[nm=`stp1; (`segmentedtickerplant;.qt.qtorq.live_interrupt.plant_load;"-schemafile ",w[`dir],"/schema.q");
        nm=`sctp1; (`segmentedchainedtickerplant;.qt.qtorq.live_interrupt.plant_load;"-parentproctype segmentedtickerplant");
        nm=`wdb1; (`wdb;"scripts/processes/uqs_replay_pad.q scripts/processes/uqs_live_schema.q lib/torq/code/processes/wdb.q";"");
        (`rdb;"scripts/processes/uqs_replay_pad.q scripts/processes/uqs_live_schema.q lib/torq/code/processes/rdb.q";"")];
    port:w[`ports] nm;
    pid:.qt.support.spawn_torq`proctype`procname`port`dir`extras`env`load!(spec 0;nm;port;w`dir;spec 2;.qt.qtorq.live_interrupt.env[];spec 1);
    `.qt.qtorq.live_interrupt.w set @[.qt.qtorq.live_interrupt.w;`pids;,[;enlist[nm]!enlist pid]];
    .qt.support.wait_listening[port;150]}

.qt.qtorq.live_interrupt.kill:{[nm]
    @[system;"kill -9 ",string (.qt.qtorq.live_interrupt.w[`pids]) nm;::];
    system"sleep 0.3"}

.qt.qtorq.live_interrupt.h:{[nm] hopen `$":localhost:",(string .qt.qtorq.live_interrupt.w[`ports] nm),":admin:admin"}

/ A one-shot call to a process: open, call, close.
.qt.qtorq.live_interrupt.ask:{[nm;q] h:.qt.qtorq.live_interrupt.h nm; r:@[h;q;{(`err;x)}]; @[hclose;h;::]; r}

/ Poll `ask` until it returns `want`, for up to `secs` seconds; the last answer.
.qt.qtorq.live_interrupt.await:{[nm;q;want;secs]
    n:0; r:`; while[(n<4*secs) and not r~want; r:@[.qt.qtorq.live_interrupt.ask[nm];q;{(`err;x)}]; if[not r~want; system"sleep 0.25"]; n+:1]; r}

/ Run f[] with a world of stp1 (+ sctp1) and rdb1 up, then stop everything.
.qt.qtorq.live_interrupt.world:{[chain;f]
    dir:first system"mktemp -d /tmp/live_int.XXXXXX";
    (hsym `$dir,"/schema.q") 0: .qt.qtorq.live_interrupt.old_q;
    p:.qt.support.free_port[];
    ports:`stp1`sctp1`rdb1`wdb1!p+0 1 2 3;
    (hsym `$dir,"/process.csv") 0: ("host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd";
        "localhost,",(string p),",segmentedtickerplant,stp1,,1,0,,,,1,,q";
        "localhost,",(string p+1),",segmentedchainedtickerplant,sctp1,,1,0,,,,1,,q";
        "localhost,",(string p+2),",rdb,rdb1,,1,0,,,,1,,q";
        "localhost,",(string p+3),",wdb,wdb1,,1,0,,,,1,,q");
    system"mkdir -p ",dir,"/hdb ",dir,"/wdbhdb";
    `.qt.qtorq.live_interrupt.w set `dir`ports`pids`acked!(dir;ports;(`symbol$())!`long$();());
    .qt.qtorq.live_interrupt.start`stp1;
    if[chain~1b; .qt.qtorq.live_interrupt.start`sctp1];
    $[`wdb~chain; .qt.qtorq.live_interrupt.start`wdb1; .qt.qtorq.live_interrupt.start`rdb1];
    r:@[f;::;{(`threw;x)}];
    .qt.support.stop_pid each value .qt.qtorq.live_interrupt.w`pids;
    system"rm -rf ",dir;
    if[(`threw)~first r; 'last r];
    r}

/ Publish rows (sym;px) to demo_events - old shape, or (sym;px;venue) new - on stp1; every acknowledged one is remembered as (sym;px;venue).
.qt.qtorq.live_interrupt.pub:{[syms;pxs;venue]
    row:$[null venue; (syms;pxs); (syms;pxs;count[syms]#venue)];
    ok:1b~.qt.qtorq.live_interrupt.ask[`stp1;(.qtorq.accept_fn;`demo_events;row)];
    if[ok; `.qt.qtorq.live_interrupt.w set @[.qt.qtorq.live_interrupt.w;`acked;,[;flip (syms;pxs;count[syms]#venue)]]];
    ok}

/ The rows demo_events should hold: what was acknowledged, as a table in the declared shape.
.qt.qtorq.live_interrupt.expected:{[]
    a:.qt.qtorq.live_interrupt.w`acked;
    `sym xasc flip `sym`px`venue!(a[;0];a[;1];a[;2])}

/ What a process holds, in the same form (venue null where its table has no such column).
.qt.qtorq.live_interrupt.held:{[nm]
    r:.qt.qtorq.live_interrupt.ask[nm;"$[`venue in cols demo_events; select sym,px,venue from demo_events; select sym,px,venue:` from demo_events]"];
    $[98h=type r; `sym xasc update `$string venue from r; r]}

/ The plant's change, with a hook that kills process `victim` at step `pt` (after_notice: after the first notice).
.qt.qtorq.live_interrupt.change:{[victim;pt]
    if[not null victim;
        pid:.qt.qtorq.live_interrupt.w[`pids] victim;
        .qt.qtorq.live_interrupt.ask[`stp1;".qtorq.schema.hook:{[pt;x] if[pt=`",(string pt),"; system\"kill -9 ",(string pid),"\"]}"]];
    (hsym `$(.qt.qtorq.live_interrupt.w`dir),"/schema.q") 0: .qt.qtorq.live_interrupt.new_q;
    .qt.qtorq.live_interrupt.ask[`stp1;(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s")]}

/ rdb1 killed at `pt`, restarted: its replay of the day's log equals the rows acknowledged, once each, in the new shape.
.qt.qtorq.live_interrupt.rdb_at:{[pt]
    .qt.qtorq.live_interrupt.world[0b;{[pt;u]
        .qt.support.wait_listening[.qt.qtorq.live_interrupt.w[`ports]`rdb1;50];
        system"sleep 2";
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        .qt.qtorq.live_interrupt.pub[enlist `c;enlist 3f;`];
        system"sleep 2";
        r:.qt.qtorq.live_interrupt.change[`rdb1;pt];
        / the notice that reached a dead process is reported, not hidden
        .qt.qtorq.live_interrupt.pub[`d`e;4 5f;`v];
        .qt.qtorq.live_interrupt.pub[enlist `f;enlist 6f;`];
        .qt.qtorq.live_interrupt.start`rdb1;
        want:.qt.qtorq.live_interrupt.expected[];
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count want;30];
        (.qt.qtorq.live_interrupt.held`rdb1;want;r)}[pt]]}

.qt.qtorq.live_interrupt.check_rdb:{[pt]
    r:.qt.qtorq.live_interrupt.rdb_at pt;
    .qunit.assertEquals[r 0;r 1;"the restarted rdb holds exactly the acknowledged rows, once, after a kill at ",string pt]};

.qt.qtorq.live_interrupt.test_a_restarted_rdb_equals_the_uninterrupted_run_before_the_marker:{[t] .qt.qtorq.live_interrupt.check_rdb`before_marker};
.qt.qtorq.live_interrupt.test_a_restarted_rdb_equals_the_uninterrupted_run_after_the_marker:{[t] .qt.qtorq.live_interrupt.check_rdb`after_marker};
.qt.qtorq.live_interrupt.test_a_restarted_rdb_equals_the_uninterrupted_run_after_the_table_is_widened:{[t] .qt.qtorq.live_interrupt.check_rdb`after_widen};
.qt.qtorq.live_interrupt.test_a_restarted_rdb_equals_the_uninterrupted_run_right_after_the_notice:{[t] .qt.qtorq.live_interrupt.check_rdb`after_notice};

.qt.qtorq.live_interrupt.test_an_rdb_that_never_died_equals_the_uninterrupted_run:{[t]
    r:.qt.qtorq.live_interrupt.world[0b;{[]
        system"sleep 2";
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        .qt.qtorq.live_interrupt.change[`;`];
        .qt.qtorq.live_interrupt.pub[`d`e;4 5f;`v];
        .qt.qtorq.live_interrupt.pub[enlist `f;enlist 6f;`];
        want:.qt.qtorq.live_interrupt.expected[];
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count want;30];
        live:.qt.qtorq.live_interrupt.held`rdb1;
        .qt.qtorq.live_interrupt.kill`rdb1;
        .qt.qtorq.live_interrupt.start`rdb1;
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count want;30];
        (live;.qt.qtorq.live_interrupt.held`rdb1;want)}];
    .qunit.assertEquals[r 0;r 2;"the live rdb holds the acknowledged rows"];
    .qunit.assertEquals[r 1;r 2;"and so does one restarted after the change, from the log alone"]};

/ --- stp1 killed -------------------------------------------------------------------------------------------

/ The demo_events rows every log of the day holds, as (sym;px;venue), read the way a replay reads them: in order, the marker passed over.
/ A killed and restarted stp1 leaves the logs of both its lives in the day's directory; each message is one publish.
.qt.qtorq.live_interrupt.logged:{[]
    `.qt.qtorq.live_interrupt.msgs set ();
    `uqf_schema set {[t;n;y] ()};
    root:hsym `$(.qt.qtorq.live_interrupt.w`dir),"/tplogs";
    files:asc (raze {[d] ` sv'd,/:key d}each ` sv'root,/:key root) where (string raze {[d] ` sv'd,/:key d}each ` sv'root,/:key root) like "*_demo_events2*";
    {.qetl.tick.replay[x;{[t;x] `.qt.qtorq.live_interrupt.msgs set .qt.qtorq.live_interrupt.msgs,enlist x}]} each files;
    m:.qt.qtorq.live_interrupt.msgs;
    `sym xasc flip `sym`px`venue!(raze m[;1];raze m[;2];raze {$[3<count x;x 3;(count x 1)#`]} each m)}

/ stp1 killed at `pt` of a change and restarted on the declared (new) schema. Every acknowledged row is in the logs of its two lives, once;
/ an rdb started on the restarted plant takes every acknowledged row, in the new shape: the restarted plant replays both lives' logs. (A running rdb's resubscription to a restarted plant is
/ TorQ's .sub.autoreconnect and does not depend on the change; the rdb is restarted here to keep the test about the change.)
.qt.qtorq.live_interrupt.stp_at:{[pt]
    .qt.qtorq.live_interrupt.world[0b;{[pt;u]
        system"sleep 2";
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        .qt.qtorq.live_interrupt.pub[enlist `c;enlist 3f;`];
        system"sleep 2";
        .qt.qtorq.live_interrupt.change[`stp1;pt];
        system"sleep 1";
        .qt.qtorq.live_interrupt.start`stp1;
        .qt.qtorq.live_interrupt.kill`rdb1;
        .qt.qtorq.live_interrupt.start`rdb1;
        system"sleep 3";
        .qt.qtorq.live_interrupt.pub[`g`h;7 8f;`v];
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";5;40];
        (.qt.qtorq.live_interrupt.held`rdb1;.qt.qtorq.live_interrupt.expected[];.qt.qtorq.live_interrupt.logged[])}[pt]]}

.qt.qtorq.live_interrupt.check_stp:{[pt]
    r:.qt.qtorq.live_interrupt.stp_at pt;
    .qunit.assertEquals[r 0;r 1;"an rdb started on the restarted plant holds every acknowledged row once, in the new shape, after a kill at ",string pt];
    .qunit.assertEquals[r 2;r 1;"and so do the logs of both lives"]};

.qt.qtorq.live_interrupt.test_stp1_killed_before_the_marker:{[t] .qt.qtorq.live_interrupt.check_stp`before_marker};
.qt.qtorq.live_interrupt.test_stp1_killed_after_the_marker:{[t] .qt.qtorq.live_interrupt.check_stp`after_marker};
.qt.qtorq.live_interrupt.test_stp1_killed_after_the_table_is_widened_before_any_notice:{[t] .qt.qtorq.live_interrupt.check_stp`after_widen};
.qt.qtorq.live_interrupt.test_stp1_killed_right_after_the_notice:{[t] .qt.qtorq.live_interrupt.check_stp`after_notice};

/ --- a real wdb.q -------------------------------------------------------------------------------------------

/ What the wdb's save directory holds for demo_events: per piece, the columns (.d) and the row count of each column file.
.qt.qtorq.live_interrupt.pieces:{[]
    root:hsym `$(.qt.qtorq.live_interrupt.w`dir),"/wdbhdb";
    ds:raze {[root;p] $[11h=type key d:` sv root,p,`demo_events; enlist d; ()]}[root] each key root;
    {[d] (get ` sv d,`.d; {[d;c] count get ` sv d,c}[d] each get ` sv d,`.d)} each ds}

/ wdb.q starts the day with an EMPTY splay of every table, and a wider upsert onto an old-shape splay fails: with the change the saved piece
/ is widened first, empty or holding rows, and the wdb carries on saving.
.qt.qtorq.live_interrupt.test_a_real_wdb_widens_the_pieces_it_has_saved:{[t]
    r:.qt.qtorq.live_interrupt.world[`wdb;{[u]
        system"sleep 2";
        before:.qt.qtorq.live_interrupt.pieces[];
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        system"sleep 3";
        .qt.qtorq.live_interrupt.ask[`wdb1;".wdb.savetables[.wdb.savedir;.wdb.getpartition[];1b;`demo_events]"];
        saved:.qt.qtorq.live_interrupt.pieces[];
        .qt.qtorq.live_interrupt.change[`;`];
        .qt.qtorq.live_interrupt.await[`stp1;"count select from .qtorq.schema.notices where state in `acked`failed";1;20];
        widened:.qt.qtorq.live_interrupt.pieces[];
        .qt.qtorq.live_interrupt.pub[enlist `c;enlist 3f;`v];
        system"sleep 3";
        .qt.qtorq.live_interrupt.ask[`wdb1;".wdb.savetables[.wdb.savedir;.wdb.getpartition[];1b;`demo_events]"];
        (before;saved;widened;.qt.qtorq.live_interrupt.pieces[];.qt.qtorq.live_interrupt.ask[`stp1;"exec state from .qtorq.schema.notices"])}];
    .qunit.assertEquals[first first r 0;`time`sym`px;"the day starts with an empty splay of the old shape"];
    .qunit.assertEquals[(last first r 1);2 2 2;"two saved rows"];
    .qunit.assertEquals[(first first r 2;last first r 2);(`time`sym`px`venue;2 2 2 2);"widened: every column has the saved rows, the new one typed nulls"];
    .qunit.assertEquals[(first first r 3;last first r 3);(`time`sym`px`venue;3 3 3 3);"and the next save appended the new row to the wider piece"];
    .qunit.assertEquals[r 4;enlist `acked;"the wdb answered its notice"]};
