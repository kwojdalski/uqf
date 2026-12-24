/ test_live_schema.q - the plant side of an experimental live schema change (.qt.qtorq.live_schema),
/ scripts/processes/uqs_live_schema.q, on a REAL TorQ tickerplant and real child subscribers.
/ .
/ Each test starts a fleet: stp1 (the vendored segmented tickerplant, tabperiod logs, the overlay files loaded after it) and, where the
/ test needs them, subscribers - small q scripts that subscribe with .u.sub and keep what they receive. A CAPABLE subscriber loads the replay
/ pad (its `uqf_schema` applies a notice) and registers; a PLAIN one does neither, as a TorQ process we have no overlay for.
/ Nothing here starts a stack: the processes run on free ports in a temporary directory and are stopped after.

.qt.qtorq.live_schema.beforeNamespace_load:{[]
    system"l scripts/processes/uqs_replay_pad.q";
    system"l scripts/processes/uqs_live_schema.q"};
.qt.qtorq.live_schema.afterNamespace_restore:{[]
    delete replay, schema from `.qtorq;
    ![`.;();0b;enlist `uqf_schema];};

/ Tables of the demo plant.
.qt.qtorq.live_schema.schema_q:("demo_events:([] time:`timestamp$(); sym:`symbol$(); px:`float$())";"demo_other:([] time:`timestamp$(); sym:`symbol$())";"kafka_message:([] time:`timestamp$(); topic:`symbol$())")

/ Run f[fleet] with a plant (and the subscribers named in `subs`, a dictionary name -> `capable`plain`failing), stopping everything after.
/ `sw` is 1b to turn the experimental switch on. The fleet dictionary has: dir, port, h (a handle to the plant), subs (name -> port).
.qt.qtorq.live_schema.fleet:{[mode;subs;f]
    chain:`chain~mode;
    sw:chain or mode~1b;
    dir:first system"mktemp -d /tmp/live_schema.XXXXXX";
    system"mkdir -p ",dir;
    (hsym `$dir,"/schema.q") 0: .qt.qtorq.live_schema.schema_q;
    port:.qt.support.free_port[];
    cport:port+1;
    (hsym `$dir,"/process.csv") 0: ("host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd";"localhost,",(string port),",segmentedtickerplant,stp1,,1,0,,,,1,,q";
        "localhost,",(string cport),",segmentedchainedtickerplant,sctp1,,1,0,,,,1,,q");
    ld:"lib/torq/code/processes/segmentedtickerplant.q src/etl/plant_registry.q src/etl/plant_tables.q scripts/processes/uqs_replay_pad.q scripts/processes/uqs_live_schema.q";
    wd:.qt.support.watchdog[dir;420];
    pid:.qt.support.note_pid[dir;.qt.support.spawn_torq`proctype`procname`port`dir`extras`env`load!(`segmentedtickerplant;`stp1;port;dir;"-schemafile ",dir,"/schema.q";
        `UQF_EXPERIMENTAL_LIVE_SCHEMA`UQF_LIVE_SCHEMA_USERS!($[sw;enlist "1";""];"admin");ld)];
    `.qt.qtorq.live_schema.pids set enlist pid;
    `.qt.qtorq.live_schema.ports set (`symbol$())!`long$();
    / (the chained plant's settings take its connections from a discovery service unless .Q.lim says the licence limits them - PeachQ has no .Q.lim, and
    / no discovery service runs here: connect from the static process.csv, as the stack's own start does)
    / every wait has a deadline and a message; a child that hangs is killed by pid by the watchdog, and the call blocked on it fails
    r:.[.qt.qtorq.live_schema.run;(chain;subs;f;dir;port;cport;ld);{(`threw;x)}];
    .qt.support.stop_pid wd;
    .qt.support.stop_pid each .qt.qtorq.live_schema.pids;
    system"rm -rf ",dir;
    if[(`threw)~first r; 'last r];
    r}

/ The body of a fleet, inside its protection: serve stp1, then sctp1, then the subscribers - each only once it really serves - then run f.
.qt.qtorq.live_schema.run:{[chain;subs;f;dir;port;cport;ld]
    .qt.support.await_serving[port;90;"stp1";dir,"/stp1.out"];
    if[chain;
        `.qt.qtorq.live_schema.pids set .qt.qtorq.live_schema.pids,.qt.support.note_pid[dir;.qt.support.spawn_torq`proctype`procname`port`dir`extras`env`load!(`segmentedchainedtickerplant;`sctp1;cport;dir;"-parentproctype segmentedtickerplant -.sctp.tpconnsleep 1 -.servers.CONNECTIONSFROMDISCOVERY 0b -.servers.DISCOVERYREGISTER 0b";
            `UQF_EXPERIMENTAL_LIVE_SCHEMA`UQF_LIVE_SCHEMA_USERS!(enlist "1";"admin");ld)];
        .qt.support.await_serving[cport;90;"sctp1";dir,"/sctp1.out"]];
    h:hopen (`$":localhost:",(string port),":admin:admin";30000);
    {[dir;port;n;kind]
        sport:.qt.support.free_port[];
        .qt.qtorq.live_schema.sub_script[dir;port;n;kind];
        `.qt.qtorq.live_schema.pids set .qt.qtorq.live_schema.pids,.qt.support.note_pid[dir;.qt.support.spawn_q[dir,"/sub_",(string n),".q";sport;"";dir,"/sub_",(string n),".out"]];
        `.qt.qtorq.live_schema.ports set .qt.qtorq.live_schema.ports,enlist[n]!enlist sport;
        .qt.support.await_serving[sport;90;"subscriber ",string n;dir,"/sub_",(string n),".out"]}[dir;$[chain;cport;port]]'[key subs;value subs];
    ch:$[chain;hopen (`$":localhost:",(string cport),":admin:admin";30000);0Ni];
    res:.[f;enlist `dir`port`h`subs`ch`cport!(dir;port;h;.qt.qtorq.live_schema.ports;ch;cport);{(`threw;x)}];
    if[chain;hclose ch];
    hclose h;
    res}

/ A subscriber's script: subscribe to demo_events and keep rows; capable ones load the pad and register; failing ones refuse the notice.
.qt.qtorq.live_schema.sub_script:{[dir;port;n;kind]
    root:first system"pwd";
    lines:("setenv[`UQF_EXPERIMENTAL_LIVE_SCHEMA;enlist\"1\"]";"h:hopen `:localhost:",string port);
    if[kind in `capable`failing`lossy`keyed`keyedlate; lines,:enlist "\\l ",root,"/scripts/processes/uqs_replay_pad.q"];
    lines,:("r:h(`.u.sub;`demo_events;`)";"`demo_events set r 1";"upd:{[t;x] insert[t;x]}");
    if[kind=`keyed; lines,:("`demo_events set 2!demo_events";"upd:{[t;x] t upsert x}")];
    / keyed by the SECOND column: its key-first order is not the plant's
    if[kind=`keyedlate; lines,:("`demo_events set `sym xkey demo_events";"upd:{[t;x] t upsert x}")];
    if[kind in `capable`failing`lossy`keyed`keyedlate; lines,:enlist "upd:.qtorq.replay.wrap[upd]"];
    if[kind=`failing; lines,:enlist ".qtorq.replay.marker:{[t;n;y] '\"disk full\"}"];
    if[kind=`lossy; lines,:enlist "uqf_schema:{[t;n;y] ()}"];
    if[kind in `capable`failing`lossy`keyed`keyedlate; lines,:enlist "neg[h](`.qtorq.schema.register;`child)"];
    / what .qtorq.schema.announce sends behind the registration
    if[kind in `keyed`keyedlate; lines,:enlist "neg[h](`.qtorq.schema.register_keyed;.qtorq.replay.keyed_tables[])"];
    (hsym `$dir,"/sub_",(string n),".q") 0: lines}

/ Wait until `n` notices have been answered (or the wait is over); the plant's notices table.
.qt.qtorq.live_schema.await_notices:{[h;n]
    t:0; while[(n>h"count select from .qtorq.schema.notices where state in `acked`failed") and t<100; system"sleep 0.1"; t+:1];
    h"select state,detail from .qtorq.schema.notices where state in `acked`failed"}

/ Wait until the plant knows `n` capable subscribers.
.qt.qtorq.live_schema.await_caps:{[h;n]
    t:0; while[(n>count h".qtorq.schema.caps") and t<100; system"sleep 0.1"; t+:1]; h".qtorq.schema.caps"}

/ The messages of the plant's demo_events log(s): (kind;detail) in the order written, upd as (`upd;rows), the marker as (`mark;cols;types).
.qt.qtorq.live_schema.log_of:{[dir;t]
    `.qt.qtorq.live_schema.rec set ();
    `uqf_schema set {[t;n;y] `.qt.qtorq.live_schema.rec set .qt.qtorq.live_schema.rec,enlist (`mark;t;n;y); ()};
    days:` sv'(hsym `$dir,"/tplogs"),/:key hsym `$dir,"/tplogs";
    files:raze {[d] ` sv'd,/:key d}each days;
    files:files where (string files) like "*_",(string t),"2*";
    {.qetl.tick.replay[x;{[t;x] `.qt.qtorq.live_schema.rec set .qt.qtorq.live_schema.rec,enlist (`upd;t;count first x)}]} each asc files;
    .qt.qtorq.live_schema.rec}

/ --- phase 2 -------------------------------------------------------------------------------------------

.qt.qtorq.live_schema.test_the_change_is_one_call_and_leaves_marker_schema_and_record:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(`.u.upd;`demo_events;(`a`b;1 2f));
        rep:h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        h(`.u.upd;`demo_events;(`c;3f;`x));
        .qunit.assertEquals[0;count rep;"no subscriber, nobody to tell"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px`venue;"the plant's table has the column at the end"];
        .qunit.assertEquals[h"cols .stpps.schemas`demo_events";`time`sym`px`venue;"and its publish schema"];
        .qunit.assertEquals[h"cols .stpps.schemasnoattributes`demo_events";`time`sym`px`venue;"and the one a flush resets to"];
        .qunit.assertEquals[h".stpps.tabcols`demo_events";`time`sym`px`venue;"and the column names a publish flips by"];
        .qunit.assertEquals[h".qtorq.schema.version`demo_events";1j;"the table's schema version is 1"];
        .qunit.assertEquals[h"first exec columns from .qtorq.schema.changes";enlist `venue;"the change is on record"];
        lg:.qt.qtorq.live_schema.log_of[fl`dir;`demo_events];
        .qunit.assertEquals[lg;((`upd;`demo_events;2);(`mark;`demo_events;enlist `venue;enlist "s");(`upd;`demo_events;1));
            "the log reads: old rows, the marker, new rows - in the order they happened"];
        .qunit.assertTrue[0<count read0 hsym `$(fl`dir),"/live_schema_audit.log";"a durable audit line was written"]}]};

.qt.qtorq.live_schema.test_a_second_identical_call_changes_nothing:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        again:h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        .qunit.assertEquals[count again;0;"nothing to do"];
        .qunit.assertEquals[h".qtorq.schema.version`demo_events";1j;"the version did not move"];
        .qunit.assertEquals[count h"select from .qtorq.schema.changes";1;"one change on record"];
        .qunit.assertEquals[sum `mark=first each .qt.qtorq.live_schema.log_of[fl`dir;`demo_events];1i;"and one marker in the log"]}]};

.qt.qtorq.live_schema.test_what_it_refuses_it_refuses_before_changing_anything:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        try:{[h;t;n;y;d] .[{x y};(h;(`.qtorq.schema.add_column_declared;t;n;y;d;0));{x}]};
        r1:try[h;`kafka_message;enlist `extra;"s";()];
        .qunit.assertTrue[r1 like "*kafka_message is refused*";"the Kafka envelope"];
        r2:try[h;`no_such_table;enlist `extra;"s";()];
        .qunit.assertTrue[r2 like "*not a table this plant publishes*";"an unknown table"];
        r3:try[h;`demo_events;enlist `px;"j";()];
        .qunit.assertTrue[r3 like "*px is f but the marker says j*";"a column already there with another type"];
        r4:try[h;`demo_events;enlist `venue;"s";`time`sym`venue`px];
        .qunit.assertTrue[r4 like "*columns must be appended at the end in that order*";"not the order plant_tables.q declares"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px;"nothing changed"];
        .qunit.assertEquals[h"count .qtorq.schema.changes";0;"nothing recorded"];
        r5:try[h;`demo_events;enlist `venue;"s";`time`sym`px`venue];
        .qunit.assertEquals[type r5;98h;"declared in that order it goes through (one row per subscriber: none here)"];
        h".qetl.plant.row_ids:enlist[`demo_other]!enlist `rid";
        r6:try[h;`demo_other;enlist `extra;"s";()];
        .qunit.assertTrue[r6 like "*row-number or condition columns that must stay last*";"a table whose declaration puts row numbers last"]}]};

.qt.qtorq.live_schema.test_only_the_control_login_may_change_a_schema:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`s1]!enlist `capable;{[fl]
        h:fl`h;
        .qt.qtorq.live_schema.await_caps[h;1];
        h".qtorq.schema.allowed:enlist `ops";
        r1:.[{x y};(h;(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s"));{x}];
        .qunit.assertTrue[r1 like "*may not change the schema*";"a login that is not the control login"];
        h".qtorq.schema.allowed:enlist `admin";
        sub:hopen `$":localhost:",string fl[`subs]`s1;
        / the subscriber process itself calling the plant, as a subscriber could: its handle is a subscriber's
        r2:@[sub;"@[h;(`.qtorq.schema.add_column;`demo_events;enlist `venue;\"s\");{x}]";{x}];
        hclose sub;
        .qunit.assertTrue[r2 like "*may not change the schema*";"a subscriber, even under an allowed login"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px;"nothing changed"]}]};

.qt.qtorq.live_schema.test_the_change_does_not_exist_when_the_switch_is_off:{[t]
    .qt.qtorq.live_schema.fleet[0b;()!();{[fl]
        r:.[{x y};(fl`h;(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s"));{x}];
        .qunit.assertTrue[r like "*add_column*";"the function is not defined, so there is nothing to call"]}]};

.qt.qtorq.live_schema.test_every_subscriber_is_told_and_one_that_fails_is_reported_not_hidden:{[t]
    .qt.qtorq.live_schema.fleet[1b;`ok`bad!`capable`failing;{[fl]
        h:fl`h;
        .qt.qtorq.live_schema.await_caps[h;2];
        rep:h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        .qunit.assertEquals[count rep;2;"one row per subscriber"];
        .qunit.assertEquals[asc rep`outcome;("sent";"sent");"the plant sent both notices and waited for neither"];
        n:.qt.qtorq.live_schema.await_notices[h;2];
        .qunit.assertEquals[(asc exec state from n);`acked`failed;"each subscriber answered for itself"];
        .qunit.assertTrue[(first exec detail from n where state=`failed) like "disk full";"the failure is named"];
        .qunit.assertEquals[count h".qtorq.schema.caps";1;"a handle that failed its notice is no longer capable: it is sent the old shape"];
        okh:hopen `$":localhost:",string fl[`subs]`ok;
        .qunit.assertEquals[okh"cols demo_events";`time`sym`px`venue;"the subscriber that took it has the column"];
        hclose okh}]};

/ --- phase 3: publishers that still send the old shape ---------------------------------------------------

/ The rows the plant logged for demo_events as one table (replayed through the pad: the log holds what was published before the change in the old shape).
.qt.qtorq.live_schema.logged_rows:{[dir]
    `.qt.qtorq.live_schema.got set flip `time`sym`px`venue!(`timestamp$();`symbol$();`float$();`symbol$());
    `uqf_schema set {[t;n;y] ()};
    days:` sv'(hsym `$dir,"/tplogs"),/:key hsym `$dir,"/tplogs";
    files:asc (raze {[d] ` sv'd,/:key d}each days) where (string raze {[d] ` sv'd,/:key d}each days) like "*_demo_events2*";
    {.qetl.tick.replay[x;{[t;x] insert[`.qt.qtorq.live_schema.got;.qtorq.replay.pad[`.qt.qtorq.live_schema.got;x]]}]} each files;
    .qt.qtorq.live_schema.got}

.qt.qtorq.live_schema.test_an_old_shape_publisher_keeps_publishing_and_its_rows_get_typed_nulls:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        old:h(.qtorq.accept_fn;`demo_events;(`a`b;1 2f));
        new:h(.qtorq.accept_fn;`demo_events;(`c;3f;`x));
        .qunit.assertEquals[(old;new);(1b;1b);"both shapes are accepted: the decoder-style publisher's publish returns success"];
        odd:h(.qtorq.accept_fn;`demo_events;enlist `a`b);
        .qunit.assertTrue[10h=type odd;"any other width is refused as it was, and the publisher is told"];
        rows:.qt.qtorq.live_schema.logged_rows fl`dir;
        .qunit.assertEquals[rows`sym;`a`b`c;"nothing lost, nothing duplicated"];
        .qunit.assertEquals[rows`venue;(2#`),`x;"typed nulls for the old rows, the value for the new one"];
        .qunit.assertEquals[h".qtorq.schema.padded`demo_events";2j;"the padded rows are counted"]}]};

.qt.qtorq.live_schema.test_old_and_new_publishers_at_once_across_the_change:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(.qtorq.accept_fn;`demo_events;(enlist `a;enlist 1f));
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        / ten publishes, alternating shapes, after the change
        {[h;i] h(.qtorq.accept_fn;`demo_events;$[i mod 2;(enlist `old;enlist 1f*i);(enlist `new;enlist 1f*i;enlist `v)])}[h] each til 10;
        rows:.qt.qtorq.live_schema.logged_rows fl`dir;
        .qunit.assertEquals[count rows;11;"eleven rows: the one before the change and ten after, none lost or duplicated"];
        .qunit.assertEquals[sum null rows`venue;6i;"the old-shape ones (and the one before the change) have the null"];
        .qunit.assertEquals[h".qtorq.schema.padded`demo_events";5j;"five padded rows"]}]};

/ --- phase 4: subscribers -------------------------------------------------------------------------------

.qt.qtorq.live_schema.test_a_plain_subscriber_keeps_the_old_shape_and_a_capable_one_gets_the_new:{[t]
    .qt.qtorq.live_schema.fleet[1b;`cap`old!`capable`plain;{[fl]
        h:fl`h;
        .qt.qtorq.live_schema.await_caps[h;1];
        h(.qtorq.accept_fn;`demo_events;(enlist `a;enlist 1f));
        rep:h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        .qunit.assertEquals[asc rep`outcome;("plain: old shape kept";"sent");"one told, one left on the old shape"];
        h(.qtorq.accept_fn;`demo_events;(enlist `b;enlist 2f;enlist `v));
        h(.qtorq.accept_fn;`demo_events;(enlist `c;enlist 3f));
        system"sleep 2";
        cap:hopen `$":localhost:",string fl[`subs]`cap;
        old:hopen `$":localhost:",string fl[`subs]`old;
        .qunit.assertEquals[cap"cols demo_events";`time`sym`px`venue;"the capable subscriber's table is wider"];
        .qunit.assertEquals[cap"exec sym from demo_events";`a`b`c;"and holds every row, once"];
        .qunit.assertEquals[cap"exec venue from demo_events";(1#`),`v`;"with a null for the row that was short"];
        .qunit.assertEquals[old"cols demo_events";`time`sym`px;"the plain subscriber's table is the old shape"];
        .qunit.assertEquals[old"exec sym from demo_events";`a`b`c;"and holds every row, once, with no wrong column"];
        hclose cap; hclose old}]};

.qt.qtorq.live_schema.test_a_capable_subscriber_that_missed_the_notice_widens_from_the_batch:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`cap]!enlist `lossy;{[fl]
        h:fl`h;
        .qt.qtorq.live_schema.await_caps[h;1];
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        h(.qtorq.accept_fn;`demo_events;(enlist `b;enlist 2f;enlist `v));
        system"sleep 2";
        cap:hopen `$":localhost:",string fl[`subs]`cap;
        .qunit.assertEquals[cap"cols demo_events";`time`sym`px`venue;"a wider batch widened the table the lost notice did not"];
        .qunit.assertEquals[cap"exec venue from demo_events";enlist `v;"and the row landed"];
        .qunit.assertEquals[(h"exec state from .qtorq.schema.notices where state<>`plain");enlist `sent;"the plant shows the notice as unanswered"];
        hclose cap}]};

/ A subscriber that answers its notice with a failure is sent the old shape from then on: it keeps working, in the old shape.
.qt.qtorq.live_schema.test_a_subscriber_that_fails_its_notice_falls_back_to_the_old_shape:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`cap]!enlist `failing;{[fl]
        h:fl`h;
        .qt.qtorq.live_schema.await_caps[h;1];
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        .qt.qtorq.live_schema.await_notices[h;1];
        h(.qtorq.accept_fn;`demo_events;(enlist `b;enlist 2f;enlist `v));
        system"sleep 2";
        cap:hopen `$":localhost:",string fl[`subs]`cap;
        .qunit.assertEquals[cap"cols demo_events";`time`sym`px;"its table is still the old shape"];
        .qunit.assertEquals[cap"exec sym from demo_events";enlist `b;"and it holds the row"];
        hclose cap}]};

.qt.qtorq.live_schema.test_a_chained_plant_applies_the_notice_before_the_first_wider_row_and_forwards_the_old_shape:{[t]
    .qt.qtorq.live_schema.fleet[`chain;`cap`old!`capable`plain;{[fl]
        h:fl`h; ch:fl`ch;
        .qt.qtorq.live_schema.await_caps[h;1];
        .qt.qtorq.live_schema.await_caps[ch;1];
        h(.qtorq.accept_fn;`demo_events;(enlist `a;enlist 1f));
        rep:h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        .qunit.assertEquals[rep`outcome;enlist "sent";"stp1 told its one subscriber, the chained plant"];
        h(.qtorq.accept_fn;`demo_events;(enlist `b;enlist 2f;enlist `v));
        h(.qtorq.accept_fn;`demo_events;(enlist `c;enlist 3f));
        system"sleep 3";
        .qunit.assertEquals[ch"cols demo_events";`time`sym`px`venue;"the chained plant's table is wider"];
        .qunit.assertEquals[ch".qtorq.schema.version`demo_events";1j;"and has its own version"];
        cap:hopen `$":localhost:",string fl[`subs]`cap;
        old:hopen `$":localhost:",string fl[`subs]`old;
        .qunit.assertEquals[cap"exec sym from demo_events";`a`b`c;"the subscriber of the chained plant holds every row once"];
        .qunit.assertEquals[cap"cols demo_events";`time`sym`px`venue;"in the new shape"];
        .qunit.assertEquals[old"cols demo_events";`time`sym`px;"and the plain one stays old"];
        .qunit.assertEquals[old"exec sym from demo_events";`a`b`c;"with every row, none lost to the chained plant's error log"];
        hclose cap; hclose old}]};

/ G10: a log reader that keeps no table (the stream jobs' catch-up, the standalone runner) reads past a marker.
.qt.qtorq.live_schema.test_a_log_reader_with_no_table_reads_past_the_marker:{[t]
    had:`uqf_schema in key `.;
    keep:@[value;`uqf_schema;::];
    if[had; ![`.;();0b;enlist `uqf_schema]];
    p:hsym `$first system"mktemp /tmp/live_schema_log.XXXXXX";
    p set ();
    fh:hopen p;
    {[fh;m] fh enlist m}[fh] each ((`upd;`a;enlist 1);(`uqf_schema;`a;enlist `c;enlist "s");(`upd;`a;enlist 2));
    hclose fh;
    `.qt.qtorq.live_schema.seen set 0;
    n:.qetl.tick.replay[p;{[t;x] `.qt.qtorq.live_schema.seen set 1+.qt.qtorq.live_schema.seen}];
    system"rm -f ",1_string p;
    gone:not `uqf_schema in key `.;
    if[had; `uqf_schema set keep];
    .qunit.assertEquals[(n;.qt.qtorq.live_schema.seen;gone);(3;2;1b);"three messages, two of them rows, and the stand-in marker is not left behind"]};

/ A pad of a row published as atoms (the plant takes no table: `.u.upd` prepends `time` to a list of columns).
.qt.qtorq.live_schema.test_a_row_of_atoms_is_padded_too:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        a:h(.qtorq.accept_fn;`demo_events;(`a;1f));
        b:h(.qtorq.accept_fn;`demo_events;(`b`c;2 3f));
        .qunit.assertEquals[(a;b);(1b;1b);"a row of atoms and a pair of columns are accepted"];
        rows:.qt.qtorq.live_schema.logged_rows fl`dir;
        .qunit.assertEquals[(rows`sym;rows`venue);(`a`b`c;3#`);"padded with the null symbol, once each"];
        .qunit.assertEquals[h".qtorq.schema.padded`demo_events";3j;"three rows counted"]}]};

/ The login that carries no name passes no gate: `"," vs ""` is one empty element, and an empty name is not a login.
.qt.qtorq.live_schema.test_the_allowed_logins_never_include_the_null_login:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        .qunit.assertFalse[` in fl[`h]".qtorq.schema.allowed";"a blank user is not the control login"]}]};

/ With the switch off nothing that changes anything exists on the plant: not the entry points, not `apply`, not the wrappers.
.qt.qtorq.live_schema.test_with_the_switch_off_nothing_that_changes_the_plant_exists:{[t]
    .qt.qtorq.live_schema.fleet[0b;()!();{[fl]
        h:fl`h;
        names:`add_column`add_column_declared`apply`pad_upd`strip_pub`authorize`define;
        found:names inter h"key `.qtorq.schema";
        .qunit.assertEquals[found;`symbol$();"none of the mutating functions is defined"];
        r:.[{x y};(h;(`uqf_schema;`demo_events;enlist `venue;enlist "s"));{x}];
        .qunit.assertTrue[r like "uqf_schema: the tickerplant changes only through*";"and the plant refuses a notice"]}]};

/ A subscriber that is stopped (SIGSTOP) cannot stop the plant: the notice is async, so the change returns at once and the answer comes when the
/ subscriber runs again.
.qt.qtorq.live_schema.test_a_hung_subscriber_does_not_freeze_the_plant:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`cap]!enlist `capable;{[fl]
        h:fl`h;
        .qt.qtorq.live_schema.await_caps[h;1];
        pid:last .qt.qtorq.live_schema.pids;
        system"kill -STOP ",string pid;
        t0:.z.p;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        took:.z.p-t0;
        system"kill -CONT ",string pid;
        .qunit.assertTrue[took<0D00:00:03;"the plant answered with a subscriber stopped"];
        n:.qt.qtorq.live_schema.await_notices[h;1];
        .qunit.assertEquals[exec state from n;enlist `acked;"and the subscriber answered when it ran again"]}]};

/ The change lasts until the day rolls: reset forgets it and unwraps the publish and the upd; the tables stay.
.qt.qtorq.live_schema.test_the_end_of_day_resets_the_change_record_and_unwraps_the_publish:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        .qunit.assertEquals[h"count .qtorq.schema.base";1;"recorded"];
        h".eodtime.nextroll:.z.p+0D00:00:02; .stplg.getnextendUTC[]";
        system"sleep 3";
        h(.qtorq.accept_fn;`demo_other;enlist enlist `tick);
        system"sleep 2";
        .qunit.assertEquals[h"(count .qtorq.schema.base;count .qtorq.schema.widths;count .qtorq.schema.changes)";0 0 0;"forgotten"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px`venue;"the table keeps the column"];
        r:h(.qtorq.accept_fn;`demo_events;(enlist `a;enlist 1f));
        .qunit.assertTrue[10h=type r;"an old-shape publisher is refused again"]}]};

/ A change inside the window of the day roll is refused by the plant at the moment of the change.
.qt.qtorq.live_schema.test_the_plant_refuses_a_change_inside_the_day_roll_window:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        r:.[{x y};(h;(`.qtorq.schema.add_column_declared;`demo_events;enlist `venue;"s";();0W));{x}];
        .qunit.assertTrue[r like "*day rolls in under*";"refused"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px;"nothing changed"]}]};

/ The 5th argument may be a deadline: a change called after it is refused, changing nothing; a null deadline never refuses.
.qt.qtorq.live_schema.test_a_change_called_after_its_deadline_is_refused_and_a_null_deadline_never:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        late:.[{x y};(h;(`.qtorq.schema.add_column_declared;`demo_events;enlist `venue;"s";();2020.01.01D00:00));{x}];
        .qunit.assertTrue[late like "*the deadline for this change has passed*";"refused"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px;"nothing changed"];
        h(`.qtorq.schema.add_column_declared;`demo_events;enlist `venue;"s";();0Np);
        .qunit.assertEquals[h"cols demo_events";`time`sym`px`venue;"a null deadline goes through"]}]};

/ A logging mode a change has not been tested in is refused.
.qt.qtorq.live_schema.test_an_untested_logging_mode_is_refused:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h".stplg.multilog:`mystery";
        r:.[{x y};(h;(`.qtorq.schema.add_column_declared;`demo_events;enlist `venue;"s";();0));{x}];
        .qunit.assertTrue[r like "*logs in mode mystery which a live change has not been tested in*";"refused"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px;"nothing changed"]}]};

/ G11: the plant remembers which publisher (handle, login) last sent a table an old-shape batch after a change, and says so.
.qt.qtorq.live_schema.test_the_plant_names_the_publisher_still_sending_the_old_shape:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        feed:hopen `$":localhost:",(string fl`port),":feed:x";
        feed(.qtorq.accept_fn;`demo_events;(`a`b;1 2f));
        feed(.qtorq.accept_fn;`demo_events;(enlist `c;enlist 3f));
        hclose feed;
        s:h"select from .qtorq.schema.stale";
        .qunit.assertEquals[(exec user from s;exec rows from s);(enlist `feed;enlist 1j);"one publisher, `feed; its last old-shape batch had one row"];
        sy:h".qtorq.schema.survey`demo_events";
        .qunit.assertEquals[exec user from sy`stale;enlist `feed;"the survey (the preview) lists it"];
        st:h".qtorq.schema.status[]";
        .qunit.assertTrue[(first first st`publishers) like "feed@*";"and so does the status"]}]};

/ #3672: a subscriber that holds the table KEYED and upserts (a snapshot) gets the column as a value column before its next upsert.
.qt.qtorq.live_schema.test_a_subscriber_holding_the_table_keyed_gets_the_column_before_its_next_upsert:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`snap]!enlist `keyed;{[fl]
        h:fl`h;
        .qt.qtorq.live_schema.await_caps[h;1];
        h(.qtorq.accept_fn;`demo_events;(`a`b;1 2f));
        system"sleep 2";
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        h(.qtorq.accept_fn;`demo_events;(enlist `c;enlist 3f;enlist `v));
        h(.qtorq.accept_fn;`demo_events;(enlist `d;enlist 4f));
        system"sleep 2";
        c:hopen `$":localhost:",string fl[`subs]`snap;
        .qunit.assertEquals[c"(cols key demo_events;cols value demo_events)";(`time`sym;`px`venue);"the keys stay the keys, the new column is a value column"];
        .qunit.assertEquals[c"exec sym from demo_events";`a`b`c`d;"every row, once"];
        .qunit.assertEquals[c"exec venue from demo_events";(2#`),`v`;"old rows null, the new-shape row its value, the old-shape publish padded with a null"];
        hclose c}]};

/ #3680: a subscriber that holds the table keyed by a column that is not first cannot take the column - its keyed order is not the plant's, so the table
/ would never widen - and the plant refuses before anything moves, in every way in: the preview, the call, and a chained plant's notice. Keys that are the
/ first columns (the test above) are taken.
.qt.qtorq.live_schema.test_a_table_a_subscriber_keys_by_a_later_column_is_refused_before_anything_moves:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`snap]!enlist `keyedlate;{[fl]
        h:fl`h;
        .qt.qtorq.live_schema.await_caps[h;1];
        t0:0; while[(0=count h".qtorq.schema.keyed") and t0<100; system"sleep 0.1"; t0+:1];
        want:"qtorq.schema: child holds demo_events keyed by sym, and sym is not among its first columns*";
        r1:h(`.qtorq.schema.check;`demo_events;enlist `venue;"s";());
        .qunit.assertTrue[r1 like want;"the preview says so, naming the table and the key column"];
        r2:.[{x y};(h;(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s"));{x}];
        .qunit.assertTrue[r2 like want;"and so does the call"];
        .qunit.assertEquals[(h"cols demo_events";h"0j^.qtorq.schema.version`demo_events";h"count .qtorq.schema.notices");(`time`sym`px;0j;0);"the plant's table, version and notices are as they were"];
        h"`.qtorq.schema.inside set 1b";
        r3:.[{x y};(h;(`.qtorq.schema.apply;`demo_events;enlist `venue;"s"));{x}];
        h"`.qtorq.schema.inside set 0b";
        .qunit.assertTrue[r3 like want;"even the apply a chained plant's notice reaches"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px;"which moved nothing"]}]};

/ TorQ's segmented tickerplant does not start with a keyed table at all, so a live change of a keyed PLANT table has nothing to build on: refused.
.qt.qtorq.live_schema.test_a_keyed_plant_table_is_refused_with_the_reason:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h".stpps.t,:`demo_k; demo_k:1!flip `time`sym`px!(`timestamp$();`symbol$();`float$())";
        r:.[{x y};(h;(`.qtorq.schema.add_column_declared;`demo_k;enlist `venue;"s";();0));{x}];
        .qunit.assertTrue[r like "*demo_k is keyed*";"refused, naming it"]}]};

/ --- the second review ----------------------------------------------------------------------------------------

/ rv1: the day roll. TorQ's end of day flushes the day's last batch and the plant goes on publishing after it: a plain subscriber (one that did not
/ take the change) is sent the columns it holds before, during and after, so it loses no row and gets no wider one.
.qt.qtorq.live_schema.test_rv1_a_plain_subscriber_keeps_its_columns_across_the_day_roll:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`old]!enlist `plain;{[fl]
        h:fl`h;
        h(.qtorq.accept_fn;`demo_events;(enlist `a;enlist 1f));
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        h(.qtorq.accept_fn;`demo_events;(enlist `b;enlist 2f;enlist `v));
        h".eodtime.nextroll:.z.p+0D00:00:02; .stplg.getnextendUTC[]";
        system"sleep 3";
        h(.qtorq.accept_fn;`demo_other;enlist enlist `tick);
        system"sleep 2";
        h(.qtorq.accept_fn;`demo_events;(enlist `c;enlist 3f;enlist `w));
        system"sleep 2";
        c:hopen `$":localhost:",string fl[`subs]`old;
        got:(c"cols demo_events";c"exec sym from demo_events");
        hclose c;
        .qunit.assertEquals[got 0;`time`sym`px;"still the table it holds"];
        .qunit.assertEquals[asc got 1;`a`b`c;"and every row: before the change, after it, and after the roll"];
        .qunit.assertEquals[h"count .qtorq.schema.changes";0;"(the roll did reset the plant's record)"]}]};

/ rv2: a plain subscriber that subscribes AFTER the change is given the wider schema, so it gets wider rows: it has no entry in `narrow`.
.qt.qtorq.live_schema.test_rv2_a_handle_that_subscribes_after_the_change_has_the_wide_schema_and_wide_rows:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        late:hopen `$":localhost:",(string fl`port),":admin:admin";
        sub:late(`.u.sub;`demo_events;`);
        .qunit.assertEquals[cols last sub;`time`sym`px`venue;"it was handed the wider schema"];
        .qunit.assertEquals[h"count select from .qtorq.schema.narrow";0;"and is not held to the old columns"];
        hclose late}]};

/ rv3: the marker is one of the log's messages and the flush counts what it published: msgcount equals the log's message count at once, not at the next timer.
.qt.qtorq.live_schema.test_rv3_the_message_count_matches_the_log_straight_after_the_change:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h(.qtorq.accept_fn;`demo_events;(`a`b;1 2f));
        h(.qtorq.accept_fn;`demo_events;(enlist `c;enlist 3f));
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        .qunit.assertEquals[h".stplg.msgcount`demo_events";3j;"two rows' messages and the marker"]}]};

/ rv4: a handle that fails the first change and the second keeps the columns it has; one that was plain through both is held to the original.
.qt.qtorq.live_schema.test_rv4_a_plain_handle_is_held_to_its_own_columns_through_two_changes:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`old]!enlist `plain;{[fl]
        h:fl`h;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        h(`.qtorq.schema.add_column;`demo_events;enlist `desk;"s");
        h(.qtorq.accept_fn;`demo_events;(enlist `a;enlist 1f;enlist `v;enlist `d));
        system"sleep 2";
        c:hopen `$":localhost:",string fl[`subs]`old;
        .qunit.assertEquals[(c"cols demo_events";c"exec sym from demo_events");(`time`sym`px;enlist `a);"it got the three columns it holds, not the first change's four"];
        hclose c}]};

/ rv5: memorybatch publishes rows it has not logged: refused.
.qt.qtorq.live_schema.test_rv5_a_batch_mode_that_publishes_unlogged_rows_is_refused:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        h".stplg.batchmode:`memorybatch";
        r:.[{x y};(h;(`.qtorq.schema.add_column_declared;`demo_events;enlist `venue;"s";();0));{x}];
        .qunit.assertTrue[r like "*batches in mode memorybatch*";"refused"]}]};

/ rv6: a subscriber registers on its handle BEFORE it subscribes: TorQ's subscribe replays for minutes before it returns.
.qt.qtorq.live_schema.test_rv6_the_subscribe_announces_before_it_subscribes:{[t]
    `.qt.qtorq.live_schema.order set ();
    keep:(.qtorq.schema.announce;@[value;`.qtorq.schema.plain_subscribe;::]);
    `.qtorq.schema.announce set {[p] `.qt.qtorq.live_schema.order set .qt.qtorq.live_schema.order,`announce};
    `.qtorq.schema.plain_subscribe set {[a;b;c;d;p] `.qt.qtorq.live_schema.order set .qt.qtorq.live_schema.order,`subscribe; 1b};
    .qtorq.schema.announcing_subscribe[`t;`;1b;1b;()!()];
    `.qtorq.schema.announce set keep 0;
    .qunit.assertEquals[.qt.qtorq.live_schema.order;`announce`subscribe;"the register goes first"]};

/ rv8: what changes the plant refuses a remote caller outside add_column and the notice; the marker too.
.qt.qtorq.live_schema.test_rv8_apply_reset_and_the_marker_are_not_callable_around_add_column:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        a:.[{x y};(h;(`.qtorq.schema.apply;`demo_events;enlist `venue;enlist "s"));{x}];
        r:.[{x y};(h;(`.qtorq.schema.reset;::));{x}];
        m:.[{x y};(h;(`.qtorq.replay.marker;`demo_events;enlist `venue;enlist "s"));{x}];
        .qunit.assertTrue[a like "*only through add_column*";"apply refused"];
        .qunit.assertTrue[r like "*only through add_column*";"reset refused"];
        .qunit.assertTrue[m like "*only by a replay of the log or by the plant*";"the marker refused"];
        .qunit.assertEquals[h"cols demo_events";`time`sym`px;"nothing changed"]}]};

/ rv8: without plant_tables.q loaded the plant cannot know which tables keep row numbers last: it refuses (fails closed), naming it.
.qt.qtorq.live_schema.test_rv8_declared_last_fails_closed_without_the_declarations:{[t]
    f:(first system"mktemp /tmp/dl_closed.XXXXXX"),".q";
    (hsym `$f) 0: ("\\l scripts/processes/uqs_replay_pad.q";"\\l scripts/processes/uqs_live_schema.q";"-1 @[{.qtorq.schema.declared_last[]};::;{x}];";"exit 0");
    out:@[system;"env ",.qt.support.q_interpreter[]," ",f," -q 2>&1 </dev/null";{enlist x}];
    system"rm -f ",f," ",-2_f;
    .qunit.assertTrue[any out like "*plant_tables.q is not loaded*";"it says so, rather than answering no tables"]};

/ The allowed logins ignore spaces and take a value with no names.
.qt.qtorq.live_schema.test_the_allowed_logins_trim_spaces_and_survive_a_value_with_no_names:{[t]
    .qunit.assertEquals[.qtorq.schema.allowed_from " ops , sre ";`ops`sre;"spaces are not part of a name"];
    .qunit.assertEquals[.qtorq.schema.allowed_from enlist ",";enlist `admin;"a comma alone names nobody"]};

/ Only the counts of THE table are moved when it is flushed by a change: another table's pending messages stay for the timer (or its subscribers
/ would see them counted twice).
.qt.qtorq.live_schema.test_a_change_moves_only_its_own_tables_pending_counts:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        r:fl[`h]"{.u.upd[`demo_other;enlist enlist `x]; .u.upd[`demo_events;(enlist `a;enlist 1f)]; .qtorq.schema.add_column[`demo_events;enlist `venue;\"s\"]; (`demo_other in key .stplg.tmpmsgcount;`demo_events in key .stplg.tmpmsgcount;0^.stplg.msgcount`demo_other)}[]";
        .qunit.assertEquals[r;(1b;0b;0j);"demo_other's pending count is still pending, demo_events' was counted"]}]};

/ Two changes before the first answer: a failed answer is for the OLDEST unanswered notice and falls back to the columns THAT change started from.
.qt.qtorq.live_schema.test_a_failed_answer_falls_back_to_the_columns_its_own_change_started_from:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h;
        me:h".z.w";
        h({`.qtorq.schema.notices upsert x};([] ts:2#.z.p; table:2#`demo_events; version:1 2j; handle:2#me; who:2#`x; state:2#`sent; detail:2#enlist ""; old:(`time`sym;`time`sym`px)));
        h(`.qtorq.schema.ack;`demo_events;`x;`failed;"first");
        h(`.qtorq.schema.ack;`demo_events;`x;`failed;"second");
        .qunit.assertEquals[h"exec first held from .qtorq.schema.narrow where table=`demo_events";`time`sym;"the first failure keeps the columns the FIRST change started from"];
        .qunit.assertEquals[h"exec state from .qtorq.schema.notices";`failed`failed;"both answers recorded"]}]};

/ Poll `f[]` (a niladic function returning a boolean) every 0.1 s for up to `secs` seconds.
.qt.qtorq.live_schema.await:{[f;secs]
    t:0; while[(not f[]) and t<10*secs; system"sleep 0.1"; t+:1]; f[]}

/ A handle number is reused: the next connection on it must not answer the dead one's notice, nor fall back to the dead one's columns.
.qt.qtorq.live_schema.test_a_closed_subscribers_notice_is_not_left_to_be_answered_by_the_next_handle:{[t]
    .qt.qtorq.live_schema.fleet[1b;()!();{[fl]
        h:fl`h; p:fl`port;
        / this process is the subscriber: the plant's pushes to it need names to land on
        own:not `uqf_schema in key `.;
        if[own; `uqf_schema set {[t;n;y] ()}];
        s1:hopen `$":localhost:",string p;
        s1(`.qtorq.schema.register;`first);
        s1(`.u.sub;`demo_events;`);
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        hclose s1;
        .qunit.assertTrue[.qt.qtorq.live_schema.await[{[h;x] 0=count h".qtorq.schema.caps"}[h];10];"the closed handle is no longer capable"];
        .qunit.assertEquals[h"exec state from .qtorq.schema.notices";enlist `closed;"and its notice is not left to be answered"];
        s2:hopen `$":localhost:",string p;
        s2(`.qtorq.schema.register;`second);
        s2(`.u.sub;`demo_events;`);
        h(`.qtorq.schema.add_column;`demo_events;enlist `lots;"j");
        s2(`.qtorq.schema.ack;`demo_events;`second;`failed;"disk full");
        .qunit.assertEquals[h"exec state from .qtorq.schema.notices where version=2";enlist `failed;"the answer is for the second change"];
        .qunit.assertEquals[h"exec first held from .qtorq.schema.narrow";`time`sym`px`venue;"and falls back to the columns the SECOND change started from"];
        hclose s2;
        if[own; ![`.;();0b;enlist `uqf_schema]]}]};

/ A plain subscriber that subscribes again on its open connection is given the table as it is now, and the rows to match.
.qt.qtorq.live_schema.test_a_plain_subscriber_that_subscribes_again_gets_the_wide_rows:{[t]
    .qt.qtorq.live_schema.fleet[1b;enlist[`old]!enlist `plain;{[fl]
        h:fl`h;
        old:hopen `$":localhost:",string fl[`subs]`old;
        h(`.qtorq.schema.add_column;`demo_events;enlist `venue;"s");
        old"r:h(`.u.sub;`;`); {x[0] set x 1} each r";
        h(.qtorq.accept_fn;`demo_events;(enlist `b;enlist 2f;enlist `v));
        .qunit.assertTrue[.qt.qtorq.live_schema.await[{[o;x] 1=o"count demo_events"}[old];10];"the row arrived"];
        .qunit.assertEquals[old"exec venue from demo_events";enlist `v;"with the new column's value, not a null"];
        .qunit.assertEquals[h"count .qtorq.schema.narrow";0;"the plant holds no narrow shape for it any more"];
        hclose old}]};
