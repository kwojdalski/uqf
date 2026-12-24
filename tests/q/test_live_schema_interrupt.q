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
.qt.qtorq.live_interrupt.plant_load:"lib/torq/code/processes/segmentedtickerplant.q src/etl/plant_registry.q src/etl/plant_tables.q scripts/processes/uqs_replay_pad.q scripts/processes/uqs_live_schema.q"

/ The world: directory, ports, pids, what has been acknowledged. Global because the steps are separate lambdas.
.qt.qtorq.live_interrupt.w:()!()

/ Extra switches for stp1 (a logging mode), set by a test before it builds the world.
.qt.qtorq.live_interrupt.stpx:""
.qt.qtorq.live_interrupt.sctpx:""
.qt.qtorq.live_interrupt.rdbx:""
.qt.qtorq.live_interrupt.rdbplain:0b
.qt.qtorq.live_interrupt.wdbx:""

.qt.qtorq.live_interrupt.env:{[]
    `UQF_EXPERIMENTAL_LIVE_SCHEMA`UQF_LIVE_SCHEMA_USERS`KDBSERVCONFIG`KDBWDB!(enlist "1";"admin";(first system"pwd"),"/scripts/torqconfig";(.qt.qtorq.live_interrupt.w`dir),"/wdbhdb")}

/ Start (or restart) a process of the world; its pid is kept.
.qt.qtorq.live_interrupt.start:{[nm]
    w:.qt.qtorq.live_interrupt.w;
    spec:$[nm=`stp1; (`segmentedtickerplant;"scripts/processes/uqs_fresh_log.q ",.qt.qtorq.live_interrupt.plant_load;"-schemafile ",w[`dir],"/schema.q ",w`stpx);
        nm=`sctp1; (`segmentedchainedtickerplant;.qt.qtorq.live_interrupt.plant_load;"-parentproctype segmentedtickerplant ",(w`sctpx)," -.sctp.tpconnsleep 1 -.servers.CONNECTIONSFROMDISCOVERY 0b -.servers.DISCOVERYREGISTER 0b");
        nm=`rdb1; (`rdb;$[w`rdbplain;"lib/torq/code/processes/rdb.q";"scripts/processes/uqs_replay_pad.q scripts/processes/uqs_live_schema.q lib/torq/code/processes/rdb.q"];ssr[w`rdbx;"%DIR%";w`dir]," -.rdb.tpconnsleepintv 1 -.servers.CONNECTIONSFROMDISCOVERY 0b -.servers.DISCOVERYREGISTER 0b");
        nm=`wdb1; (`wdb;"scripts/processes/uqs_replay_pad.q scripts/processes/uqs_live_schema.q lib/torq/code/processes/wdb.q";ssr[w`wdbx;"%DIR%";w`dir]," -.servers.CONNECTIONSFROMDISCOVERY 0b -.servers.DISCOVERYREGISTER 0b");
        (`rdb;"scripts/processes/uqs_replay_pad.q scripts/processes/uqs_live_schema.q lib/torq/code/processes/rdb.q";"")];
    port:w[`ports] nm;
    / a process killed from inside the plant (the change's hook) leaves its unix socket, and the pinned PeachQ then refuses to listen on that port: it is
    / this world's own port, whose last holder is gone before a restart
    @[system;"rm -f /tmp/kx.",string port;::];
    pid:.qt.support.spawn_torq`proctype`procname`port`dir`extras`env`load!(spec 0;nm;port;w`dir;spec 2;.qt.qtorq.live_interrupt.env[];spec 1);
    .qt.support.note_pid[w`dir;pid];
    `.qt.qtorq.live_interrupt.w set @[.qt.qtorq.live_interrupt.w;`pids;,[;enlist[nm]!enlist pid]];
    / only once it really serves (a restarted rdb replays the day's log first): a deadline and the tail of its output, never a wait for ever
    if[not (nm=`rdb1) and w`rdbplain; .qt.support.await_serving[port;120;string nm;(w`dir),"/",(string nm),".out"]]}

.qt.qtorq.live_interrupt.kill:{[nm]
    @[system;"kill -9 ",string (.qt.qtorq.live_interrupt.w[`pids]) nm;::];
    @[system;"rm -f /tmp/kx.",string (.qt.qtorq.live_interrupt.w[`ports]) nm;::];
    system"sleep 0.3"}

.qt.qtorq.live_interrupt.h:{[nm]
    / a process that was killed and restarted on its port can refuse the first connect (PeachQ: 'Protocol error', or a stale socket): try again a few times
    a:`$":localhost:",(string .qt.qtorq.live_interrupt.w[`ports] nm),":admin:admin";
    n:0; h:0Ni;
    while[(null h) and n<4; h:@[{hopen (x;30000)};a;{0Ni}]; if[null h; system"sleep 0.5"]; n+:1];
    if[null h; h:hopen (a;30000)];
    h}

/ A one-shot call to a process: open, call, close.
.qt.qtorq.live_interrupt.ask:{[nm;q] h:.qt.qtorq.live_interrupt.h nm; r:@[h;q;{(`err;x)}]; @[hclose;h;::]; r}

/ Poll `ask` until it returns `want`, for up to `secs` seconds; the last answer.
.qt.qtorq.live_interrupt.await:{[nm;q;want;secs]
    t0:.z.p; r:`;
    while[((.z.p-t0)<secs*1000000000) and not r~want; r:@[.qt.qtorq.live_interrupt.ask[nm];q;{(`err;x)}]; if[not r~want; system"sleep 0.25"]];
    r}

/ The switches of one run never leak into the next, whatever it threw.
.qt.qtorq.live_interrupt.reset_switches:{[]
    `.qt.qtorq.live_interrupt.stpx`.qt.qtorq.live_interrupt.sctpx`.qt.qtorq.live_interrupt.rdbx`.qt.qtorq.live_interrupt.wdbx set\:"";
    `.qt.qtorq.live_interrupt.rdbplain set 0b;}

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
    `.qt.qtorq.live_interrupt.w set `dir`ports`pids`acked`stpx`sctpx`rdbx`rdbplain`wdbx!(dir;ports;(`symbol$())!`long$();();.qt.qtorq.live_interrupt.stpx;.qt.qtorq.live_interrupt.sctpx;.qt.qtorq.live_interrupt.rdbx;.qt.qtorq.live_interrupt.rdbplain;.qt.qtorq.live_interrupt.wdbx);
    wd:.qt.support.watchdog[dir;420];
    r:@[{[chain;f;u]
            .qt.qtorq.live_interrupt.start`stp1;
            if[chain~1b; .qt.qtorq.live_interrupt.start`sctp1];
            $[`wdb~chain; .qt.qtorq.live_interrupt.start`wdb1; .qt.qtorq.live_interrupt.start`rdb1];
            f[::]}[chain;f];::;{(`threw;x)}];
    .qt.support.stop_pid wd;
    .qt.support.stop_pid each value .qt.qtorq.live_interrupt.w`pids;
    system"rm -rf ",dir;
    .qt.qtorq.live_interrupt.reset_switches[];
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
    everyfile:raze {[d] ` sv'd,/:key d}each ` sv'root,/:key root;
    files:asc everyfile where not ((string everyfile) like "*stpmeta*") | (string everyfile) like "*errorlog*";
    {.qetl.tick.replay[x;{[t;x] if[t=`demo_events; `.qt.qtorq.live_interrupt.msgs set .qt.qtorq.live_interrupt.msgs,enlist x]}]} each files;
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

/ --- stp1's logging modes (#3675) ---------------------------------------------------------------------------------------

/ The change in each logging mode: the marker lands in the log the table's rows go to, and an rdb restarted afterwards - which replays the
/ day's log and nothing else - equals the rows acknowledged, once each, in the new shape.
.qt.qtorq.live_interrupt.mode_run:{[x]
    `.qt.qtorq.live_interrupt.stpx set x;
    r:.qt.qtorq.live_interrupt.world[0b;{[u]
        system"sleep 2";
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        .qt.qtorq.live_interrupt.pub[enlist `c;enlist 3f;`];
        system"sleep 2";
        .qt.qtorq.live_interrupt.change[`;`];
        .qt.qtorq.live_interrupt.pub[`d`e;4 5f;`v];
        .qt.qtorq.live_interrupt.pub[enlist `f;enlist 6f;`];
        want:.qt.qtorq.live_interrupt.expected[];
        live:.qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count want;30];
        .qt.qtorq.live_interrupt.kill`rdb1;
        .qt.qtorq.live_interrupt.start`rdb1;
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count want;30];
        (live;.qt.qtorq.live_interrupt.held`rdb1;want;.qt.qtorq.live_interrupt.logged[];.qt.qtorq.live_interrupt.ask[`stp1;".stplg.multilog"])}];
    `.qt.qtorq.live_interrupt.stpx set "";
    r}

.qt.qtorq.live_interrupt.check_mode:{[x;what]
    r:.qt.qtorq.live_interrupt.mode_run x;
    .qunit.assertEquals[r 4;`$what;"the plant really ran in that logging mode"];
    .qunit.assertEquals[r 0;count r 2;"live: every acknowledged row reached the rdb in ",what];
    .qunit.assertEquals[r 1;r 2;"a restarted rdb replays the log to exactly the live rows in ",what];
    .qunit.assertEquals[r 3;r 2;"and the table's log holds every row once"]};

.qt.qtorq.live_interrupt.test_logging_mode_tabular:{[t] .qt.qtorq.live_interrupt.check_mode["-.stplg.multilog tabular";"tabular"]};
.qt.qtorq.live_interrupt.test_logging_mode_singular:{[t] .qt.qtorq.live_interrupt.check_mode["-.stplg.multilog singular";"singular"]};
.qt.qtorq.live_interrupt.test_logging_mode_periodic:{[t] .qt.qtorq.live_interrupt.check_mode["-.stplg.multilog periodic";"periodic"]};
.qt.qtorq.live_interrupt.test_logging_mode_custom_mixing_modes:{[t]
    d:first system"mktemp -d /tmp/live_csv.XXXXXX";
    f:d,"/stpcustom.csv";
    (hsym `$f) 0: ("table,mode";"demo_events,tabular";"demo_other,periodic";"kafka_message,tabperiod");
    .qt.qtorq.live_interrupt.check_mode["-.stplg.multilog custom -.stplg.customcsv :",f;"custom"];
    system"rm -rf ",d};

/ --- sctp1's logging modes (#3675): an rdb that subscribes to the chained plant ---------------------------------------------

.qt.qtorq.live_interrupt.sctp_run:{[mode]
    `.qt.qtorq.live_interrupt.sctpx set "-.sctp.loggingmode ",mode;
    `.qt.qtorq.live_interrupt.rdbx set "-.rdb.tickerplanttypes segmentedchainedtickerplant";
    r:.qt.qtorq.live_interrupt.world[1b;{[u]
        system"sleep 3";
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        .qt.qtorq.live_interrupt.pub[enlist `c;enlist 3f;`];
        system"sleep 3";
        .qt.qtorq.live_interrupt.change[`;`];
        .qt.qtorq.live_interrupt.pub[`d`e;4 5f;`v];
        .qt.qtorq.live_interrupt.pub[enlist `f;enlist 6f;`];
        want:.qt.qtorq.live_interrupt.expected[];
        live:.qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count want;30];
        cols_live:.qt.qtorq.live_interrupt.ask[`rdb1;"cols demo_events"];
        .qt.qtorq.live_interrupt.kill`rdb1;
        .qt.qtorq.live_interrupt.start`rdb1;
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count want;30];
        (live;.qt.qtorq.live_interrupt.held`rdb1;want;cols_live)}];
    `.qt.qtorq.live_interrupt.sctpx set "";
    `.qt.qtorq.live_interrupt.rdbx set "";
    r}

.qt.qtorq.live_interrupt.check_sctp:{[mode]
    r:.qt.qtorq.live_interrupt.sctp_run mode;
    .qunit.assertEquals[r 0;count r 2;"live: every acknowledged row reached an rdb behind sctp1 (loggingmode ",mode,")"];
    .qunit.assertEquals[r 3;`time`sym`px`venue;"in the new shape"];
    r}

.qt.qtorq.live_interrupt.test_sctp1_logging_create:{[t]
    r:.qt.qtorq.live_interrupt.check_sctp"create";
    .qunit.assertEquals[r 1;r 2;"sctp1 writes the marker into its own log: a restarted rdb replays it to exactly the live rows"]};
.qt.qtorq.live_interrupt.test_sctp1_logging_parent:{[t]
    r:.qt.qtorq.live_interrupt.check_sctp"parent";
    .qunit.assertEquals[r 1;r 2;"sctp1 hands the plant's logs on: a restarted rdb replays them to exactly the live rows"]};
.qt.qtorq.live_interrupt.test_sctp1_logging_none:{[t]
    r:.qt.qtorq.live_interrupt.check_sctp"none";
    .qunit.assertEquals[count r 1;0;"sctp1 keeps no log: a restarted rdb behind it has nothing to replay (as without a change)"]};

/ --- randomized: a random run of old- and new-shape publishes on two tables, one change at a random point ----------------------------------

/ Publish one symbol to demo_other (a table the change does not touch); acknowledged ones are remembered.
.qt.qtorq.live_interrupt.pub_other:{[sy]
    ok:1b~.qt.qtorq.live_interrupt.ask[`stp1;(.qtorq.accept_fn;`demo_other;enlist enlist sy)];
    if[ok; `.qt.qtorq.live_interrupt.w set @[.qt.qtorq.live_interrupt.w;`other;,[;sy]]];
    ok}

/ What each table should hold after a run with seed `seed`, as the live rdb holds it and as one restarted from the log does.
.qt.qtorq.live_interrupt.random_run:{[seed]
    system"S ",string seed;
    .qt.qtorq.live_interrupt.world[0b;{[u]
        `.qt.qtorq.live_interrupt.w set @[.qt.qtorq.live_interrupt.w;`other;`symbol$()];
        system"sleep 3";
        k:3+first 1?10; changed:0b; i:0;
        while[i<20;
            if[(i=k) and not changed; .qt.qtorq.live_interrupt.change[`;`]; changed:1b];
            sy:`$"s",string i;
            $[0.7>first 1?1f;
                .qt.qtorq.live_interrupt.pub[enlist sy;enlist `float$i;$[changed and 0.5>first 1?1f;`v;`]];
                .qt.qtorq.live_interrupt.pub_other sy];
            if[0.3>first 1?1f; system"sleep 0.3"];
            i+:1];
        wantE:.qt.qtorq.live_interrupt.expected[];
        wantO:asc .qt.qtorq.live_interrupt.w`other;
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count wantE;30];
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_other";count wantO;30];
        liveE:.qt.qtorq.live_interrupt.held`rdb1;
        liveO:asc .qt.qtorq.live_interrupt.ask[`rdb1;"exec sym from demo_other"];
        .qt.qtorq.live_interrupt.kill`rdb1;
        .qt.qtorq.live_interrupt.start`rdb1;
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count wantE;30];
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_other";count wantO;30];
        (wantE;liveE;.qt.qtorq.live_interrupt.held`rdb1;wantO;liveO;asc .qt.qtorq.live_interrupt.ask[`rdb1;"exec sym from demo_other"])}]}

.qt.qtorq.live_interrupt.check_random:{[seed]
    r:.qt.qtorq.live_interrupt.random_run seed;
    .qunit.assertEquals[r 1;r 0;"seed ",(string seed),": the live rdb holds the acknowledged demo_events rows"];
    .qunit.assertEquals[r 2;r 0;"seed ",(string seed),": and a restarted one replays the same demo_events rows"];
    .qunit.assertEquals[r 4;r 3;"seed ",(string seed),": the untouched table is unchanged live"];
    .qunit.assertEquals[r 5;r 3;"seed ",(string seed),": and after a restart"]};

.qt.qtorq.live_interrupt.test_random_publishes_and_one_change_seed_7:{[t] .qt.qtorq.live_interrupt.check_random 7};
.qt.qtorq.live_interrupt.test_random_publishes_and_one_change_seed_21:{[t] .qt.qtorq.live_interrupt.check_random 21};
.qt.qtorq.live_interrupt.test_random_publishes_and_one_change_seed_99:{[t] .qt.qtorq.live_interrupt.check_random 99};

/ --- sctp1 killed at a step of the change, with an rdb behind it (loggingmode parent: the plant's own logs are replayed through it) --------

.qt.qtorq.live_interrupt.sctp_kill_at:{[pt]
    `.qt.qtorq.live_interrupt.sctpx set "-.sctp.loggingmode parent";
    `.qt.qtorq.live_interrupt.rdbx set "-.rdb.tickerplanttypes segmentedchainedtickerplant";
    r:.qt.qtorq.live_interrupt.world[1b;{[pt;u]
        system"sleep 3";
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        system"sleep 3";
        .qt.qtorq.live_interrupt.change[`sctp1;pt];
        system"sleep 1";
        .qt.qtorq.live_interrupt.start`sctp1;
        .qt.qtorq.live_interrupt.kill`rdb1;
        .qt.qtorq.live_interrupt.start`rdb1;
        system"sleep 3";
        .qt.qtorq.live_interrupt.pub[`g`h;7 8f;`v];
        want:.qt.qtorq.live_interrupt.expected[];
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";count want;40];
        (.qt.qtorq.live_interrupt.held`rdb1;want;.qt.qtorq.live_interrupt.ask[`rdb1;"cols demo_events"])}[pt]];
    `.qt.qtorq.live_interrupt.sctpx set "";
    `.qt.qtorq.live_interrupt.rdbx set "";
    r}

.qt.qtorq.live_interrupt.check_sctp_kill:{[pt]
    r:.qt.qtorq.live_interrupt.sctp_kill_at pt;
    .qunit.assertEquals[r 2;`time`sym`px`venue;"the rdb behind a restarted sctp1 has the new shape after a kill at ",string pt];
    .qunit.assertEquals[r 0;r 1;"and every acknowledged row once"]};

.qt.qtorq.live_interrupt.test_sctp1_killed_before_the_marker:{[t] .qt.qtorq.live_interrupt.check_sctp_kill`before_marker};
.qt.qtorq.live_interrupt.test_sctp1_killed_right_after_its_notice:{[t] .qt.qtorq.live_interrupt.check_sctp_kill`after_notice};

/ --- the plant's day roll (#3676) ----------------------------------------------------------------------------------------

/ Make the plant's day roll fall due in `secs` seconds; it runs at the first publish or timer after that, as in production.
.qt.qtorq.live_interrupt.roll_in:{[secs]
    .qt.qtorq.live_interrupt.ask[`stp1;".eodtime.nextroll:.z.p+",(string secs),"*1000000000; .stplg.getnextendUTC[]"]}

/ A real roll: the change lasts until it. The record and the status clear, the wrappers go, the table keeps the column, an old-shape publisher is
/ refused again, and the rdb takes rows in the new shape on the new day.
.qt.qtorq.live_interrupt.test_a_real_day_roll_resets_the_change_and_the_new_day_runs_in_the_new_shape:{[t]
    `.qt.qtorq.live_interrupt.rdbx set "-.rdb.hdbdir :%DIR%/hdb";
    r:.qt.qtorq.live_interrupt.world[0b;{[u]
        system"sleep 3";
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        .qt.qtorq.live_interrupt.change[`;`];
        during:.qt.qtorq.live_interrupt.ask[`stp1;"(count .qtorq.schema.changes;count .qtorq.schema.base;count .qtorq.schema.status[])"];
        .qt.qtorq.live_interrupt.roll_in 2;
        system"sleep 3";
        .qt.qtorq.live_interrupt.ask[`stp1;(.qtorq.accept_fn;`demo_other;enlist enlist `tick)];
        system"sleep 2";
        after:.qt.qtorq.live_interrupt.ask[`stp1;"(count .qtorq.schema.changes;count .qtorq.schema.base;count .qtorq.schema.status[];count .qtorq.schema.orig;cols demo_events)"];
        old:.qt.qtorq.live_interrupt.ask[`stp1;(.qtorq.accept_fn;`demo_events;(enlist `z;enlist 9f))];
        .qt.qtorq.live_interrupt.pub[enlist `n;enlist 5f;`v];
        system"sleep 3";
        (during;after;old;.qt.qtorq.live_interrupt.ask[`rdb1;"(cols demo_events;exec sym from demo_events)"])}];
    `.qt.qtorq.live_interrupt.rdbx set "";
    .qunit.assertEquals[r 0;1 1 1;"during the day the change is on record"];
    .qunit.assertEquals[r 1;(0;0;0;0;`time`sym`px`venue);"after the roll: record, base, status and wrappers are gone; the table keeps the column"];
    .qunit.assertTrue[10h=type r 2;"an old-shape publisher is refused again on the new day"];
    .qunit.assertEquals[(first r 3;`n in last r 3);(`time`sym`px`venue;1b);"the rdb is in the new shape and takes a new-shape row on the new day"]};

/ A change called while the roll is DUE (the clock has passed it, the first publish has not run it) is refused, atomically, and changes nothing.
.qt.qtorq.live_interrupt.test_a_change_while_the_day_roll_is_due_is_refused_atomically:{[t]
    r:.qt.qtorq.live_interrupt.world[0b;{[u]
        system"sleep 3";
        .qt.qtorq.live_interrupt.roll_in -1;
        refused:.qt.qtorq.live_interrupt.change[`;`];
        (refused;.qt.qtorq.live_interrupt.ask[`stp1;"cols demo_events"])}];
    .qunit.assertTrue[(last r 0) like "*the plant's day roll is due*";"refused"];
    .qunit.assertEquals[r 1;`time`sym`px;"nothing changed"]};

/ --- what was left untested ---------------------------------------------------------------------------------------------

/ A subscriber without the overlay (a plain rdb.q, as the stack runs it when the switch is off): with the default.q fallback it reads past the
/ marker, so a restart replay no longer dies on the undefined name 'uqf_schema; what it cannot take is a WIDER message, which fails its replay
/ ('length) as an unpadded insert always did - and TorQ's replay error stops that rdb's start. The preview says so ("will fail a restart replay").
.qt.qtorq.live_interrupt.test_a_plain_subscriber_reads_past_the_marker_but_cannot_take_wider_rows:{[t]
    `.qt.qtorq.live_interrupt.rdbplain set 1b;
    r:.qt.qtorq.live_interrupt.world[0b;{[u]
        / polls with deadlines, not fixed sleeps: under a loaded push hook the plain rdb takes longer to subscribe and to answer
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";0;120];
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";2;120];
        .qt.qtorq.live_interrupt.change[`;`];
        .qt.qtorq.live_interrupt.pub[enlist `c;enlist 3f;`v];
        .qt.qtorq.live_interrupt.await[`rdb1;"count demo_events";3;120];
        live:.qt.qtorq.live_interrupt.ask[`rdb1;"cols demo_events"];
        .qt.qtorq.live_interrupt.kill`rdb1;
        .qt.qtorq.live_interrupt.start`rdb1;
        out:hsym `$(.qt.qtorq.live_interrupt.w`dir),"/rdb1.out";
        lines:(); n:0;
        while[(n<480) and not any lines like "*could not replay the log file*"; system"sleep 0.25"; lines:@[read0;out;{()}]; n+:1];
        (live;lines)}];
    `.qt.qtorq.live_interrupt.rdbplain set 0b;
    .qunit.assertEquals[r 0;`time`sym`px;"live: it was sent the old shape and kept it"];
    .qunit.assertTrue[any (r 1) like "*could not replay the log file: length*";"its restart replay fails on the wider message"];
    .qunit.assertFalse[any (r 1) like "*uqf_schema*";"and not on the marker's name: the fallback read past it"]};

/ A real wdb across a real day roll after a change: what it writes to the day's partition has the same columns in every piece, and the new day
/ starts from the declared schema.
.qt.qtorq.live_interrupt.test_a_real_wdb_writes_one_shape_across_the_day_roll:{[t]
    `.qt.qtorq.live_interrupt.wdbx set "-.wdb.hdbdir :%DIR%/hdb";
    r:.qt.qtorq.live_interrupt.world[`wdb;{[u]
        system"sleep 3";
        flushw:{.qt.qtorq.live_interrupt.ask[`wdb1;".wdb.savetables[.wdb.savedir;.wdb.getpartition[];1b;`demo_events]"]};
        .qt.qtorq.live_interrupt.pub[`a`b;1 2f;`];
        system"sleep 2"; flushw[];
        .qt.qtorq.live_interrupt.change[`;`];
        .qt.qtorq.live_interrupt.pub[enlist `c;enlist 3f;`v];
        system"sleep 2"; flushw[];
        .qt.qtorq.live_interrupt.roll_in 2;
        system"sleep 3";
        .qt.qtorq.live_interrupt.ask[`stp1;(.qtorq.accept_fn;`demo_other;enlist enlist `tick)];
        system"sleep 10";
        hd:hsym `$(.qt.qtorq.live_interrupt.w`dir),"/hdb";
        parts:key hd;
        pieces:raze {[hd;p] $[11h=type key d:` sv hd,p,`demo_events; enlist d; ()]}[hd] each parts;
        shapes:{[d] (get ` sv d,`.d; count each {[d;c] get ` sv d,c}[d] each get ` sv d,`.d)} each pieces;
        (parts;shapes;.qt.qtorq.live_interrupt.ask[`stp1;"cols demo_events"])}];
    `.qt.qtorq.live_interrupt.wdbx set "";
    .qunit.assertEquals[count r[1];1;"the day's partition holds one piece of the table"];
    .qunit.assertEquals[first r 1;(`time`sym`px`venue;3 3 3 3);"with every column, each holding all three rows: the rows saved before the change and the one after"];
    .qunit.assertEquals[r 2;`time`sym`px`venue;"and the new day's plant table is the declared shape"]};

/ A notice from anything but the plant this process subscribed to is refused: a stranger's handle cannot widen a table.
.qt.qtorq.live_interrupt.test_a_notice_from_a_stranger_is_refused_by_a_real_rdb:{[t]
    r:.qt.qtorq.live_interrupt.world[0b;{[u]
        system"sleep 2";
        (.qt.qtorq.live_interrupt.ask[`rdb1;(`uqf_schema;`demo_events;enlist `venue;enlist "s")];.qt.qtorq.live_interrupt.ask[`rdb1;"cols demo_events"])}];
    .qunit.assertTrue[(last first r) like "*only from the tickerplant this process subscribed to*";"refused"];
    .qunit.assertEquals[last r;`time`sym`px;"and the table is as it was"]};
